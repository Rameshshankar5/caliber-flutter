import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../design/typography.dart';
import 'seven_segment.dart';

/// The speedometer, styled as a modern performance instrument: a machined sport
/// bezel finished with a brake-caliper-red accent rim, a glossy black dome, white
/// numerals, an amber sweep, and a thin red needle with a counterweight tail.
///
/// The bezel is deliberately *not* toothed. A gear-tooth ring reads as a cog —
/// mechanical, but agricultural — so the outer edge here is a clean circle: a
/// milled metal band with fine knurling and a bright red lip, the way a
/// performance gauge or a camera lens is finished. The red is also a nod to the
/// name: a brake caliper.
///
/// Everything is drawn here rather than stacked as widgets, and that is not
/// tidiness. A centred Text widget has no idea where the needle is, and the first
/// version of this screen printed the digits straight across the needle hub. The
/// layout instead leans on a property of the dial itself: a 270° sweep leaves a 90°
/// wedge at the bottom that the needle is *geometrically incapable* of entering, at
/// any speed. The digital panel lives there, so it can never be crossed.
///
/// That wedge is the one deliberate departure from the reference art, which has a
/// nearly closed dial. Fidelity to a static promo image is not worth trading away a
/// guarantee that holds at runtime.
class GaugePainter extends CustomPainter {
  const GaugePainter({
    required this.speed,
    required this.maxSpeed,
    required this.redlineFrom,
    required this.unitLabel,
    required this.hasFix,
    required this.digitalSpeed,
    required this.sigma,
    required this.topSpeed,
  });

  /// Smoothed and animated, in display units. Drives the needle and the sweep.
  final double speed;

  /// The *unsmoothed* value. Drives the digits.
  ///
  /// A separate input on purpose. The needle is a picture of the speed and may be
  /// interpolated between fixes; the number is the measurement, and interpolating
  /// it would be inventing readings the receiver never gave.
  final double? digitalSpeed;

  /// Session top speed, for the MAX chip. Null until something has been recorded.
  final double? topSpeed;

  final double? sigma;
  final double maxSpeed;
  final double? redlineFrom;
  final String unitLabel;
  final bool hasFix;

  static const _startAngle = math.pi * 0.75; // lower-left
  static const _sweep = math.pi * 1.5; // 270°

  /// Six divisions: every scale the app offers (60/120/180/240) divides by six into
  /// a round number. Ten gave labels like 12, 24, 36 — which no car has ever had.
  static const _majors = 6;
  static const _minorsPer = 5;

  // The instrument's costume. Local rather than in the design tokens: nothing else
  // in the app should reach for these.
  static const _teeth = Color(0xFFB9C0CC);
  static const _teethDark = Color(0xFF6B7280);
  static const _bezel = Color(0xFF2A2D34);
  static const _bezelLit = Color(0xFF565C68);
  // The sport accent rim — brake-caliper red, with a specular lift and a shaded
  // side so it reads as a curved painted lip catching light rather than a flat
  // stroke.
  static const _rimRed = Color(0xFFE01F26);
  static const _rimHot = Color(0xFFFF6A5A);
  static const _rimRedDim = Color(0xFF5E0E10);
  static const _ringFace = Color(0xFF0B0C10);
  static const _domeTop = Color(0xFF0E1116);
  static const _domeGlow = Color(0xFF2C4A6B); // steel-blue specular lift
  static const _numeral = Color(0xFFF3F5F9);
  static const _tickDim = Color(0xFF6E7686);
  static const _amber = Color(0xFFFFB020);
  static const _needle = Color(0xFFE81C24);
  static const _needleDark = Color(0xFF8E0F14);
  static const _lcdOn = Color(0xFFFF2B2B);
  static const _lcdOff = Color(0x14FF2B2B); // the ghost segments
  static const _red = Color(0xFFE11D48);

  double _angleFor(double v) =>
      _startAngle + (v.clamp(0, maxSpeed) / maxSpeed) * _sweep;

  /// Where the red band starts: the user's limit if they set one, otherwise the top
  /// fifth of the scale — the way a redline belongs to the dial rather than to the
  /// driver.
  double get _redlineStart => redlineFrom ?? maxSpeed * 0.8;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = math.min(size.width, size.height) / 2 - 2;

