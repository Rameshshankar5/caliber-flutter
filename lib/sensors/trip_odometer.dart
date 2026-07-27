/// The trip odometer: how far the vehicle actually went.
///
/// Speed and distance are different measurements with different failure modes,
/// and this file exists because conflating them was the bug. The dial's speed is
/// excellent — it is the receiver's own Doppler solution, good to a few tenths of
/// a m/s. Naively integrating that same number under a wall clock is *not*
/// excellent, and it under-reads badly in exactly the conditions a trip recorder
/// spends most of its life in: a locked screen, a phone in a pocket, traffic.
///
/// Three things went wrong in the naive version, and each has a fix here.
///
/// **The clock.** Legs were timed with `DateTime.now()` — when the sample was
/// *delivered*. With the screen off, Android batches GNSS fixes and hands over a
/// burst of them at once, so the delivery deltas collapse to near zero for all
/// but one of the batch. Every leg is now timed by [SpeedSample.at], the fix's
/// own timestamp, which is what the receiver actually measured and is immune to
/// how the OS chose to schedule the callback.
///
/// **The gap rule.** A leg longer than a few seconds was discarded, on the
/// reasoning that we cannot know what happened in between. True of *speed* — but
/// the two endpoints are positions, and the ground between two positions does not
/// stop existing because the OS throttled us. Long legs now fall back to the
/// straight-line displacement, which is a genuine measurement rather than a
/// guess, and only its own noise floor has to be cleared.
///
/// **The floor.** The dial floors readings below ~4.3 km/h to zero, which is
/// right — GNSS Doppler cannot resolve a crawl, and a parked car must read 0.
/// But "cannot measure the speed" is not "did not move", and integrating a floor
/// of zero through stop-start traffic loses real kilometres. Below the floor the
/// odometer stops integrating speed and starts watching *displacement* from an
/// anchor, banking it only once it clearly beats the position noise. A crawling
/// car accumulates; a parked one, jittering under multipath, does not.
library;

import 'dart:math' as math;

import 'location_provider.dart';

/// Accumulates trip distance from a stream of GPS fixes.
///
/// Deliberately free of Flutter and of any notion of a "trip" — it is fed
/// samples and it reports metres, which makes it the one piece of this feature
/// that can be tested without a device or a clock.
class TripOdometer {
  /// Fixes closer together than this are dense enough that the Doppler velocity
  /// is the better estimator: it knows about the curve of the road between two
  /// points, and a straight line does not. Beyond it we have no idea what the
  /// speed did in the interval, so geometry takes over.
  static const _denseGap = Duration(seconds: 3);

  /// Past this, a straight line between the endpoints stops being a fair account
  /// of the route — two minutes is long enough to have gone round a bend that
  /// the chord badly under-reads. The leg is dropped and the odometer re-latches.
  static const _maxGap = Duration(seconds: 120);

  /// ~252 km/h. A leg implying more than this is a receiver reacquiring after a
  /// tunnel and teleporting, not a journey.
  static const _maxPlausibleMps = 70.0;

  /// The floor on a below-the-speed-floor creep before it is believed, in metres.
  /// Position noise is a random walk; a parked phone must not be able to stroll
  /// up the odometer one metre at a time.
  static const _minCreepMeters = 12.0;

  /// Fallback one-sigma position error for a fix that will not state its own.
  static const _defaultPositionSigmaM = 10.0;

  /// Fallback one-sigma velocity error, for the tolerance on a Doppler leg.
  static const _defaultVelocitySigmaMps = 1.0;

  double _meters = 0;
  double _varianceM2 = 0;

  /// The previous usable fix, and — while the vehicle is below the speed floor —
  /// the point the current creep is being measured from.
  SpeedSample? _prev;
  SpeedSample? _anchor;

  /// Distance travelled this trip, in metres.
  double get meters => _meters;

  /// One-sigma tolerance on [meters], summed in quadrature from each leg's own
  /// error. Every leg contributes the error of whichever measurement was used
  /// for it, so the figure on screen is one the trip actually earned.
  double get sigmaM => math.sqrt(_varianceM2);

  /// The running variance, exposed so an interrupted trip can be restored
  /// exactly rather than resuming with a fresh, dishonestly small tolerance.
  double get varianceM2 => _varianceM2;

  /// Restore a trip that was interrupted — by a process kill, usually, which is
  /// the normal way a long drive with a locked screen ends.
  void restore({required double meters, required double varianceM2}) {
    _meters = meters;
    _varianceM2 = varianceM2;
    _prev = null;
    _anchor = null;
  }

