import 'package:flutter/material.dart';

import 'tokens.dart';

/// Two families, with a hard split in responsibility.
///
/// Inter carries language: labels, copy, buttons, coaching text.
///
/// JetBrains Mono carries *numbers that change* — the live length, the speed,
/// the tilt angle, the g-force. This is not decoration. In a proportional font
/// a `1` is narrower than a `7`, so a readout ticking 1.408 → 1.411 → 1.417
/// reflows on every frame and the digits shimmy under the eye of someone who is
/// trying to hold a phone steady and read a measurement off it. Monospaced
/// digits pin every glyph to the same advance width, so only the digit that
/// changed appears to change.
abstract final class AppFonts {
  const AppFonts._();

  static const ui = 'Inter';
  static const mono = 'JetBrainsMono';

  /// Inter ships proportional figures by default, so any *proportional* text
  /// that still needs column alignment — a stat row, a unit table — must opt in
  /// to tabular figures explicitly.
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];
}

/// The numeric readout scale. Separate from [TextTheme] on purpose: these are
/// instrument faces, not body copy, and they should not inherit the text
/// theme's tracking or line height.
abstract final class ReadoutText {
  const ReadoutText._();

  /// The hero number on a tool screen. One per screen, and it is the reason the
  /// screen exists.
  static const TextStyle hero = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 64,
    fontWeight: FontWeight.w700,
    height: 1.0,
    letterSpacing: -2,
    color: AppColors.textPrimary,
  );

  /// The live value on a HUD, where it overlays the camera and must stay legible
  /// against whatever the user happens to be pointing at.
  static const TextStyle large = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 40,
    fontWeight: FontWeight.w700,
    height: 1.05,
    letterSpacing: -1,
    color: AppColors.textPrimary,
  );

  static const TextStyle medium = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 24,
    fontWeight: FontWeight.w500,
    height: 1.1,
    color: AppColors.textPrimary,
  );

  static const TextStyle small = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    height: 1.2,
    color: AppColors.textSecondary,
  );

  /// The unit suffix, and the ± tolerance beside a length. Deliberately quieter
  /// than the number it qualifies, but never hidden — see [ReadoutText.hero]'s
  /// callers: a length is not allowed on screen without its uncertainty.
  static const TextStyle unit = TextStyle(
    fontFamily: AppFonts.ui,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    height: 1.2,
    color: AppColors.textTertiary,
  );
}

/// Section labels above readouts and in tool cards: short, wide-tracked,
/// upper-case. The one place tracking is opened up, because a 4-character label
/// like "TILT" needs the width to read as a label rather than a typo.
const TextStyle kOverline = TextStyle(
  fontFamily: AppFonts.ui,
  fontSize: 11,
  fontWeight: FontWeight.w600,
  letterSpacing: 1.2,
  height: 1.2,
  color: AppColors.textTertiary,
);

TextTheme buildTextTheme() => const TextTheme(
      displayLarge: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 34,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.8,
        color: AppColors.textPrimary,
      ),
      headlineMedium: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
        color: AppColors.textPrimary,
      ),
      titleLarge: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
      titleMedium: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
      titleSmall: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AppColors.textSecondary,
      ),
      // 16px floor on body text, 1.5 line height. The coaching copy on the HUD
      // is read at arm's length by someone concentrating on holding still.
      bodyLarge: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 16,
        fontWeight: FontWeight.w400,
        height: 1.5,
        color: AppColors.textPrimary,
      ),
      bodyMedium: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.5,
        color: AppColors.textSecondary,
      ),
      bodySmall: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 13,
        fontWeight: FontWeight.w400,
        height: 1.45,
        color: AppColors.textSecondary,
      ),
      labelLarge: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
      labelMedium: TextStyle(
        fontFamily: AppFonts.ui,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: AppColors.textSecondary,
      ),
    );
