import 'dart:math' as math;

/// A one-dimensional Kalman filter over ground speed.
///
/// ## Why a filter at all, when GNSS speed is already good
///
/// The receiver's speed comes from the Doppler shift of the carrier, which is far
/// better than differencing positions — but it is still a single noisy sample once
/// a second, and its noise grows sharply with poor sky view. Taken raw, the
/// readout twitches by a few km/h even at a steady cruise, and that twitch is what
/// makes a speedometer feel untrustworthy.
///
/// ## Why this is not just smoothing
///
/// An exponential average would also look smoother, and it would be a lie: it
/// weights every sample identically regardless of how good it was, it lags by a
/// fixed amount whether you are cruising or braking hard, and it cannot tell you
/// how wrong it is.
///
/// This weights each measurement by the receiver's *own* reported accuracy. A fix
/// the receiver trusts to ±0.2 m/s moves the estimate a lot; one it only trusts to
/// ±3 m/s barely moves it at all. The filter therefore tightens up under open sky
/// and gets appropriately sluggish and humble under a bridge — automatically, with
/// no thresholds to tune.
///
/// And crucially it reports a **posterior sigma**, which is genuinely smaller than
/// any single measurement's, because it has combined several of them. So the ±
/// shown on screen stays honest: it shrinks only to the extent the maths says it
/// has earned to.
class SpeedFilter {
  /// Process noise: how much the speed can genuinely change between fixes,
  /// expressed as an acceleration in m/s².
  ///
  /// This is the one real tuning knob, and it sets the trade the whole filter
  /// lives on. Too low and the estimate is smooth but lags hard braking, which for
  /// a speedometer is dangerous. Too high and it just reprints the raw noise.
  ///
  /// 3.0 m/s² is roughly a firm-but-normal acceleration or brake in a car (~0.3g).
  /// It lets the filter follow real driving without chasing jitter.
  static const _accelNoise = 3.0;

  /// Reject a measurement this many sigma away from the prediction.
  ///
  /// A GNSS receiver reacquiring after a tunnel can emit a single wild velocity —
  /// 40 m/s from a standing start — and without a gate that sample lands straight
  /// on the dial as a top speed. Anything beyond 4 sigma of what is physically
  /// plausible is discarded rather than absorbed.
  static const _rejectSigma = 4.0;

  /// Fallback measurement noise for a receiver that will not report its own.
  static const _defaultMeasurementSigma = 2.0;

  double? _v;
  double _variance = 0;

  /// How many consecutive samples have been thrown out as implausible. If the
  /// world really has changed — a genuine hard stop, or a bad reset — the filter
  /// must not sulk forever, so a run of rejections forces a re-latch.
  int _rejected = 0;
  static const _maxRejectsBeforeReset = 3;

  /// Feeds one fix in and returns the current best estimate.
  ///
  /// [dt] is the time since the previous fix, in seconds.
  SpeedEstimate update({
    required double measuredMps,
    required double measuredSigmaMps,
    required double dt,
  }) {
    final z = math.max(0.0, measuredMps);
    final r = measuredSigmaMps > 0
        ? measuredSigmaMps * measuredSigmaMps
        : _defaultMeasurementSigma * _defaultMeasurementSigma;

    // First fix, or the filter gave up: adopt the measurement wholesale. There is
    // nothing to blend it with.
    if (_v == null || dt <= 0 || dt > 5) {
      _v = z;
      _variance = r;
      _rejected = 0;
      return SpeedEstimate(
        metersPerSecond: _v!,
        sigmaMps: math.sqrt(_variance),
        rejectedOutlier: false,
      );
    }

    // --- Predict -------------------------------------------------------------
    // Constant-velocity model: the best guess for the speed now is the speed then.
    // The uncertainty in that guess grows with how long it has been and how hard
    // the vehicle could plausibly have accelerated in the meantime.
    final predicted = _v!;
    final drift = _accelNoise * dt;
    var p = _variance + drift * drift;

    // --- Gate ----------------------------------------------------------------
    final innovation = z - predicted;
    final innovationSigma = math.sqrt(p + r);

    if (innovation.abs() > _rejectSigma * innovationSigma) {
      _rejected++;
      if (_rejected < _maxRejectsBeforeReset) {
        // Keep the prediction, but widen the uncertainty — we have just been told
        // something we do not believe, and refusing to believe it is itself a
        // reason to be less sure.
        _variance = p;
        return SpeedEstimate(
          metersPerSecond: predicted,
          sigmaMps: math.sqrt(_variance),
          rejectedOutlier: true,
        );
      }

      // Three in a row is no longer an outlier — it is the truth, and the filter
      // is the thing that is wrong. Re-latch onto reality.
      _v = z;
      _variance = r;
      _rejected = 0;
      return SpeedEstimate(
        metersPerSecond: _v!,
        sigmaMps: math.sqrt(_variance),
        rejectedOutlier: false,
      );
    }

    _rejected = 0;

    // --- Update --------------------------------------------------------------
    final gain = p / (p + r);
    _v = predicted + gain * innovation;
    p = (1 - gain) * p;
    _variance = p;

    // A vehicle cannot be doing less than nothing.
    if (_v! < 0) _v = 0;

    return SpeedEstimate(
      metersPerSecond: _v!,
      sigmaMps: math.sqrt(_variance),
      rejectedOutlier: false,
    );
  }

  void reset() {
    _v = null;
    _variance = 0;
    _rejected = 0;
  }
}

class SpeedEstimate {
  const SpeedEstimate({
    required this.metersPerSecond,
    required this.sigmaMps,
    required this.rejectedOutlier,
  });

  final double metersPerSecond;

  /// Posterior one-sigma error. Smaller than any single fix's, because it folds in
  /// the ones before it — and honestly so, since that is exactly what the maths
  /// entitles it to.
  final double sigmaMps;

  /// The last fix was discarded as physically implausible and this estimate is a
  /// prediction rather than a measurement. Surfaced so the UI can admit it is
  /// coasting rather than pretending it still has a fix.
  final bool rejectedOutlier;
}
