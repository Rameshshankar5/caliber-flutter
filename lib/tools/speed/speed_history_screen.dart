import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'speed_history.dart';

/// The saved trips. A list you can read back and prune — each trip shows its
/// time, the figures worth keeping, and the shape of the speed over the trip, and
/// swipes (or taps the bin) to delete.
///
/// Units are chosen here, at the display boundary, over figures stored unit-free —
/// so switching km/h ⇄ mph re-reads the same trips rather than disturbing them.
class SpeedHistoryScreen extends ConsumerStatefulWidget {
  const SpeedHistoryScreen({super.key});

  @override
  ConsumerState<SpeedHistoryScreen> createState() => _SpeedHistoryScreenState();
}

class _SpeedHistoryScreenState extends ConsumerState<SpeedHistoryScreen> {
  bool _mph = false;

  @override
  Widget build(BuildContext context) {
    final history = ref.watch(speedHistoryProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Speed history'),
        actions: [
          if ((history.value ?? const []).isNotEmpty)
            IconButton(
              tooltip: 'Delete all',
              icon: const Icon(Icons.delete_sweep),
              onPressed: _confirmClear,
            ),
        ],
      ),
      extendBodyBehindAppBar: true,
      body: SafeArea(
        child: history.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Text('Could not read history\n$e',
                  textAlign: TextAlign.center),
            ),
          ),
          data: (trips) =>
              trips.isEmpty ? const _Empty() : _list(trips),
        ),
      ),
    );
  }

  Widget _list(List<SpeedTrip> trips) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.xl),
      itemCount: trips.length + 1,
      separatorBuilder: (_, _) => const SizedBox(height: Space.md),
      itemBuilder: (context, i) {
        if (i == 0) {
          // Unit toggle sits at the top of the list rather than the app bar, so it
          // is beside the numbers it governs.
          return Align(
            alignment: Alignment.centerRight,
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('km/h')),
                ButtonSegment(value: true, label: Text('mph')),
              ],
              selected: {_mph},
              onSelectionChanged: (s) => setState(() => _mph = s.first),
              showSelectedIcon: false,
            ),
          );
        }
        final trip = trips[i - 1];
        return Dismissible(
          key: ValueKey(trip.id),
          direction: DismissDirection.endToStart,
          background: _deleteBackground(),
          onDismissed: (_) =>
              ref.read(speedHistoryProvider.notifier).delete(trip.id),
          child: _TripCard(
            trip: trip,
            mph: _mph,
            onDelete: () =>
                ref.read(speedHistoryProvider.notifier).delete(trip.id),
          ),
        );
      },
    );
  }

  Widget _deleteBackground() => Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: Space.xl),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(Radii.lg),
        ),
        child: const Icon(Icons.delete, color: AppColors.danger),
      );

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete all trips?'),
        content: const Text(
          'This removes every saved speed session. It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete all'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(speedHistoryProvider.notifier).clear();
    }
  }
}

class _TripCard extends StatelessWidget {
  const _TripCard({
    required this.trip,
    required this.mph,
    required this.onDelete,
  });

  final SpeedTrip trip;
  final bool mph;
  final VoidCallback onDelete;

  // Conversion at the display boundary. Stored figures are m/s and metres.
  double get _speedFactor => mph ? 2.2369362920544 : 3.6;
  String get _speedUnit => mph ? 'mph' : 'km/h';
  double get _distFactor => mph ? 1609.344 : 1000.0;
  String get _distUnit => mph ? 'mi' : 'km';

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.event, size: 16, color: AppColors.textTertiary),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  _formatWhen(trip.startedAt),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Text(
                _formatDuration(trip.duration),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              IconButton(
                tooltip: 'Delete',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18),
                color: AppColors.textTertiary,
                onPressed: onDelete,
              ),
            ],
          ),
          if (trip.track.length > 1) ...[
            const SizedBox(height: Space.md),
            SizedBox(
              height: 44,
              width: double.infinity,
              child: CustomPaint(
                painter: _Sparkline(
                  track: trip.track,
                  factor: _speedFactor,
                ),
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          Row(
            children: [
              _stat('TOP', trip.maxMps * _speedFactor, _speedUnit,
                  AppColors.warning),
              _stat('AVG', trip.avgMps * _speedFactor, _speedUnit,
                  AppColors.accent),
              _stat('DIST', trip.distanceM / _distFactor, _distUnit,
                  AppColors.success),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, double value, String unit, Color color) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: kOverline.copyWith(color: color)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1),
                style: ReadoutText.small.copyWith(color: AppColors.textPrimary),
              ),
              const SizedBox(width: 3),
              Text(unit, style: ReadoutText.unit.copyWith(fontSize: 10)),
            ],
          ),
        ],
      ),
    );
  }
}

/// A compact speed-over-time trace. Purely indicative — no axes — so it reads at
/// a glance beside the numbers without pretending to be a precise chart.
class _Sparkline extends CustomPainter {
  _Sparkline({required this.track, required this.factor});

  final List<SpeedSamplePoint> track;
  final double factor;

  @override
  void paint(Canvas canvas, Size size) {
    if (track.length < 2) return;

    final tMin = track.first.tMillis.toDouble();
    final tMax = track.last.tMillis.toDouble();
    final tSpan = (tMax - tMin).abs() < 1 ? 1.0 : (tMax - tMin);

    var vMax = 0.0;
    for (final p in track) {
      if (p.mps > vMax) vMax = p.mps;
    }
    final vSpan = vMax <= 0 ? 1.0 : vMax;

    Offset at(SpeedSamplePoint p) {
      final x = (p.tMillis - tMin) / tSpan * size.width;
      final y = size.height - (p.mps / vSpan) * size.height;
      return Offset(x, y);
    }

    final path = Path()..moveTo(0, at(track.first).dy);
    for (final p in track) {
      final o = at(p);
      path.lineTo(o.dx, o.dy);
    }

    // A soft fill under the line grounds it; the line itself carries the shape.
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..style = PaintingStyle.fill
        ..color = AppColors.accent.withValues(alpha: 0.12),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round
        ..color = AppColors.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _Sparkline old) =>
      old.track != track || old.factor != factor;
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.route, size: 48, color: AppColors.textTertiary),
            const SizedBox(height: Space.lg),
            Text('No saved trips yet',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            Text(
              'Just drive — trips are saved here automatically. The last five are '
              'kept; swipe one away to delete it.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _formatWhen(DateTime t) {
  final hh = t.hour.toString().padLeft(2, '0');
  final mm = t.minute.toString().padLeft(2, '0');
  return '${t.day} ${_months[t.month - 1]} ${t.year}, $hh:$mm';
}

String _formatDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  if (h > 0) return '${h}h ${m}m';
  if (m > 0) return '${m}m ${s}s';
  return '${s}s';
}
