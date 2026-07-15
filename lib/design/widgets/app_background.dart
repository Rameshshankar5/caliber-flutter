import 'package:flutter/material.dart';

/// The app's backdrop: carbon-fibre twill, everywhere.
///
/// This is the third attempt, and the previous two are worth recording because
/// each failed for a different reason:
///
///   1. **Drifting coloured aurora.** Fine on a sparse screen, bad under a full
///      page — coloured light pooling behind cards and body text tinted the whole
///      UI and made it look washed-out. A background must never colour the content
///      on top of it.
///   2. **Brushed metal with a moving sheen.** Monochrome, so it fixed the tinting,
///      but the travelling highlight still drew the eye, and a background that
///      draws the eye is competing with the readouts it exists to sit behind.
///
/// Carbon works because it is *texture without event*: dense, monochrome, and
/// completely static. There is nothing in it for the eye to track. It also matches
/// what the instruments would actually be mounted on, which is why it reads as a
/// surface rather than as wallpaper.
///
/// Static is the feature, not a compromise. It rasterises once and never repaints,
/// so on a mid-range phone it costs nothing per frame.
class AppBackground extends StatelessWidget {
  const AppBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              size: Size.infinite,
              painter: _CarbonPainter(),
              isComplex: true,
              willChange: false,
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _CarbonPainter extends CustomPainter {
  const _CarbonPainter();

  /// One woven cell. Small enough to read as a texture rather than a grid of
  /// tiles, large enough not to alias into mush on a 720p screen.
  static const _cell = 9.0;

  static const _base = Color(0xFF0A0B0D);
  static const _weaveDark = Color(0xFF121418);
  static const _weaveLight = Color(0xFF1D2128);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _base);

    final cols = (size.width / _cell).ceil() + 1;
    final rows = (size.height / _cell).ceil() + 1;

    for (var row = 0; row < rows; row++) {
      for (var col = 0; col < cols; col++) {
        final rect = Rect.fromLTWH(col * _cell, row * _cell, _cell, _cell);

        // 2x2 twill: alternate cells run their fibres the other way. That
        // alternation is what gives carbon its chequerboard-of-diagonals look —
        // without it you just have diagonal stripes.
        final flipped = (row + col).isEven;

        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: flipped ? Alignment.topLeft : Alignment.bottomLeft,
              end: flipped ? Alignment.bottomRight : Alignment.topRight,
              colors: const [_weaveLight, _weaveDark],
            ).createShader(rect),
        );
      }
    }

    // A broad, fixed sheen, so the surface has a direction of light and does not
    // read as flat wallpaper. Fixed, not moving — see the class doc.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.035),
            Colors.white.withValues(alpha: 0.0),
            Colors.black.withValues(alpha: 0.25),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Offset.zero & size),
    );

    // Corners pulled down, so cards and readouts always sit in the brighter middle
    // of the frame and keep their contrast.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = RadialGradient(
          radius: 0.85,
          colors: [
            Colors.black.withValues(alpha: 0.0),
            Colors.black.withValues(alpha: 0.6),
          ],
          stops: const [0.45, 1.0],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_CarbonPainter oldDelegate) => false;
}
