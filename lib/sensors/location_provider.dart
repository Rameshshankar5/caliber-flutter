/// GPS-derived speed, for the speedometer.
///
/// Speed comes from the GNSS receiver's own Doppler solution, *not* from
/// differentiating successive positions. That distinction is the whole reason
/// this reads `Position.speed` rather than doing the arithmetic itself: the
/// receiver measures the carrier-frequency shift directly, which gives a far
/// smoother and more accurate velocity than differencing two noisy fixes ever
/// could — position noise of a few metres between one-second fixes would inject
/// several km/h of pure garbage into the reading.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'speed_filter.dart';


enum LocationStatus {
  /// Permission granted and a fix is coming.
  live,

  /// The user said no. Recoverable — ask again.
  denied,

  /// The user said no permanently. Only Settings can undo this, so the UI must
  /// stop asking and offer to open Settings instead of looping a dialog the
  /// system will no longer show.
  deniedForever,

  /// Location is switched off at the OS level. Not our permission to fix.
  serviceDisabled,
}

class SpeedSample {
  const SpeedSample({
    required this.metersPerSecond,
    required this.accuracyMps,
    required this.rawMps,
    required this.rawAccuracyMps,
    required this.hasFix,
    required this.coasting,
    required this.latitude,
    required this.longitude,
    required this.positionAccuracyM,
    required this.at,
  });

  /// Whether the raw fix is real motion rather than receiver noise.
  ///
  /// The single source of truth for "is it moving", used by the dial, the badge
  /// and the session statistics alike, so they cannot contradict each other — as
  /// they did when the badge said "Stationary" beside a 13.6 km/h top speed.
  ///
  /// A GNSS receiver never reports exactly zero: indoors, or under trees, multipath
  /// gives a stationary phone a persistent wandering "speed" of a few m/s with a
  /// straight face. The only thing that distinguishes it from real slow movement is
  /// that the receiver *also* says it is unsure — so the test is the signal against
  /// the receiver's own noise, not against a constant.
  bool get isRealMotion {
    if (!hasFix) return false;
    if (rawMps < _minSpeedMps) return false;
    if (rawAccuracyMps <= 0) return true; // nothing to test against
    return rawMps >= _snrThreshold * rawAccuracyMps;
  }

  /// The floor below which a reading is treated as a standstill and shown as a
  /// true zero. Raised to ~4.3 km/h for Caliber: this is a *car* speedometer, and
  /// a parked car sitting under multipath must read 0, not a wandering 2–3 km/h.
  /// GNSS Doppler cannot resolve a crawl at this speed accurately anyway, so
  /// nothing trustworthy is lost by flooring it — and the phantom standstill speed
  /// the floor removes is exactly what made the dial look untrustworthy.
  static const _minSpeedMps = 1.2;

  /// 2 sigma. A reading of 2.5 m/s ± 2.5 m/s is not evidence of motion; the same
  /// 2.5 m/s ± 0.2 m/s is.
  static const _snrThreshold = 2.0;

  /// The filtered ground speed — the app's best estimate. Never negative.
  ///
  /// This is what the UI shows. It is a *better* number than [rawMps], not a
  /// prettier one: see [SpeedFilter] for why weighting each fix by the receiver's
  /// own reported accuracy beats both the raw sample and a naive smoothing.
  final double metersPerSecond;

  /// Posterior one-sigma error of [metersPerSecond].
  ///
  /// **Do not gate motion on this.** It is the filter's *output* confidence, and
  /// it converges to a small number as fixes accumulate — including when every one
  /// of those fixes was multipath noise from a phone sitting indoors. Gating on it
  /// defeats the gate, which is precisely the bug that let a parked phone report a
  /// 13.6 km/h top speed while the badge beside it read "Stationary". Gate on
  /// [rawMps] against [rawAccuracyMps] instead.
  final double accuracyMps;

  /// The receiver's unfiltered Doppler speed, kept so the filter can never quietly
  /// hide what the hardware actually said — and so motion can be judged on the
  /// evidence rather than on the filter's opinion of itself.
  final double rawMps;

  /// The receiver's *own* stated one-sigma error on [rawMps]. Negative when it
  /// declines to say. This is the only honest yardstick for "is this real motion".
  final double rawAccuracyMps;

  /// False while the receiver is still acquiring. A speed of 0.0 with no fix is
  /// not the same statement as a measured 0.0, and the UI must not show them
  /// identically — "not moving" and "don't know yet" are different facts.
  final bool hasFix;

  /// The last fix was rejected as physically implausible, so this value is a
  /// prediction rather than a measurement. The UI says so rather than passing a
  /// guess off as a reading.
  final bool coasting;

  /// Where the fix put us, and how sure the receiver is of it (one sigma, in
  /// metres; negative when it declines to say).
  ///
  /// The dial does not need these — but the odometer does. Speed and distance are
  /// separate measurements, and there are conditions (a crawl below the Doppler
  /// floor, a burst of fixes delivered late by a sleeping phone) where the
  /// velocity solution has nothing useful to say and the ground covered between
  /// two positions is the only honest measurement left. See [TripOdometer].
  final double latitude;
  final double longitude;
  final double positionAccuracyM;

  /// When the receiver made this fix — **not** when Flutter was handed it.
  ///
  /// These differ, and the difference is not small: with the screen off, Android
  /// batches fixes and delivers a burst of them in one go. Timing a leg by
  /// arrival then collapses several seconds of driving into a few milliseconds
  /// and throws the rest away. Every duration derived from a fix must come from
  /// here.
  final DateTime at;

  /// Whether this fix carries a position worth measuring against. A sample can
  /// be useless for speed (no velocity lock) and still perfectly good for
  /// distance, which is why the two are asked separately.
  bool get hasPosition => positionAccuracyM >= 0;

