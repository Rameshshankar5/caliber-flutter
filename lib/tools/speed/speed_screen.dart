import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:permission_handler/permission_handler.dart';
import 'package:simple_pip_mode/simple_pip.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../design/tokens.dart';
import '../../design/typography.dart';
import '../../design/widgets/instrument.dart';
import '../../sensors/location_provider.dart';
import '../../sensors/trip_odometer.dart';
import 'active_trip.dart';
import 'gauge_painter.dart';
import 'speed_history.dart';
import 'speed_history_screen.dart';

/// The speedometer.
///
/// Built to be usable on a dashboard, which drives most of the decisions here:
/// the dial is large, the screen is held awake, the needle is animated rather
/// than stepped, and the numbers that matter are readable in the half-second of
/// attention a driver can actually spare.
///
/// Session statistics accumulate in m/s and convert only at the display boundary,
/// so flipping between km/h and mph can never disturb the figures already banked.
class SpeedScreen extends ConsumerStatefulWidget {
  const SpeedScreen({super.key});

  @override
  ConsumerState<SpeedScreen> createState() => _SpeedScreenState();
}

enum _SpeedUnit {
  kmh('km/h', 3.6, 'km', 1000),
  mph('mph', 2.2369362920544, 'mi', 1609.344);

  const _SpeedUnit(this.label, this._fromMps, this.distanceLabel, this._metersPer);

  final String label;
  final double _fromMps;

  /// The distance unit that pairs with this speed unit. A speedometer reading in
  /// mph that banked its trip distance in kilometres would be nonsense.
  final String distanceLabel;
  final double _metersPer;

  double speed(double mps) => mps * _fromMps;
  double distance(double meters) => meters / _metersPer;
}

