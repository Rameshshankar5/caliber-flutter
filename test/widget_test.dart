// Caliber's real logic (the Kalman speed filter, the motion gate) is exercised by
// hand on-device; this is a lightweight guard that the gauge's seven-segment
// readout constructs, measures, and paints without throwing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:caliber/tools/speed/seven_segment.dart';

void main() {
  test('seven-segment measures a three-digit field to a positive size', () {
    final size = SevenSegment.measure('120', 40);
    expect(size.width, greaterThan(0));
    expect(size.height, 40);
  });

  test('the LCD placeholders measure without throwing', () {
    expect(() => SevenSegment.measure('---', 24), returnsNormally);
    expect(() => SevenSegment.measure('  8', 24), returnsNormally);
  });

  testWidgets('a seven-segment readout paints without error', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: CustomPaint(size: Size(200, 120), painter: _Probe()),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}

class _Probe extends CustomPainter {
  const _Probe();
  @override
  void paint(Canvas canvas, Size size) {
    SevenSegment.paint(
      canvas,
      Offset.zero,
      '088',
      size.height,
      on: const Color(0xFFFF2B2B),
      off: const Color(0x14FF2B2B),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