  void reset() {
    _meters = 0;
    _varianceM2 = 0;
    _prev = null;
    _anchor = null;
  }

  /// Folds one fix into the odometer.
  ///
  /// Safe to call with anything the stream produces, including fixes with no
  /// velocity lock — a position alone is still enough to measure ground covered,
  /// and refusing those is part of what lost distance under a locked screen.
  void add(SpeedSample s) {
    if (!s.hasPosition) return;

    final prev = _prev;
    _prev = s;
    if (prev == null) return;

    final gap = s.at.difference(prev.at);
    // Duplicates and out-of-order deliveries measure nothing; an over-long gap
    // is a leg we decline to account for. Both drop the creep anchor, because
    // whatever it was measuring from is no longer adjacent to now.
    if (gap <= Duration.zero || gap > _maxGap) {
      _anchor = null;
      return;
    }

    final dt = gap.inMicroseconds / Duration.microsecondsPerSecond;

    // --- Dense fixes, vehicle moving: integrate the Doppler velocity ----------
    //
    // Trapezoidal, not rectangular. The old code multiplied the *arriving*
    // speed by the interval that preceded it, which charges the whole second
    // before a brake at the speed you were doing after it. Averaging the two
    // endpoints is both more accurate and free.
    if (gap <= _denseGap && (prev.isRealMotion || s.isRealMotion)) {
      _anchor = null;
      final v0 = prev.isRealMotion ? prev.metersPerSecond : 0.0;
      final v1 = s.isRealMotion ? s.metersPerSecond : 0.0;
      _bank(
        0.5 * (v0 + v1) * dt,
        0.5 * (_velocitySigma(prev) + _velocitySigma(s)) * dt,
      );
      return;
    }

    // --- Sparse fixes: measure the ground, not the speed ----------------------
    //
    // This is the locked-screen path. We know where the vehicle was and where it
    // is; the displacement between them is a measurement, and the only thing it
    // has to beat is its own noise.
    if (gap > _denseGap) {
      _anchor = null;
      final geo = _distanceBetween(prev, s);
      final sigma = _positionSigma(prev, s);
      if (geo > sigma && geo / dt <= _maxPlausibleMps) _bank(geo, sigma);
      return;
    }

    // --- Dense fixes, below the speed floor: watch for creep ------------------
    //
    // Traffic, car parks, the last few metres onto a drive. Doppler has nothing
    // to say down here, so distance is taken from an anchor and banked only once
    // it is unambiguously more than the position noise could have invented.
    final anchor = _anchor ??= prev;
    final crept = _distanceBetween(anchor, s);
    final sigma = _positionSigma(anchor, s);
    if (crept > math.max(_minCreepMeters, 2 * sigma)) {
      _bank(crept, sigma);
      _anchor = s;
    }
  }

  void _bank(double meters, double sigma) {
    if (meters <= 0) return;
    _meters += meters;
    _varianceM2 += sigma * sigma;
  }

  static double _velocitySigma(SpeedSample s) =>
      s.accuracyMps > 0 ? s.accuracyMps : _defaultVelocitySigmaMps;

  /// The noise floor on a displacement between two fixes: each end contributes
  /// its own position error, and they add in quadrature.
  static double _positionSigma(SpeedSample a, SpeedSample b) {
    final sa = a.positionAccuracyM > 0
        ? a.positionAccuracyM
        : _defaultPositionSigmaM;
    final sb = b.positionAccuracyM > 0
        ? b.positionAccuracyM
        : _defaultPositionSigmaM;
    return math.sqrt(sa * sa + sb * sb);
  }

  /// Great-circle distance in metres.
  ///
  /// Computed here rather than through `Geolocator.distanceBetween` because this
  /// runs on every fix and must not become a platform-channel round trip; the
  /// haversine is exact enough for legs measured in tens of metres.
  static double _distanceBetween(SpeedSample a, SpeedSample b) {
    const earthRadiusM = 6371008.8; // Mean radius, IUGG.
    const toRad = math.pi / 180.0;

    final lat1 = a.latitude * toRad;
    final lat2 = b.latitude * toRad;
    final dLat = lat2 - lat1;
    final dLon = (b.longitude - a.longitude) * toRad;

    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) * math.cos(lat2) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return 2 * earthRadiusM * math.asin(math.min(1.0, math.sqrt(h)));
  }
}