class _SpeedScreenState extends ConsumerState<SpeedScreen>
    with WidgetsBindingObserver {
  _SpeedUnit _unit = _SpeedUnit.kmh;

  /// Full-scale deflection, in display units. Manual rather than auto-ranging: a
  /// dial whose scale silently changes under you is unreadable at a glance, which
  /// defeats the point of having a dial.
  double _fullScale = 120;

  /// Optional. Marks the dial and turns the needle red past it.
  double? _limit;

  double _maxMps = 0;
  double _movingSumMps = 0;
  int _movingSamples = 0;

  /// The trip distance and its tolerance.
  ///
  /// A separate object rather than a running total in this class, because
  /// working out how far a vehicle went from a stream of GPS fixes is a real
  /// measurement problem with real failure modes — see [TripOdometer], which is
  /// where the reasoning lives and where it can be tested without a device.
  final TripOdometer _odometer = TripOdometer();

  /// When the current recording began, or null when nothing is being recorded.
  ///
  /// This one field *is* the trip state. Recording used to start the moment the
  /// app opened and end when the car had been parked five minutes, which meant
  /// the app decided what counted as a journey and was regularly wrong about it.
  /// Now the driver says: Start begins a trip, End banks it.
  DateTime? _sessionStartedAt;

  bool get _recording => _sessionStartedAt != null;

  /// The speed-over-time trace for the current recording, stored in m/s against a
  /// millisecond offset from [_sessionStartedAt]. This is what a saved trip keeps
  /// and the history sparkline draws.
  final List<SpeedSamplePoint> _track = [];

  /// A sliding cap — an hour of once-a-second fixes. A trip left recording all
  /// day must not grow this list without bound; the aggregate stats (top / avg /
  /// distance) are banked separately and are unaffected.
  static const _maxTrackPoints = 3600;

  /// Ticks the elapsed-time readout. The fix stream already rebuilds the screen
  /// about twice a second, but it must not be what the clock depends on — under
  /// a bridge or in a car park the fixes stop and a frozen timer would read as a
  /// stalled recording.
  Timer? _clock;

  /// How often the in-progress recording is written to disk. A long drive exists
  /// only in memory otherwise, and a locked screen is exactly when Android is
  /// most willing to kill the process. See [ActiveTripStore].
  static const _snapshotEvery = Duration(seconds: 20);
  DateTime? _lastSnapshotAt;

  /// A recording found on disk at launch is picked back up if it was still being
  /// written this recently. Older than that it is not the same journey, so it is
  /// banked as a finished trip instead of being silently continued.
  static const _resumeWindow = Duration(minutes: 30);

  /// Below *both* of these, a trip is a mis-tap rather than a journey. Kept
  /// deliberately low: the driver pressed End, so the default is to believe them.
  static const _minSaveMeters = 20.0;
  static const _minSaveDuration = Duration(seconds: 10);

  /// Guards against a double-tap on End banking the same trip twice.
  bool _ending = false;

  /// Picture-in-Picture: the controller that relays enter/exit, and whether the
  /// dial is currently floating. Android only.
  SimplePip? _pip;
  bool _inPip = false;

  /// Square, not the 16:9 a PiP window defaults to.
  ///
  /// The instrument is a circle. Floated in a landscape window it was letterboxed
  /// — a round dial marooned in a wide black rectangle, with the wasted thirds
  /// either side making the whole thing read as a video player. A 1:1 window has
  /// the dial fill it corner to corner, so what floats over Maps is the gauge and
  /// almost nothing else.
  ///
  /// Android will not go rounder than this: a PiP window is a rectangle, and the
  /// system decides how much it rounds the corners. Square is as close to a
  /// floating circle as the platform allows.
  static const _pipAspect = (1, 1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    if (Platform.isAndroid) {
      // Auto-float when the user presses Home or swipes to another app (Android
      // 12+), and rebuild into the compact view whenever PiP toggles.
      _pip = SimplePip(
        onPipEntered: () {
          if (mounted) setState(() => _inPip = true);
        },
        onPipExited: () {
          if (mounted) setState(() => _inPip = false);
        },
      );
      _enableAutoPip();
      // One-time: ask to be spared battery optimisation so the location
      // foreground service is not frozen after a while floating in the
      // background. Deferred a beat so it does not collide with the location
      // permission prompt on first launch.
      WidgetsBinding.instance.addPostFrameCallback((_) => _askBatteryExemption());
    }

    // If the process was killed mid-drive, the trip is still on disk. Pick it up
    // before anything else touches the accumulators.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _restoreInterruptedTrip());

    // Held only while this screen is on top. A speedometer that lets the display
    // sleep at 70mph is worse than no speedometer, but an app that holds the
    // screen awake from its home page is a battery bug.
    WakelockPlus.enable();

    // The rest of the app is portrait-locked; the speedometer is the exception.
    // Turned sideways in a dash mount it becomes a full-screen cluster, which is
    // the posture people actually use a phone speedometer in.
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    _clock?.cancel();
    // Last chance to write the recording down. Not awaited — dispose cannot be
    // async — but the store only has to survive the process, not this frame.
    _snapshotNow();
    WakelockPlus.disable();
    // Hand the lock back, or every screen the user visits next inherits the
    // speedometer's freedom to rotate.
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Going away is not the end of a trip — the location foreground service keeps
    // the recording running with the screen locked, which is the whole point, and
    // banking here would chop a drive in two every time the phone went in a
    // pocket. Only the End button ends a trip.
    //
    // It *is*, however, the moment the process is most likely to be killed, so
    // the recording gets written down on the way out.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _snapshotNow();
    }

    // Sending the user to Settings gives us no callback; resuming is the only
    // signal that they may have changed something there. Only the states Settings
    // can actually fix are re-probed — invalidating on every resume would tear
    // down a healthy GPS stream and restart the acquisition wait for nothing.
    if (state != AppLifecycleState.resumed) return;
    if (ref.read(locationStatusProvider).value == LocationStatus.live) return;
    ref.invalidate(locationStatusProvider);
  }

  /// Turn on auto-float (Android 12+). Guarded because older versions do not
  /// support seamless auto-enter and the call can reject there.
  Future<void> _enableAutoPip() async {
    try {
      await _pip?.setAutoPipMode(aspectRatio: _pipAspect);
    } catch (_) {
      // No auto-float on this OS version; the manual button still works.
    }
  }

  /// Ask, once, to be exempt from battery optimisation. If it is already granted
  /// (or the user declines) this is a no-op the next time.
  Future<void> _askBatteryExemption() async {
    if (!Platform.isAndroid) return;
    final status = await Permission.ignoreBatteryOptimizations.status;
    if (status.isGranted) return;
    await Permission.ignoreBatteryOptimizations.request();
  }

  /// Shrink the dial into a floating window on demand (the app-bar button). The
  /// system also does this automatically on Home via [SimplePip.setAutoPipMode].
  Future<void> _enterPip() async {
    if (!Platform.isAndroid) return;
    await _pip?.enterPipMode(aspectRatio: _pipAspect);
  }

  /// Folds one fix into the recording.
  ///
  /// The dial does not go through here — it reads the stream directly, so the
  /// speedometer works whether or not a trip is being recorded. This is only the
  /// *trip*, and outside a recording it does nothing at all.
  void _ingest(SpeedSample s) {
    final started = _sessionStartedAt;
    if (started == null) return;

    // Distance first, and unconditionally: the odometer takes fixes with no
    // velocity lock too, because a position is enough to measure ground covered
    // and refusing those is part of what made the distance read short.
    _odometer.add(s);

    setState(() {
      final moving = s.isRealMotion;

      if (moving) {
        if (s.metersPerSecond > _maxMps) _maxMps = s.metersPerSecond;
        _movingSumMps += s.metersPerSecond;
        _movingSamples++;
      }

      // Record the trace, stationary fixes included as zero, so a saved trip shows
      // the stops as well as the motion rather than a line that teleports between
      // moving stretches.
      //
      // Offset from the fix's own timestamp, not from now(). With the screen off
      // these differ by however long Android sat on the batch, and a trace timed
      // by delivery folds several seconds of driving onto one instant.
      final t = s.at.difference(started).inMilliseconds;
      if (t >= 0) {
        _track.add(SpeedSamplePoint(
          tMillis: t,
          mps: moving ? s.metersPerSecond : 0.0,
        ));
        if (_track.length > _maxTrackPoints) _track.removeAt(0);
      }
    });

    _maybeSnapshot();
  }

  double? get _avgMps =>
      _movingSamples == 0 ? null : _movingSumMps / _movingSamples;

  double get _distanceM => _odometer.meters;

  Duration get _elapsed {
    final started = _sessionStartedAt;
    return started == null
        ? Duration.zero
        : DateTime.now().difference(started);
  }

  // --- Trip lifecycle --------------------------------------------------------

  void _startTrip() {
    setState(() {
      _sessionStartedAt = DateTime.now();
      _maxMps = 0;
      _movingSumMps = 0;
      _movingSamples = 0;
      _track.clear();
      _odometer.reset();
    });
    _lastSnapshotAt = null;
    _startClock();
    _snapshotNow();
  }

  /// Ends the recording and banks it. There is no separate Save — ending a trip
  /// *is* saving it, which is the only thing anyone ever wanted the old Save
  /// button to mean.
  Future<void> _endTrip() async {
    if (_ending || !_recording) return;
    _ending = true;
    _clock?.cancel();

    final now = DateTime.now();
    final trip = _snapshot(now).finish(now);
    final keep = trip.distanceM >= _minSaveMeters ||
        trip.duration >= _minSaveDuration;

    // Stop recording synchronously, before the awaits below: a fix arriving while
    // the store is being written must not land in a trip that has already ended.
    setState(() => _sessionStartedAt = null);

    // Released in a finally: a store that failed once must not leave the End
    // button permanently inert for the rest of the session.
    try {
      if (keep) await ref.read(speedHistoryProvider.notifier).add(trip);
      await ActiveTripStore.clear();
    } finally {
      _ending = false;
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(keep ? 'Trip saved' : 'Too short to save — discarded'),
        duration: const Duration(seconds: 3),
        action: keep
            ? SnackBarAction(label: 'VIEW', onPressed: _openHistory)
            : null,
      ),
    );
  }

  /// Throws the current recording away. Behind a confirmation, because unlike
  /// every other control on this screen it destroys something the driver spent
  /// a journey collecting.
  Future<void> _discardTrip() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard this trip?'),
        content: const Text(
          'The recording so far will be thrown away and nothing will be saved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep recording'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    _clock?.cancel();
    setState(() => _sessionStartedAt = null);
    await ActiveTripStore.clear();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Trip discarded'),
        duration: Duration(seconds: 1),
      ),
    );
  }

  void _startClock() {
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _recording) setState(() {});
    });
  }

  // --- Surviving the process -------------------------------------------------

  ActiveTrip _snapshot(DateTime now) => ActiveTrip(
        startedAtMillis: _sessionStartedAt!.millisecondsSinceEpoch,
        updatedAtMillis: now.millisecondsSinceEpoch,
        distanceM: _odometer.meters,
        distanceVarM2: _odometer.varianceM2,
        maxMps: _maxMps,
        movingSumMps: _movingSumMps,
        movingSamples: _movingSamples,
        track: List.of(_track),
      );

  /// Writes the recording down if it has been long enough since the last time.
  /// Called on every fix, so the throttle is what keeps this off the hot path.
  void _maybeSnapshot() {
    final last = _lastSnapshotAt;
    if (last != null && DateTime.now().difference(last) < _snapshotEvery) return;
    _snapshotNow();
  }

  void _snapshotNow() {
    if (!_recording) return;
    final now = DateTime.now();
    _lastSnapshotAt = now;
    unawaited(ActiveTripStore.save(_snapshot(now)));
  }

  /// Picks up a recording the process died in the middle of.
  ///
  /// Whether that is "resume" or "recover" turns on how long ago it was written.
  /// Within [_resumeWindow] the drive is almost certainly still happening — the
  /// phone was in a pocket, Android reclaimed the app, the user reopened it — so
  /// it continues, accumulators and all. Older than that it is last night's
  /// journey, and continuing it would weld two unrelated drives together; it is
  /// banked as the finished trip it actually was.
  Future<void> _restoreInterruptedTrip() async {
    final saved = await ActiveTripStore.read();
    if (saved == null || !mounted || _recording) return;

    if (DateTime.now().difference(saved.updatedAt) <= _resumeWindow) {
      setState(() {
        _sessionStartedAt = saved.startedAt;
        _maxMps = saved.maxMps;
        _movingSumMps = saved.movingSumMps;
        _movingSamples = saved.movingSamples;
        _track
          ..clear()
          ..addAll(saved.track);
      });
      _odometer.restore(
        meters: saved.distanceM,
        varianceM2: saved.distanceVarM2,
      );
      _lastSnapshotAt = DateTime.now();
      _startClock();
      _toast('Resumed the trip in progress');
      return;
    }

    final trip = saved.finish(saved.updatedAt);
    await ActiveTripStore.clear();
    if (trip.distanceM < _minSaveMeters &&
        trip.duration < _minSaveDuration) {
      return;
    }
    await ref.read(speedHistoryProvider.notifier).add(trip);
    if (!mounted) return;
    _toast('Recovered an unfinished trip and saved it');
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SpeedHistoryScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(locationStatusProvider);

    // Folded here rather than in the body builder so a sample is banked exactly
    // once, no matter how often the tree rebuilds.
    // Every sample, not just the ones with a velocity lock: a fix that cannot say
    // how fast we are going can still say where we are, and that is enough for
    // the odometer. Filtering them out here is why distance used to stall.
    ref.listen(speedProvider, (_, next) {
      final s = next.value;
      if (s == null) return;
      _ingest(s);
    });

    // Floating in a Picture-in-Picture window: strip everything but the dial. The
    // window is tiny, so an app bar or a stat row would only steal pixels from the
    // one thing worth glancing at.
    if (_inPip) {
      return Scaffold(
        // Black, not the app's carbon weave. In a square window the dial reaches
        // all four edges and only the corner slivers outside the circle are left
        // — as texture they framed the gauge and gave the window away as a panel;
        // as black they disappear into whatever the window is floating over, and
        // into the corner rounding the system draws on top.
        backgroundColor: Colors.black,
        body: Center(child: AspectRatio(aspectRatio: 1, child: _gauge())),
      );
    }

    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;

    // Turned sideways, the app gets out of the way entirely: no app bar, no
    // stats, no chrome — just the cluster, filling the glass. That is what the
    // phone is for once it is in a dash mount, and every pixel spent on anything
    // else is a pixel not spent on the number the driver is glancing at.
    if (landscape && status.value == LocationStatus.live) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(child: _cluster()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Caliber'),
        actions: [
          if (Platform.isAndroid)
            IconButton(
              onPressed: _enterPip,
              icon: const Icon(Icons.picture_in_picture_alt),
              tooltip: 'Float over other apps',
            ),
          IconButton(
            onPressed: _openHistory,
            icon: const Icon(Icons.history),
            tooltip: 'Saved trips',
          ),
          // Only while there is something to throw away. Ending a trip saves it;
          // this is the other, rarer intention, and it does not deserve a
          // permanent slot beside the buttons used every drive.
          if (_recording)
            IconButton(
              onPressed: _discardTrip,
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Discard trip',
            ),
          IconButton(
            onPressed: _openSettings,
            icon: const Icon(Icons.tune),
            tooltip: 'Dial settings',
          ),
        ],
      ),
      // The carbon weave runs up under the transparent app bar rather than
      // stopping at a visible seam below it.
      extendBodyBehindAppBar: true,
      body: SafeArea(
        child: status.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: _Explainer(
              icon: Icons.error_outline,
              color: AppColors.danger,
              title: 'Location check failed',
              body: '$e',
            ),
          ),
          data: (s) => s == LocationStatus.live
              ? _liveBody()
              : Padding(
                  padding: const EdgeInsets.all(Space.lg),
                  child: _PermissionGate(
                    status: s,
                    onRetry: () => ref.invalidate(locationStatusProvider),
                  ),
                ),
        ),
      ),
    );
  }

  /// The dial itself. Shared by both orientations, so the landscape cluster and
  /// the portrait card cannot drift apart.
  Widget _gauge() {
    final speed = ref.watch(speedProvider);
    final sample = speed.value;
    final hasFix = sample?.hasFix ?? false;

    final target = hasFix ? _unit.speed(sample!.metersPerSecond) : 0.0;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: target),
      // Long enough to glide between one-per-second fixes, short enough that the
      // needle is not visibly behind the car under braking.
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      builder: (context, animated, _) => CustomPaint(
        size: Size.infinite,
        painter: GaugePainter(
          // The needle eases; the digits do not. The needle is a *picture* of the
          // speed and may be interpolated. The number is the measurement, and
          // interpolating it would be inventing readings the receiver never gave.
          speed: animated,
          digitalSpeed: hasFix ? target : null,
          sigma: hasFix ? _unit.speed(sample!.accuracyMps) : null,
          topSpeed: _maxMps > 0 ? _unit.speed(_maxMps) : null,
          maxSpeed: _fullScale,
          redlineFrom: _limit,
          unitLabel: _unit.label,
          hasFix: hasFix,
        ),
      ),
    );
  }

  Widget _cluster() {
    final sample = ref.watch(speedProvider).value;

    return Stack(
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(Space.sm),
            child: AspectRatio(aspectRatio: 1, child: _gauge()),
          ),
        ),

        // Back out of the cluster without hunting for a gesture. Deliberately
        // low-contrast: it must be findable, not attention-grabbing.
        Positioned(
          top: Space.sm,
          left: Space.sm,
          child: IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back),
            color: AppColors.textTertiary,
          ),
        ),

        // The two figures worth surrendering cluster space for.
        Positioned(
          top: Space.xl,
          right: Space.xxl,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _MiniStat(
                label: 'TOP',
                value: _maxMps > 0 ? _fmt(_unit.speed(_maxMps)) : '--',
                unit: _unit.label,
                color: AppColors.warning,
              ),
              const SizedBox(height: Space.lg),
              _MiniStat(
                label: 'AVG',
                value: _avgMps != null ? _fmt(_unit.speed(_avgMps!)) : '--',
                unit: _unit.label,
                color: AppColors.accent,
              ),
            ],
          ),
        ),

        if (sample?.coasting ?? false)
          Positioned(
            bottom: Space.lg,
            left: 0,
            right: 0,
            child: Center(
              child: StatusPill(
                icon: Icons.satellite_alt,
                label: 'Weak signal — coasting',
                color: AppColors.warning,
              ),
            ),
          ),

        // Start / end, in the corner. The cluster gives up as little space as it
        // can get away with — but a trip you cannot end without rotating the
        // phone back is a trip you end at the wrong moment.
        Positioned(
          bottom: Space.lg,
          right: Space.xl,
          child: Row(
            children: [
              if (_recording) ...[
                Text(_fmtDuration(_elapsed), style: ReadoutText.medium),
                const SizedBox(width: Space.md),
              ],
              FloatingActionButton.small(
                onPressed: _recording ? _endTrip : _startTrip,
                backgroundColor:
                    _recording ? AppColors.danger : AppColors.accent,
                foregroundColor: _recording
                    ? AppColors.textPrimary
                    : AppColors.background,
                tooltip: _recording ? 'End trip and save' : 'Start trip',
                child: Icon(
                  _recording ? Icons.stop_rounded : Icons.play_arrow_rounded,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _liveBody() {
    final sample = ref.watch(speedProvider).value;
    final hasFix = sample?.hasFix ?? false;

    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.xl),
      children: [
        // No Stack, and no Text on top of the dial. The digits are drawn *by the
        // painter*, in the bottom wedge of the scale that the needle cannot reach.
        // Overlaying a centred widget was the first attempt and it printed the
        // number straight across the needle hub — a centred widget has no idea
        // where the needle is, and the painter does.
        AspectRatio(aspectRatio: 1, child: _gauge()),
        const SizedBox(height: Space.md),

        Center(
          child: !hasFix
              ? const StatusPill(
                  icon: Icons.gps_not_fixed,
                  label: 'Acquiring GPS',
                  color: AppColors.warning,
                )
              : (sample!.coasting
                  ? const StatusPill(
                      icon: Icons.satellite_alt,
                      label: 'Weak signal — coasting',
                      color: AppColors.warning,
                    )
                  : StatusPill(
                      icon: sample.isRealMotion ? Icons.navigation : Icons.pause,
                      label: sample.isRealMotion
                          ? '± ${_fmt(_unit.speed(sample.accuracyMps))} ${_unit.label}'
                          : 'Stationary',
                      color: sample.isRealMotion
                          ? AppColors.success
                          : AppColors.textTertiary,
                    )),
        ),
        const SizedBox(height: Space.lg),

        _tripControl(),
        const SizedBox(height: Space.lg),

        SegmentedButton<_SpeedUnit>(
          segments: const [
            ButtonSegment(value: _SpeedUnit.kmh, label: Text('km/h')),
            ButtonSegment(value: _SpeedUnit.mph, label: Text('mph')),
          ],
          selected: {_unit},
          onSelectionChanged: (s) => setState(() => _unit = s.first),
        ),
        const SizedBox(height: Space.lg),

        Row(
          children: [
            Expanded(
              child: _StatTile(
                label: 'TOP',
                value: _maxMps > 0
                    ? _fmt(_unit.speed(_maxMps))
                    : '--',
                unit: _unit.label,
                color: AppColors.warning,
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: _StatTile(
                label: 'AVERAGE',
                value: _avgMps != null ? _fmt(_unit.speed(_avgMps!)) : '--',
                unit: _unit.label,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: _StatTile(
                label: 'DISTANCE',
                value: _distanceM > 0
                    ? _unit.distance(_distanceM).toStringAsFixed(2)
                    : '--',
                unit: _unit.distanceLabel,
                color: AppColors.success,
                // Distance inherits the error of whichever measurement each leg
                // was taken from. Showing it without that would present a figure
                // that is quietly the least trustworthy number on the screen.
                sigma: _distanceM > 0
                    ? _unit.distance(_odometer.sigmaM).toStringAsFixed(2)
                    : null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Start, or end-and-save. The only two things the driver has to decide.
  ///
  /// One full-width control rather than a pair, because at any moment exactly one
  /// of them is a legal move, and showing a disabled twin next to it would just
  /// be asking the driver to read before pressing.
  Widget _tripControl() {
    if (!_recording) {
      return SizedBox(
        height: 56,
        child: FilledButton.icon(
          onPressed: _startTrip,
          icon: const Icon(Icons.play_arrow_rounded, size: 26),
          label: const Text('START TRIP'),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: AppColors.background,
            textStyle: const TextStyle(
              fontFamily: AppFonts.ui,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
            ),
          ),
        ),
      );
    }

    return InstrumentPanel(
      padding: const EdgeInsets.all(Space.lg),
      child: Column(
        children: [
          Row(
            children: [
              const _RecordingDot(),
              const SizedBox(width: Space.sm),
              Text('RECORDING', style: kOverline.copyWith(color: AppColors.danger)),
              const Spacer(),
              // Tabular figures, so a ticking clock does not shuffle sideways.
              Text(_fmtDuration(_elapsed), style: ReadoutText.medium),
            ],
          ),
          const SizedBox(height: Space.lg),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: _endTrip,
              icon: const Icon(Icons.stop_rounded, size: 24),
              label: const Text('END TRIP & SAVE'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: AppColors.textPrimary,
                textStyle: const TextStyle(
                  fontFamily: AppFonts.ui,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _fmt(double v) =>
      v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  /// `h:mm:ss`, dropping the hours until there are some. A trip clock that reads
  /// `0:04:12` for the first hour of every drive spends most of its width on a
  /// zero.
  static String _fmtDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  Future<void> _openSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _DialSettingsSheet(
        fullScale: _fullScale,
        limit: _limit,
        unitLabel: _unit.label,
        onChanged: (scale, limit) => setState(() {
          _fullScale = scale;
          _limit = limit;
        }),
      ),
    );
  }
}

/// The pulsing red dot beside RECORDING.
///
/// Motion rather than colour, because the one thing a driver must be able to
/// establish at a glance is whether the trip is running, and a static red dot is
/// indistinguishable from a decorative one.
class _RecordingDot extends StatefulWidget {
  const _RecordingDot();

  @override
  State<_RecordingDot> createState() => _RecordingDotState();
}

class _RecordingDotState extends State<_RecordingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      // Never all the way out: a dot that vanishes reads as a rendering fault.
      opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
      child: Container(
        width: 10,
        height: 10,
        decoration: const BoxDecoration(
          color: AppColors.danger,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// A compact stat for the landscape cluster, where space is precious and only the
/// figures worth glancing at earn a place.
class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
  });

  final String label;
  final String value;
  final String unit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(label, style: kOverline.copyWith(color: color)),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value, style: ReadoutText.medium),
            const SizedBox(width: Space.xs),
            Text(unit, style: ReadoutText.unit.copyWith(fontSize: 11)),
          ],
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
    this.sigma,
  });

  final String label;
  final String value;
  final String unit;
  final Color color;

  /// Pre-formatted `±`. Null where the quantity genuinely has no tolerance to
  /// report — a top speed is a single observed sample, not an estimate over many.
  final String? sigma;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.md,
        vertical: Space.lg,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: kOverline.copyWith(color: color)),
          const SizedBox(height: Space.sm),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: ReadoutText.medium),
          ),
          Text(unit, style: ReadoutText.unit.copyWith(fontSize: 12)),
          if (sigma != null)
            Text(
              '± $sigma',
              style: ReadoutText.small.copyWith(fontSize: 11),
            ),
        ],
      ),
    );
  }
}

/// Full-scale and speed-limit settings.
class _DialSettingsSheet extends StatefulWidget {
  const _DialSettingsSheet({
    required this.fullScale,
    required this.limit,
    required this.unitLabel,
    required this.onChanged,
  });

  final double fullScale;
  final double? limit;
  final String unitLabel;
  final void Function(double fullScale, double? limit) onChanged;

  @override
  State<_DialSettingsSheet> createState() => _DialSettingsSheetState();
}

class _DialSettingsSheetState extends State<_DialSettingsSheet> {
  late double _scale = widget.fullScale;
  late double? _limit = widget.limit;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(Space.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Dial', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Space.lg),

          Text('Full scale', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final v in const [60.0, 120.0, 180.0, 240.0])
                ChoiceChip(
                  label: Text('${v.toInt()} ${widget.unitLabel}'),
                  selected: _scale == v,
                  onSelected: (_) => setState(() => _scale = v),
                ),
            ],
          ),
          const SizedBox(height: Space.xl),

          Row(
            children: [
              Expanded(
                child: Text(
                  'Speed limit',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Switch(
                value: _limit != null,
                onChanged: (on) => setState(() => _limit = on ? 60 : null),
              ),
            ],
          ),
          if (_limit != null) ...[
            const SizedBox(height: Space.md),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    value: _limit!.clamp(10, _scale),
                    min: 10,
                    max: _scale,
                    divisions: (_scale ~/ 5),
                    label: '${_limit!.round()}',
                    onChanged: (v) => setState(() => _limit = v),
                  ),
                ),
                SizedBox(
                  width: 72,
                  child: Text(
                    '${_limit!.round()} ${widget.unitLabel}',
                    style: ReadoutText.small,
                  ),
                ),
              ],
            ),
          ],

          const SizedBox(height: Space.xl),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () {
                widget.onChanged(_scale, _limit);
                Navigator.of(context).pop();
              },
              child: const Text('Done'),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the user can do about each non-live location state.
