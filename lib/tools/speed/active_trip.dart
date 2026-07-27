/// The trip currently being recorded, kept on disk as it goes.
///
/// Trips are started and ended by hand now, which means there is a window — an
/// hour of motorway, say — where a real recording exists only in memory. That is
/// precisely the window in which Android is most likely to kill the process:
/// screen locked, app backgrounded, a foreground service the OS would rather not
/// be running. Losing the drive at that point is the worst thing this app could
/// do, so the session is written down as it accumulates and picked back up on
/// the next launch.
///
/// Stored in the same raw units as everything else — m/s, metres, epoch millis —
/// so it can be promoted to a finished [SpeedTrip] without a conversion.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'speed_history.dart';

/// A recording in progress: the accumulators, not a finished trip.
///
/// The moving-average pieces are kept as a sum and a count rather than as an
/// average, because an average cannot be resumed — folding new samples into a
/// restored mean would silently reweight everything recorded before the kill.
@immutable
class ActiveTrip {
  const ActiveTrip({
    required this.startedAtMillis,
    required this.updatedAtMillis,
    required this.distanceM,
    required this.distanceVarM2,
    required this.maxMps,
    required this.movingSumMps,
    required this.movingSamples,
    required this.track,
  });

  final int startedAtMillis;

  /// When this snapshot was written. The only way to tell a drive interrupted
  /// two minutes ago from one abandoned last Tuesday.
  final int updatedAtMillis;

  final double distanceM;
  final double distanceVarM2;
  final double maxMps;
  final double movingSumMps;
  final int movingSamples;
  final List<SpeedSamplePoint> track;

  DateTime get startedAt => DateTime.fromMillisecondsSinceEpoch(startedAtMillis);
  DateTime get updatedAt => DateTime.fromMillisecondsSinceEpoch(updatedAtMillis);

  double get avgMps => movingSamples == 0 ? 0 : movingSumMps / movingSamples;

  Map<String, dynamic> toJson() => {
        'start': startedAtMillis,
        'updated': updatedAtMillis,
        'dist': distanceM,
        'distVar': distanceVarM2,
        'max': maxMps,
        'sum': movingSumMps,
        'n': movingSamples,
        'track': [for (final p in track) p.toJson()],
      };

  factory ActiveTrip.fromJson(Map<String, dynamic> j) => ActiveTrip(
        startedAtMillis: (j['start'] as num).toInt(),
        updatedAtMillis: (j['updated'] as num).toInt(),
        distanceM: (j['dist'] as num).toDouble(),
        distanceVarM2: (j['distVar'] as num?)?.toDouble() ?? 0,
        maxMps: (j['max'] as num).toDouble(),
        movingSumMps: (j['sum'] as num).toDouble(),
        movingSamples: (j['n'] as num).toInt(),
        track: [
          for (final p in (j['track'] as List? ?? const []))
            SpeedSamplePoint.fromJson(p as Map<String, dynamic>),
        ],
      );

  /// Promote to a finished trip, as of [endedAt].
  SpeedTrip finish(DateTime endedAt) => SpeedTrip(
        id: startedAtMillis.toString(),
        startedAtMillis: startedAtMillis,
        durationMillis: endedAt.difference(startedAt).inMilliseconds,
        maxMps: maxMps,
        avgMps: avgMps,
        distanceM: distanceM,
        track: track,
      );
}

/// Reads and writes the in-progress recording.
///
/// Free functions over a single key rather than a notifier: nothing watches this
/// — it is a crash log, written by the screen that owns the recording and read
/// exactly once, at startup.
abstract final class ActiveTripStore {
  const ActiveTripStore._();

  static const _key = 'speed_active_trip_v1';

  static Future<void> save(ActiveTrip trip) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(trip.toJson()));
  }

  static Future<ActiveTrip?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ActiveTrip.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      // A half-written snapshot is not worth failing to launch over.
      return null;
    }
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