  double get kmh => metersPerSecond * 3.6;
  double get mph => metersPerSecond * 2.2369362920544;
}

final locationStatusProvider = FutureProvider<LocationStatus>((ref) async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    return LocationStatus.serviceDisabled;
  }

  var permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
  }

  return switch (permission) {
    LocationPermission.always || LocationPermission.whileInUse =>
      LocationStatus.live,
    LocationPermission.deniedForever => LocationStatus.deniedForever,
    _ => LocationStatus.denied,
  };
});

final speedProvider = StreamProvider<SpeedSample>((ref) async* {
  final status = await ref.watch(locationStatusProvider.future);
  if (status != LocationStatus.live) return;

  // `bestForNavigation` rather than `high`: it asks the platform to prioritise a
  // continuous velocity solution, which is the entire job here.
  //
  // distanceFilter 0 because a stationary car still needs its 0 km/h refreshed —
  // filtering by distance would freeze the readout at whatever speed the user was
  // doing when they stopped, which is the single worst thing a speedometer can do.
  //
  // AndroidSettings rather than the generic LocationSettings, because the generic
  // one cannot ask for an update *interval*, and the default is far too slow to
  // drive a needle. intervalDuration is a request, not a promise — GNSS hardware
  // tops out around 1Hz — so the needle is animated between fixes rather than
  // being stepped by them.
  // The foreground-service config promotes the stream to a foreground service
  // with a persistent notification. That is what keeps GNSS delivering while the
  // dial is floating in Picture-in-Picture or the app is backgrounded — without
  // it, the OS (Samsung especially) suspends the stream and the needle freezes.
  final settings = AndroidSettings(
    accuracy: LocationAccuracy.bestForNavigation,
    distanceFilter: 0,
    intervalDuration: Duration(milliseconds: 500),
    foregroundNotificationConfig: const ForegroundNotificationConfig(
      notificationTitle: 'Caliber',
      notificationText: 'Recording speed and distance',
      // The partial wake lock is the piece that makes a locked screen work. The
      // screen wake lock the app holds while visible is released the moment
      // Android backgrounds it; this one keeps the CPU — and so the fix stream
      // and the odometer folding it in — alive with the display off.
      enableWakeLock: true,
      setOngoing: true,
    ),
  );

  final filter = SpeedFilter();
  DateTime? lastAt;

  yield* Geolocator.getPositionStream(locationSettings: settings).map((p) {
    // A GNSS receiver with no velocity lock reports speed 0 with accuracy -1.
    final hasFix = p.speedAccuracy >= 0;

    // Clamped: some receivers emit small negative speeds as noise around zero, and
    // a negative ground speed is not a thing.
    final raw = p.speed < 0 ? 0.0 : p.speed;

    if (!hasFix) {
      // Nothing to filter, and nothing to claim about the *speed*. Do not feed a
      // fixless sample into the filter — a run of them would drag the estimate to
      // zero and the UI would then confidently show a stopped car.
      //
      // The position, though, is still carried through: a receiver with no
      // velocity lock usually still knows where it is, and the odometer can
      // measure ground covered from that alone.
      return SpeedSample(
        metersPerSecond: 0,
        accuracyMps: -1,
        rawMps: raw,
        rawAccuracyMps: p.speedAccuracy,
        hasFix: false,
        coasting: false,
        latitude: p.latitude,
        longitude: p.longitude,
        positionAccuracyM: p.accuracy,
        at: p.timestamp,
      );
    }

    final now = p.timestamp;
    final dt = lastAt == null
        ? 0.0
        : now.difference(lastAt!).inMicroseconds /
            Duration.microsecondsPerSecond;
    lastAt = now;

    // --- Zero-velocity update ------------------------------------------------
    //
    // The fix that makes a parked car read zero.
    //
    // A GNSS receiver sitting indoors does not report 0 m/s. Multipath hands it a
    // persistent, wandering couple of metres per second, and the filter — doing
    // exactly its job — smooths that into a confident, steady, entirely fictional
    // 9 km/h. Filtering noise does not remove it; it launders it.
    //
    // What the receiver *does* tell us is that it is unsure: the noise comes with a
    // speed accuracy of the same order as the speed. So when the raw fix is not
    // statistically distinguishable from zero, we do not feed the filter a number
    // we do not believe — we feed it the thing we actually know, which is a zero,
    // carrying the receiver's own uncertainty.
    //
    // This is a standard inertial-navigation move (a ZUPT), and it is honest: it
    // asserts nothing the evidence does not support, and the ± on screen still says
    // how sure we are.
    final significant = raw >= SpeedSample._minSpeedMps &&
        (p.speedAccuracy <= 0 ||
            raw >= SpeedSample._snrThreshold * p.speedAccuracy);

    final est = filter.update(
      measuredMps: significant ? raw : 0.0,
      measuredSigmaMps: p.speedAccuracy,
      dt: dt,
    );

    // When the fix is not real motion we have *already decided* the vehicle is
    // stopped — that is why the ZUPT above fed the filter a zero. So the dial must
    // agree and read a hard 0, not the filter's decaying tail from the last time
    // it did move. Showing that tail is precisely the "it says a speed while I'm
    // parked" complaint; snapping to 0 here removes it without touching the
    // filter's own honest estimate (which the ± still reports).
    final display = significant ? est.metersPerSecond : 0.0;

    return SpeedSample(
      metersPerSecond: display,
      accuracyMps: est.sigmaMps,
      rawMps: raw,
      rawAccuracyMps: p.speedAccuracy,
      hasFix: true,
      coasting: est.rejectedOutlier,
      latitude: p.latitude,
      longitude: p.longitude,
      positionAccuracyM: p.accuracy,
      at: p.timestamp,
    );
  });
});