///
/// The distinction that matters: [LocationStatus.denied] can be recovered by
/// asking again, and the other two cannot. Re-requesting a permanently denied
/// permission returns instantly with no dialog — the button would look broken —
/// so those paths offer Settings and never re-ask.
class _PermissionGate extends StatelessWidget {
  const _PermissionGate({required this.status, required this.onRetry});

  final LocationStatus status;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String title, String body, String cta,
        VoidCallback onPressed) = switch (status) {
      LocationStatus.denied => (
          Icons.location_disabled,
          'Location permission needed',
          'Speed comes from the GPS receiver, so this tool cannot show you '
              'anything without it.',
          'Allow location',
          onRetry,
        ),
      LocationStatus.deniedForever => (
          Icons.block,
          'Location permanently denied',
          'Android will not show the permission dialog again — only Settings '
              'can undo this. Grant location there and come back.',
          'Open app settings',
          Geolocator.openAppSettings,
        ),
      LocationStatus.serviceDisabled => (
          Icons.location_off,
          'Location is switched off',
          'Location services are disabled for the whole device, so no app can '
              'get a fix. Turn them on and come back.',
          'Open location settings',
          Geolocator.openLocationSettings,
        ),
      LocationStatus.live => (
          Icons.gps_fixed,
          'Ready',
          '',
          'Continue',
          onRetry,
        ),
    };

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Explainer(
            icon: icon,
            color: AppColors.warning,
            title: title,
            body: body,
          ),
          const SizedBox(height: Space.xl),
          FilledButton.icon(
            onPressed: onPressed,
            icon: const Icon(Icons.settings),
            label: Text(cta),
          ),
        ],
      ),
    );
  }
}

class _Explainer extends StatelessWidget {
  const _Explainer({
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InstrumentPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(color: color),
                ),
              ),
            ],
          ),
          if (body.isNotEmpty) ...[
            const SizedBox(height: Space.md),
            Text(body, style: theme.textTheme.bodyMedium),
          ],
        ],
      ),
    );
  }
}
