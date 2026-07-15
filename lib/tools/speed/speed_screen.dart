import 'dart:io' show Platform;
import 'dart:math' as math;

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
  double _distanceM = 0;

  /// Summed in quadrature from each leg's own velocity accuracy, so the trip
  /// distance carries a tolerance it actually earned rather than a made-up one.
  double _distanceVarM2 = 0;

  DateTime? _lastFixAt;

  /// When the current session began. The start time a saved trip is filed under,
  /// and the origin the speed track is measured from.
  DateTime? _sessionStartedAt;

  /// The speed-over-time trace for the current session, stored in m/s against a
  /// millisecond offset from [_sessionStartedAt]. This is what a saved trip keeps
  /// and the history sparkline draws.
  final List<SpeedSamplePoint> _track = [];

  /// A sliding cap — an hour of once-a-second fixes. A speedometer left running
  /// on a dash all day must not grow this list without bound; the aggregate
  /// stats (top/avg/distance) are banked separately and are unaffected.
  static const _maxTrackPoints = 3600;

  /// A gap this long means the fix dropped or the app was backgrounded. Whatever
  /// happened in the interval, it was not "the last known speed, held" — so the
  /// leg is dropped rather than fabricated.
  static const _maxIntegrationGap = Duration(seconds: 5);

  /// When the vehicle last became stationary (null while it is moving). A trip is
  /// banked automatically once this has stood for [_autoSaveIdle].
  DateTime? _stationarySince;

  /// Guards against a burst of stationary fixes each firing their own save.
  bool _autoSaving = false;

  /// A sustained stop this long reads as "parked / arrived", which is the natural
  /// end of a trip. Long enough to sit through a red light or a level crossing
  /// without chopping one drive into several.
  static const _autoSaveIdle = Duration(minutes: 5);

  /// Trips shorter than this are noise — a fix settling, a step to the car — and
  /// are not worth a slot in a five-deep history.
  static const _minTripMeters = 50.0;

  /// Picture-in-Picture: the controller that relays enter/exit, and whether the
  /// dial is currently floating. Android only.
  SimplePip? _pip;
  bool _inPip = false;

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
    WakelockPlus.disable();
    // Hand the lock back, or every screen the user visits next inherits the
    // speedometer's freedom to rotate.
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // No save-on-pause: the location foreground service keeps the session alive
    // in the background and in Picture-in-Picture, so pausing is no longer a
    // last chance to bank a trip — and saving here would split a drive in two
    // every time the dial floats. The parked-for-5-minutes rule banks trips.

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
      await _pip?.setAutoPipMode();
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
    await _pip?.enterPipMode();
  }

  void _ingest(SpeedSample s) {
    final now = DateTime.now();
    final last = _lastFixAt;
    _lastFixAt = now;

    final moving = s.isRealMotion;

    // Track how long the vehicle has been still. Motion clears the timer; the
    // first of a run of stationary fixes starts it.
    if (moving) {
      _stationarySince = null;
    } else {
      _stationarySince ??= now;
    }

    setState(() {
      final started = _sessionStartedAt ??= now;

      if (moving) {
        if (s.metersPerSecond > _maxMps) _maxMps = s.metersPerSecond;
        _movingSumMps += s.metersPerSecond;
        _movingSamples++;
      }

      // Record the trace, stationary fixes included as zero, so a saved trip shows
      // the stops as well as the motion rather than a line that teleports between
      // moving stretches.
      _track.add(SpeedSamplePoint(
        tMillis: now.difference(started).inMilliseconds,
        mps: moving ? s.metersPerSecond : 0.0,
      ));
      if (_track.length > _maxTrackPoints) _track.removeAt(0);

      if (last == null) return;
      final gap = now.difference(last);
      if (gap > _maxIntegrationGap || gap <= Duration.zero) return;

      // A stationary phone must accumulate zero distance, not a slow creep of
      // integrated noise up the trip odometer.
      if (!moving) return;

      final dt = gap.inMicroseconds / Duration.microsecondsPerSecond;
      _distanceM += s.metersPerSecond * dt;
      final legSigma = s.accuracyMps * dt;
      _distanceVarM2 += legSigma * legSigma;
    });

    // Parked long enough to call it the end of a trip: bank it and start fresh.
    final since = _stationarySince;
    if (!moving &&
        since != null &&
        now.difference(since) >= _autoSaveIdle &&
        _hasMeaningfulTrip) {
      _autoSaveTrip();
    }
  }

  void _resetSession() {
    setState(() {
      _maxMps = 0;
      _movingSumMps = 0;
      _movingSamples = 0;
      _distanceM = 0;
      _distanceVarM2 = 0;
      _lastFixAt = null;
      _sessionStartedAt = null;
      _stationarySince = null;
      _track.clear();
    });
  }

  double? get _avgMps =>
      _movingSamples == 0 ? null : _movingSumMps / _movingSamples;

  /// Whether the current session is worth keeping — enough real distance to be a
  /// trip rather than a fix settling on the driveway.
  bool get _hasMeaningfulTrip =>
      _sessionStartedAt != null && _distanceM >= _minTripMeters;

  /// Banks the current session as a saved trip, then starts fresh. Called
  /// automatically — once the vehicle has been parked a while, or as the app goes
  /// to the background — never from a button. Banking then resetting is a clean
  /// cut, so the distance can never be counted into a second trip.
  Future<void> _autoSaveTrip() async {
    if (_autoSaving) return;
    final start = _sessionStartedAt;
    if (start == null || !_hasMeaningfulTrip) return;
    _autoSaving = true;

    final now = DateTime.now();
    final trip = SpeedTrip(
      id: start.millisecondsSinceEpoch.toString(),
      startedAtMillis: start.millisecondsSinceEpoch,
      durationMillis: now.difference(start).inMilliseconds,
      maxMps: _maxMps,
      avgMps: _avgMps ?? 0,
      distanceM: _distanceM,
      track: List.of(_track),
    );

    await ref.read(speedHistoryProvider.notifier).add(trip);
    if (!mounted) {
      _autoSaving = false;
      return;
    }
    _resetSession();
    _autoSaving = false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Trip saved'),
        duration: Duration(seconds: 1),
      ),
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
    ref.listen(speedProvider, (_, next) {
      final s = next.value;
      if (s == null || !s.hasFix) return;
      _ingest(s);
    });

    // Floating in a Picture-in-Picture window: strip everything but the dial. The
    // window is tiny, so an app bar or a stat row would only steal pixels from the
    // one thing worth glancing at.
    if (_inPip) {
      return Scaffold(
        backgroundColor: Colors.transparent,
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
          IconButton(
            onPressed: _resetSession,
            icon: const Icon(Icons.restart_alt),
            tooltip: 'Reset trip',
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
                // Integrated speed inherits the receiver's velocity error, leg by
                // leg. Showing the distance without it would present a figure that
                // is quietly the least trustworthy number on the screen.
                sigma: _distanceM > 0
                    ? _unit
                        .distance(math.sqrt(_distanceVarM2))
                        .toStringAsFixed(2)
                    : null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static String _fmt(double v) =>
      v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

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
