/// The design system's raw values. Nothing outside this file should contain a
/// hex literal or a magic pixel count.
///
/// The app is dark-only, and that is a product decision rather than a shortcut:
/// two of its surfaces (the camera HUD and the night-time speedometer) are
/// looked at in low light with the user's eyes adapted to a dark room or a dark
/// road, and a light theme on either would be actively hostile.
library;

import 'package:flutter/widgets.dart';


/// OLED-leaning slate ramp. The background is a true near-black so the camera
/// HUD's chrome disappears into the viewfinder instead of framing it in grey.
abstract final class AppColors {
  const AppColors._();

  static const background = Color(0xFF0B1120);
  static const surface = Color(0xFF0F172A);
  static const surfaceRaised = Color(0xFF1A2439);
  static const surfaceOverlay = Color(0xFF232F49);

  static const border = Color(0xFF2A3852);
  static const borderStrong = Color(0xFF3D4E6C);

  static const textPrimary = Color(0xFFF1F5F9);
  static const textSecondary = Color(0xFF94A3B8);
  static const textTertiary = Color(0xFF64748B);

  /// The instrument's "live" colour: crosshair lock, active tool, primary CTA.
  static const accent = Color(0xFF38BDF8);
  static const accentDim = Color(0xFF0EA5E9);

  /// Confirmed / placed / high confidence.
  static const success = Color(0xFF22C55E);

  /// Degraded but usable — a low-confidence hit, a grazing ray, a coarse GPS
  /// fix. This colour means "the number is real but soft", and it earns its own
  /// slot precisely so that state is never rendered the same as a good one.
  static const warning = Color(0xFFF59E0B);

  static const danger = Color(0xFFEF4444);

  /// Scrim behind sheets over the camera. Heavy enough that a readout stays
  /// legible against a bright viewfinder.
  static const scrim = Color(0xCC020617);
}

/// 4pt rhythm.
abstract final class Space {
  const Space._();

  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const xxxl = 48.0;
}

abstract final class Radii {
  const Radii._();

  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 20.0;
  static const pill = 999.0;
}

/// Micro-interactions land in the 150–300ms band; anything the user is waiting
/// on rather than watching gets the short end of it.
abstract final class Motion {
  const Motion._();

  static const fast = Duration(milliseconds: 150);
  static const base = Duration(milliseconds: 220);
  static const slow = Duration(milliseconds: 320);

  static const enter = Curves.easeOutCubic;

  /// Exits run shorter than entrances — a UI that takes as long to get out of
  /// the way as it did to arrive feels sluggish.
  static const exit = Curves.easeInCubic;
}
