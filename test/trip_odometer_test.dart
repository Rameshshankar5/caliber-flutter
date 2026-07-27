// The trip odometer, which is where "the distance does not feel right" lived.
//
// These are the four conditions the naive version got wrong, each pinned so it
// cannot quietly come back: normal driving, a throttled fix stream (a locked
// screen), a crawl below the Doppler floor, and a parked car under multipath.

import 'package:flutter_test/flutter_test.dart';

import 'package:caliber/sensors/location_provider.dart';
import 'package:caliber/sensors/trip_odometer.dart';

/// Metres per degree of latitude. Good to a fraction of a percent, which is far
/// finer than anything asserted below.
const _metersPerDegLat = 111320.0;

final _t0 = DateTime.utc(2026, 7, 27, 9);
const _lon = -0.1276;

/// A fix [northMeters] north of the origin, [at] seconds in.
SpeedSample _fix({
  required int atSeconds,
  double northMeters = 0,
  double mps = 0,
  double rawMps = 0,
  double posAccuracyM = 5,
  double velAccuracyMps = 0.3,
  bool hasFix = true,
}) =>
    SpeedSample(
      metersPerSecond: mps,
      accuracyMps: hasFix ? velAccuracyMps : -1,
      rawMps: rawMps,
      rawAccuracyMps: hasFix ? velAccuracyMps : -1,
      hasFix: hasFix,
      coasting: false,
      latitude: 51.5072 + northMeters / _metersPerDegLat,
      longitude: _lon,
      positionAccuracyM: posAccuracyM,
      at: _t0.add(Duration(seconds: atSeconds)),
    );

void main() {
  test('integrates a steady cruise from the Doppler velocity', () {
    final odo = TripOdometer();
    // 20 m/s for 60 one-second fixes: 59 legs of 20 m.
    for (var i = 0; i <= 59; i++) {
      odo.add(_fix(atSeconds: i, northMeters: 20.0 * i, mps: 20, rawMps: 20));
    }
    expect(odo.meters, closeTo(1180, 1));
  });

  test('accelerating legs are trapezoidal, not charged at the end speed', () {
    final odo = TripOdometer();
    // Pulling away: 0 -> 10 m/s over ten seconds. True distance 50 m. Charging
    // each second at the speed reached by its *end* — the old rectangular rule —
    // gives 55 m, a 10% over-read on every launch from a standstill.
    for (var i = 0; i <= 10; i++) {
      final v = i.toDouble();
      odo.add(_fix(atSeconds: i, northMeters: 0.5 * v * i, mps: v, rawMps: v));
    }
    // 49 rather than 50: the first second is spent below the 1.2 m/s motion
    // floor, where the speed is not believed and the half-metre crept is under
    // the position noise. The odometer leaves it unclaimed rather than inventing
    // it — under a metre per pull-away, and conservative in the right direction.
    expect(odo.meters, closeTo(49, 0.5));
  });

  test('a throttled fix stream still measures the ground covered', () {
    // What a locked screen looks like: Android hands over a fix every ten
    // seconds instead of every one. Every leg here exceeded the old five-second
    // gap rule and was discarded, so the trip odometer sat at zero for the whole
    // drive — the "distance is not correct" report.
    final odo = TripOdometer();
    for (var i = 0; i <= 30; i++) {
      final t = i * 10;
      odo.add(_fix(atSeconds: t, northMeters: 20.0 * t, mps: 20, rawMps: 20));
    }
    // 300 seconds at 20 m/s.
    expect(odo.meters, closeTo(6000, 30));
  });

  test('fixes with no velocity lock still contribute distance', () {
    // The receiver knows where it is but will not commit to a speed. Position is
    // a measurement in its own right; skipping these samples lost real ground.
    final odo = TripOdometer();
    for (var i = 0; i <= 20; i++) {
      final t = i * 5;
      odo.add(_fix(atSeconds: t, northMeters: 15.0 * t, hasFix: false));
    }
    expect(odo.meters, closeTo(1500, 20));
  });

  test('a crawl below the speed floor accumulates instead of vanishing', () {
    // ~1 m/s — stop-start traffic. Below the 1.2 m/s motion floor, so the dial
    // correctly reads zero and the old odometer counted nothing at all.
    final odo = TripOdometer();
    for (var i = 0; i <= 120; i++) {
      odo.add(_fix(
        atSeconds: i,
        northMeters: 1.0 * i,
        mps: 0,
        rawMps: 0.9,
        posAccuracyM: 4,
      ));
    }
    // 120 m of real creep. Banked in threshold-sized steps, so the tail of the
    // last step is conservatively left unclaimed.
    expect(odo.meters, greaterThan(100));
    expect(odo.meters, lessThanOrEqualTo(120));
  });

  test('a parked car under multipath does not walk up the odometer', () {
    final odo = TripOdometer();
    // Ten minutes of position noise wandering a few metres either side of one
    // spot, with the receiver reporting a speed it does not believe.
    const jitter = [0.0, 4.0, -3.0, 2.0, -5.0, 1.0, 3.0, -4.0, 5.0, -2.0];
    for (var i = 0; i <= 600; i++) {
      odo.add(_fix(
        atSeconds: i,
        northMeters: jitter[i % jitter.length],
        mps: 0,
        rawMps: 0.8,
        velAccuracyMps: 1.5,
      ));
    }
    expect(odo.meters, 0);
  });

  test('a reacquisition after a tunnel is not counted as a teleport', () {
    final odo = TripOdometer();
    odo.add(_fix(atSeconds: 0, northMeters: 0, mps: 20, rawMps: 20));
    // 40 km away, one second later.
    odo.add(_fix(atSeconds: 1, northMeters: 40000, mps: 20, rawMps: 20));
    // The Doppler leg is believed (20 m); the impossible displacement is not.
    expect(odo.meters, lessThan(50));
  });

  test('an out-of-order or duplicate fix measures nothing', () {
    final odo = TripOdometer();
    odo.add(_fix(atSeconds: 10, northMeters: 200, mps: 20, rawMps: 20));
    odo.add(_fix(atSeconds: 10, northMeters: 200, mps: 20, rawMps: 20));
    odo.add(_fix(atSeconds: 5, northMeters: 100, mps: 20, rawMps: 20));
    expect(odo.meters, 0);
  });

  test('a restored trip resumes from its banked distance', () {
    final odo = TripOdometer()..restore(meters: 4200, varianceM2: 900);
    expect(odo.meters, 4200);
    expect(odo.sigmaM, closeTo(30, 0.001));

    for (var i = 0; i <= 10; i++) {
      odo.add(_fix(atSeconds: i, northMeters: 20.0 * i, mps: 20, rawMps: 20));
    }
    expect(odo.meters, closeTo(4400, 1));
  });

  test('distance carries a tolerance that grows with the trip', () {
    final odo = TripOdometer();
    for (var i = 0; i <= 60; i++) {
      odo.add(_fix(atSeconds: i, northMeters: 20.0 * i, mps: 20, rawMps: 20));
    }
    expect(odo.sigmaM, greaterThan(0));
    // Summed in quadrature, so it must be far below the naive leg-by-leg sum.
    expect(odo.sigmaM, lessThan(0.3 * 60));
  });
}
