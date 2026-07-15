import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A seven-segment display, drawn segment by segment.
///
/// Deliberately not a font. A real seven-segment display shows its *unlit*
/// segments as faint ghosts — the dark bars of the digit that is not currently
/// being displayed are still physically there behind the glass — and that single
/// detail is most of what makes one read as a physical instrument rather than a
/// typeface pretending to be one. No font can do it, because a font only draws the
/// lit strokes.
///
/// So each digit is composed here from the classic seven segments:
///
///        aaa
///       f   b
///       f   b
///        ggg
///       e   c
///       e   c
///        ddd
///
/// Each is a tapered hexagon rather than a rectangle, because on real displays the
/// segments are mitred where they meet so the corners close up cleanly.
abstract final class SevenSegment {
  const SevenSegment._();

  /// Which segments are lit, in `abcdefg` order.
  static const _digits = <String, List<bool>>{
    //          a      b      c      d      e      f      g
    '0': [true, true, true, true, true, true, false],
    '1': [false, true, true, false, false, false, false],
    '2': [true, true, false, true, true, false, true],
    '3': [true, true, true, true, false, false, true],
    '4': [false, true, true, false, false, true, true],
    '5': [true, false, true, true, false, true, true],
    '6': [true, false, true, true, true, true, true],
    '7': [true, true, true, false, false, false, false],
    '8': [true, true, true, true, true, true, true],
    '9': [true, true, true, true, false, true, true],
    '-': [false, false, false, false, false, false, true],
    ' ': [false, false, false, false, false, false, false],
  };

  /// Width of a digit as a fraction of its height. Real displays are tall and
  /// narrow; 0.58 is about the proportion of a classic LED numeral.
  static const _aspect = 0.58;

  /// Gap between digits, as a fraction of digit height.
  static const _tracking = 0.16;

  /// Segment thickness, as a fraction of digit height.
  static const _thickness = 0.135;

  /// Forward lean, in radians. Seven-segment displays are almost always italic —
  /// upright ones look like a spreadsheet.
  static const _slant = 0.10;

  static Size measure(String text, double height) {
    final w = text.length * height * _aspect +
        math.max(0, text.length - 1) * height * _tracking;
    return Size(w + height * _slant, height);
  }

  /// Paints [text] with its top-left at [origin].
  ///
  /// [off] is the ghost colour for unlit segments. Pass fully transparent to get a
  /// plain digital font look — but the ghosts are the whole point, so don't.
  static void paint(
    Canvas canvas,
    Offset origin,
    String text,
    double height, {
    required Color on,
    required Color off,
    double glow = 0,
  }) {
    final dw = height * _aspect;
    final step = dw + height * _tracking;

    canvas.save();
    // Shear about the baseline, so the digits lean forward from their feet rather
    // than sliding sideways.
    canvas.translate(origin.dx, origin.dy);
    canvas.transform(
      Float64List.fromList([
        1, 0, 0, 0, //
        -_slant, 1, 0, 0, //
        0, 0, 1, 0, //
        height * _slant, 0, 0, 1, //
      ]),
    );

    for (var i = 0; i < text.length; i++) {
      final segments = _digits[text[i]] ?? _digits[' ']!;
      _paintDigit(
        canvas,
        Offset(i * step, 0),
        dw,
        height,
        segments,
        on: on,
        off: off,
        glow: glow,
      );
    }

    canvas.restore();
  }

  static void _paintDigit(
    Canvas canvas,
    Offset at,
    double w,
    double h,
    List<bool> segments, {
    required Color on,
    required Color off,
    required double glow,
  }) {
    final t = h * _thickness;

    // Inset so adjacent segments mitre together instead of overlapping into a
    // blob at the corners.
    final gap = t * 0.22;

    final midY = at.dy + h / 2;
    final left = at.dx;
    final right = at.dx + w;
    final top = at.dy;
    final bottom = at.dy + h;

    final paths = <Path>[
      _horizontal(left, right, top, t, gap), // a — top
      _vertical(right, top, midY, t, gap), // b — upper right
      _vertical(right, midY, bottom, t, gap), // c — lower right
      _horizontal(left, right, bottom, t, gap), // d — bottom
      _vertical(left, midY, bottom, t, gap), // e — lower left
      _vertical(left, top, midY, t, gap), // f — upper left
      _horizontal(left, right, midY, t, gap), // g — middle
    ];

    for (var i = 0; i < 7; i++) {
      final lit = segments[i];

      if (lit && glow > 0) {
        canvas.drawPath(
          paths[i],
          Paint()
            ..color = on.withValues(alpha: 0.55)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, glow),
        );
      }

      canvas.drawPath(paths[i], Paint()..color = lit ? on : off);
    }
  }

  /// A horizontal segment centred on [y], mitred to a point at each end.
  static Path _horizontal(
    double x1,
    double x2,
    double y,
    double t,
    double gap,
  ) {
    final half = t / 2;
    final a = x1 + gap;
    final b = x2 - gap;

    return Path()
      ..moveTo(a, y)
      ..lineTo(a + half, y - half)
      ..lineTo(b - half, y - half)
      ..lineTo(b, y)
      ..lineTo(b - half, y + half)
      ..lineTo(a + half, y + half)
      ..close();
  }

  /// A vertical segment centred on [x], mitred to a point at each end.
  static Path _vertical(
    double x,
    double y1,
    double y2,
    double t,
    double gap,
  ) {
    final half = t / 2;
    final a = y1 + gap;
    final b = y2 - gap;

    return Path()
      ..moveTo(x, a)
      ..lineTo(x + half, a + half)
      ..lineTo(x + half, b - half)
      ..lineTo(x, b)
      ..lineTo(x - half, b - half)
      ..lineTo(x - half, a + half)
      ..close();
  }
}