    _paintBezel(canvas, c, r);
    _paintRedBand(canvas, c, r);
    _paintTicks(canvas, c, r);
    _paintNumerals(canvas, c, r);
    _paintDome(canvas, c, r * 0.58);
    _paintSweep(canvas, c, r * 0.52);
    _paintLcd(canvas, c, r);
    if (hasFix) _paintNeedle(canvas, c, r);
    _paintHub(canvas, c, r);
  }

  /// The sport bezel: a clean machined ring, not a cog. Five layers, outer to
  /// inner — a black seating rim, a red accent lip, a brushed-metal band, its fine
  /// knurling, and the dark groove that seats it all into the dial face.
  ///
  /// [r] is the full face radius; every band is placed as a fraction of it so the
  /// bezel scales with the gauge.
  void _paintBezel(Canvas canvas, Offset c, double r) {
    // Base disc under everything, so the rim never shows a transparent gap.
    canvas.drawCircle(c, r, Paint()..color = _domeTop);

    // 1) The accent lip at the very edge — Caliber's signature. A hot red ring
    //    that hugs the outer circle, so the silhouette stays round: a performance
    //    rim, not a gear. Brightest low and to the front, as if lit from there.
    final lipR = r * 0.965;
    canvas.drawCircle(
      c,
      lipR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.05
        ..shader = SweepGradient(
          colors: const [_rimRedDim, _rimRed, _rimHot, _rimRed, _rimRedDim],
          stops: const [0.0, 0.32, 0.5, 0.68, 1.0],
          transform: const GradientRotation(math.pi / 4),
        ).createShader(Rect.fromCircle(center: c, radius: lipR)),
    );
    // A thin bright specular hairline riding the top of the lip.
    canvas.drawCircle(
      c,
      lipR + r * 0.02,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.006
        ..color = _rimHot.withValues(alpha: 0.5),
    );

    // 2) The machined bezel band inboard of the lip: turned metal catching light
    //    from one side. A sweep gradient reads as brushed steel; a flat grey fill
    //    reads as a grey ring.
    final bezelR = r * 0.88;
    final bezelW = r * 0.10;
    canvas.drawCircle(
      c,
      bezelR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = bezelW
        ..shader = const SweepGradient(
          colors: [_bezel, _bezelLit, _bezel, _bezelLit, _bezel],
          stops: [0.0, 0.25, 0.5, 0.75, 1.0],
          transform: GradientRotation(-math.pi / 3),
        ).createShader(Rect.fromCircle(center: c, radius: bezelR)),
    );

    // 3) Fine knurling milled into that band — the grippy texture of a
    //    performance control. Many thin, shallow notches: numerous enough to read
    //    as texture, never as teeth. This is what replaces the gear look.
    const knurls = 160;
    final kOuter = bezelR + bezelW * 0.42;
    final kInner = bezelR - bezelW * 0.42;
    for (var i = 0; i < knurls; i++) {
      final a = (i / knurls) * 2 * math.pi;
      final dir = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(
        c + dir * kInner,
        c + dir * kOuter,
        Paint()
          ..color = (i.isEven ? _teeth : _teethDark).withValues(alpha: 0.16)
          ..strokeWidth = r * 0.004,
      );
    }

    // 4) The flat black face the numerals sit on.
    final faceR = r * 0.83;
    canvas.drawCircle(c, faceR, Paint()..color = _ringFace);

    // 5) The dark groove that seats the bezel into the face, with a hair of
    //    highlight on the face side so the step catches light.
    canvas.drawCircle(
      c,
      faceR + r * 0.01,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.02
        ..color = Colors.black.withValues(alpha: 0.85),
    );
    canvas.drawCircle(
      c,
      faceR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.005
        ..color = _bezelLit.withValues(alpha: 0.35),
    );
  }

  /// The red band across the top of the scale. Under the ticks, so the graduations
  /// stay readable across it.
  void _paintRedBand(Canvas canvas, Offset c, double r) {
    final start = _angleFor(_redlineStart);
    final end = _startAngle + _sweep;
    if (end <= start) return;

    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r * 0.755),
      start,
      end - start,
      false,
      Paint()
        ..color = _red.withValues(alpha: 0.9)
        ..strokeWidth = r * 0.028
        ..style = PaintingStyle.stroke,
    );
  }

  void _paintTicks(Canvas canvas, Offset c, double r) {
    const total = _majors * _minorsPer;

    for (var i = 0; i <= total; i++) {
      final frac = i / total;
      final angle = _startAngle + frac * _sweep;
      final major = i % _minorsPer == 0;
      final dir = Offset(math.cos(angle), math.sin(angle));

      final hot = frac * maxSpeed >= _redlineStart - 1e-9;

      final outer = r * 0.80;
      final inner = outer - (major ? r * 0.075 : r * 0.035);

      canvas.drawLine(
        c + dir * inner,
        c + dir * outer,
        Paint()
          ..color = hot ? _red : (major ? _numeral : _tickDim)
          ..strokeWidth = major ? r * 0.016 : r * 0.006
          ..strokeCap = StrokeCap.butt,
      );
    }
  }

  /// Numerals stay upright rather than being rotated onto their radius.
  ///
  /// The reference keeps them level, and it is right to: a number tilted 130° off
  /// vertical is a number you have to decode rather than read, and the whole
  /// argument for an analog dial is that it is read without decoding.
  void _paintNumerals(Canvas canvas, Offset c, double r) {
    for (var i = 0; i <= _majors; i++) {
      final frac = i / _majors;
      final angle = _startAngle + frac * _sweep;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final value = (frac * maxSpeed).round();
      final hot = frac * maxSpeed >= _redlineStart - 1e-9;

      final tp = TextPainter(
        text: TextSpan(
          text: '$value',
          style: TextStyle(
            fontFamily: AppFonts.ui,
            fontSize: r * 0.105,
            fontWeight: FontWeight.w700,
            color: hot ? _red : _numeral,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final at = c + dir * (r * 0.655);
      tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
    }
  }

  /// The glossy inner dome: dark at the crown, with a steel-blue specular lift
  /// toward the bottom, as if a light source sits low and in front of the glass.
  void _paintDome(Canvas canvas, Offset c, double r) {
    final rect = Rect.fromCircle(center: c, radius: r);

    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_domeTop, const Color(0xFF11161D), _domeGlow],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(rect),
    );

    // The rim that separates the dome from the numeral ring.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = _bezelLit.withValues(alpha: 0.5)
        ..strokeWidth = r * 0.018
        ..style = PaintingStyle.stroke,
    );
  }

  /// The thin amber arc that tracks the current speed inside the dome.
  void _paintSweep(Canvas canvas, Offset c, double r) {
    final rect = Rect.fromCircle(center: c, radius: r);

    // The unlit track: faint, but present, so the arc has somewhere to travel and
    // the dial does not look broken at rest.
    canvas.drawArc(
      rect,
      _startAngle,
      _sweep,
      false,
      Paint()
        ..color = _amber.withValues(alpha: 0.10)
        ..strokeWidth = r * 0.035
        ..style = PaintingStyle.stroke,
    );

    // Gated above a floor rather than above zero: a round cap on a near-zero arc
    // paints a coloured dot at the origin, which reads as a bug sitting on the dial.
    if (!hasFix || speed <= maxSpeed * 0.004) return;

    final extent = (speed.clamp(0, maxSpeed) / maxSpeed) * _sweep;
    final over = speed >= _redlineStart;
    final colour = over ? _red : _amber;

    canvas.drawArc(
      rect,
      _startAngle,
      extent,
      false,
      Paint()
        ..color = colour.withValues(alpha: 0.45)
        ..strokeWidth = r * 0.07
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.05),
    );
    canvas.drawArc(
      rect,
      _startAngle,
      extent,
      false,
      Paint()
        ..color = colour
        ..strokeWidth = r * 0.035
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );
  }

  /// The digital panel, in the bottom wedge the needle cannot reach.
  void _paintLcd(Canvas canvas, Offset c, double r) {
    final text = hasFix && digitalSpeed != null
        ? digitalSpeed!.round().clamp(0, 999).toString()
        : '---';

    // Right-aligned within a fixed three-digit field, so the number does not shift
    // sideways as it crosses 9→10→100. A readout that dances is a readout you
    // cannot glance at, which is the only way anyone reads a speedometer.
    final padded = text.padLeft(3);

    final digitH = r * 0.19;
    final size = SevenSegment.measure(padded, digitH);

    final centre = c + Offset(0, r * 0.47);

    final panel = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: centre,
        width: size.width + r * 0.16,
        height: size.height + r * 0.20,
      ),
      Radius.circular(r * 0.035),
    );

    canvas.drawRRect(panel, Paint()..color = const Color(0xFF07080A));
    canvas.drawRRect(
      panel,
      Paint()
        ..color = _bezelLit.withValues(alpha: 0.6)
        ..strokeWidth = r * 0.005
        ..style = PaintingStyle.stroke,
    );

    SevenSegment.paint(
      canvas,
      Offset(centre.dx - size.width / 2, panel.top + r * 0.035),
      padded,
      digitH,
      on: hasFix ? _lcdOn : _lcdOff,
      // The ghost segments — the unlit bars that are still physically there behind
      // the glass. This is the detail that makes it read as a display instead of a
      // font, and it is the whole reason these digits are drawn rather than typed.
      off: _lcdOff,
      glow: hasFix ? r * 0.012 : 0,
    );

    final unit = TextPainter(
      text: TextSpan(
        text: unitLabel,
        style: TextStyle(
          fontFamily: AppFonts.ui,
          fontSize: r * 0.062,
          fontWeight: FontWeight.w700,
          fontStyle: FontStyle.italic,
          letterSpacing: 1,
          color: _amber,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    unit.paint(
      canvas,
      Offset(centre.dx - unit.width / 2, panel.bottom - unit.height - r * 0.028),
    );

    _paintMaxChip(canvas, c, r);
  }

  /// The session top speed, echoing the reference's `180 / max speed` badge.
  void _paintMaxChip(Canvas canvas, Offset c, double r) {
    final top = topSpeed;
    if (top == null || top <= 0) return;

    final tp = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(
            text: '${top.round()}',
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: r * 0.075,
              fontWeight: FontWeight.w700,
              color: _numeral,
            ),
          ),
          TextSpan(
            text: '  MAX',
            style: TextStyle(
              fontFamily: AppFonts.ui,
              fontSize: r * 0.048,
              fontWeight: FontWeight.w600,
              letterSpacing: 1,
              color: _tickDim,
            ),
          ),
        ],
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    // Above the hub, in the upper dome — the only other region of the face with no
    // needle traffic worth speaking of at typical road speeds.
    final at = c + Offset(0, -r * 0.30);
    tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
  }

  /// A long thin blade with a counterweight tail past the pivot.
  ///
  /// The tail is most of why a real needle reads as a real needle: it is a balanced
  /// lever pivoting about its centre, not a line drawn outward from a dot.
  void _paintNeedle(Canvas canvas, Offset c, double r) {
    final angle = _angleFor(speed);
    final dir = Offset(math.cos(angle), math.sin(angle));
    final perp = Offset(-dir.dy, dir.dx);

    final tip = c + dir * (r * 0.74);
    final w = r * 0.013;

    // The blade: wide at the pivot, tapering to a point.
    final blade = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo((c + perp * w).dx, (c + perp * w).dy)
      ..lineTo((c - perp * w).dx, (c - perp * w).dy)
      ..close();

    // The counterweight: short, blunt, on the opposite side of the pivot.
    final tailEnd = c - dir * (r * 0.16);
    final tailW = w * 1.9;
    final tail = Path()
      ..moveTo((c + perp * tailW).dx, (c + perp * tailW).dy)
      ..lineTo((tailEnd + perp * tailW * 0.75).dx,
          (tailEnd + perp * tailW * 0.75).dy)
      ..lineTo((tailEnd - perp * tailW * 0.75).dx,
          (tailEnd - perp * tailW * 0.75).dy)
      ..lineTo((c - perp * tailW).dx, (c - perp * tailW).dy)
      ..close();

    final shadow = Paint()
      ..color = Colors.black.withValues(alpha: 0.55)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.02);

    canvas.save();
    canvas.translate(r * 0.012, r * 0.012);
    canvas.drawPath(blade, shadow);
    canvas.drawPath(tail, shadow);
    canvas.restore();

    canvas.drawPath(blade, Paint()..color = _needle);
    canvas.drawPath(tail, Paint()..color = _needleDark);
  }

  /// The machined pivot cap the needle turns on.
  void _paintHub(Canvas canvas, Offset c, double r) {
    canvas.drawCircle(
      c,
      r * 0.062,
      Paint()
        ..shader = const RadialGradient(
          colors: [_bezelLit, Color(0xFF0E1116)],
        ).createShader(Rect.fromCircle(center: c, radius: r * 0.062)),
    );
    canvas.drawCircle(
      c,
      r * 0.062,
      Paint()
        ..color = _bezel
        ..strokeWidth = r * 0.006
        ..style = PaintingStyle.stroke,
    );
    canvas.drawCircle(c, r * 0.016, Paint()..color = _needle);
  }

  @override
  bool shouldRepaint(GaugePainter old) =>
      old.speed != speed ||
      old.digitalSpeed != digitalSpeed ||
      old.topSpeed != topSpeed ||
      old.sigma != sigma ||
      old.maxSpeed != maxSpeed ||
      old.redlineFrom != redlineFrom ||
      old.hasFix != hasFix ||
      old.unitLabel != unitLabel;
}
