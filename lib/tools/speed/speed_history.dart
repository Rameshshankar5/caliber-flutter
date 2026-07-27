/// Saved speed sessions: the trip you just recorded, kept with its time so you
/// can look back at it and throw it away when you are done.
///
/// Everything is stored in m/s and epoch milliseconds — the raw, unit-free
/// truth — and converted only at the display boundary, exactly as the live
/// speedometer does. A trip banked while the dial read km/h reads back correctly
/// in mph, because nothing about the stored figures ever knew which unit was on
/// screen.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One speed reading, at a moment in the trip.
@immutable
class SpeedSamplePoint {
  const SpeedSamplePoint({required this.tMillis, required this.mps});

  /// Milliseconds since the trip started. Relative, not wall-clock, so the track
  /// is compact and a sparkline can be drawn without knowing the start time.
  final int tMillis;

  /// Ground speed at this instant, metres per second.
  final double mps;

  Map<String, dynamic> toJson() => {'t': tMillis, 'v': mps};

  factory SpeedSamplePoint.fromJson(Map<String, dynamic> j) => SpeedSamplePoint(
        tMillis: (j['t'] as num).toInt(),
        mps: (j['v'] as num).toDouble(),
      );
}

/// A recorded trip: its stats, and the speed-over-time track behind them.
@immutable
class SpeedTrip {
  const SpeedTrip({
    required this.id,
    required this.startedAtMillis,
    required this.durationMillis,
    required this.maxMps,
    required this.avgMps,
    required this.distanceM,
    required this.track,
  });

  /// Unique, and also the sort key — it is the start time in millis as a string,
  /// so trips order newest-first without a separate field.
  final String id;

  final int startedAtMillis;
  final int durationMillis;
  final double maxMps;
  final double avgMps;
  final double distanceM;

  /// The speed trace. May be empty for a trip saved with no motion recorded.
  final List<SpeedSamplePoint> track;

  DateTime get startedAt =>
      DateTime.fromMillisecondsSinceEpoch(startedAtMillis);

  Duration get duration => Duration(milliseconds: durationMillis);

  Map<String, dynamic> toJson() => {
        'id': id,
        'start': startedAtMillis,
        'dur': durationMillis,
        'max': maxMps,
        'avg': avgMps,
        'dist': distanceM,
        'track': [for (final p in track) p.toJson()],
      };

  factory SpeedTrip.fromJson(Map<String, dynamic> j) => SpeedTrip(
        id: j['id'] as String,
        startedAtMillis: (j['start'] as num).toInt(),
        durationMillis: (j['dur'] as num).toInt(),
        maxMps: (j['max'] as num).toDouble(),
        avgMps: (j['avg'] as num).toDouble(),
        distanceM: (j['dist'] as num).toDouble(),
        track: [
          for (final p in (j['track'] as List? ?? const []))
            SpeedSamplePoint.fromJson(p as Map<String, dynamic>),
        ],
      );
}

/// The saved trips, newest first, backed by shared preferences.
///
/// A list in one JSON string rather than a row per trip: the data is tiny (a
/// point a second, a handful of trips) and a single read/write keeps the store
/// trivially consistent — a half-deleted trip is not a state this can reach.
class SpeedHistory extends AsyncNotifier<List<SpeedTrip>> {
  static const _key = 'speed_trips_v1';

  /// How many trips to keep. Five was right when the app decided for itself what
  /// counted as a trip and banked one every time the car sat still for five
  /// minutes — a cap that low was mostly protection against its own guesses.
  /// Trips are started and ended by hand now, so each one is a journey the driver
  /// meant to record, and a fortnight of commutes should still be there.
  static const _maxTrips = 20;

  @override
  Future<List<SpeedTrip>> build() => _load();

  Future<List<SpeedTrip>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List;
      final trips = [
        for (final t in decoded)
          SpeedTrip.fromJson(t as Map<String, dynamic>),
      ]..sort((a, b) => b.startedAtMillis.compareTo(a.startedAtMillis));
      return trips;
    } catch (_) {
      // A corrupt store is not worth crashing the history screen over. Treat it
      // as empty; the next save overwrites it cleanly.
      return const [];
    }
  }

  Future<void> _persist(List<SpeedTrip> trips) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode([for (final t in trips) t.toJson()]),
    );
  }

  Future<void> add(SpeedTrip trip) async {
    final current = state.value ?? await _load();
    final next = [trip, ...current]
      ..sort((a, b) => b.startedAtMillis.compareTo(a.startedAtMillis));
    final capped = next.take(_maxTrips).toList();
    state = AsyncValue.data(capped);
    await _persist(capped);
  }

  Future<void> delete(String id) async {
    final current = state.value ?? await _load();
    final next = current.where((t) => t.id != id).toList();
    state = AsyncValue.data(next);
    await _persist(next);
  }

  Future<void> clear() async {
    state = const AsyncValue.data([]);
    await _persist(const []);
  }
}

final speedHistoryProvider =
    AsyncNotifierProvider<SpeedHistory, List<SpeedTrip>>(SpeedHistory.new);
