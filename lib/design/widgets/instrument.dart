/// Shared instrument chrome. Every tool screen is built from these, so a fix to
/// legibility or touch-target size lands everywhere at once.
library;

import 'package:flutter/material.dart';

import '../tokens.dart';
import '../typography.dart';


/// A big number with its unit and, where the value has one, its uncertainty.
///
/// The `±` is a required parameter rather than an optional flourish. Every
/// number this app shows is an estimate from noisy sensors, and a bare figure
/// reads as a fact — so the type makes you say how wrong it might be, or
/// explicitly say that it has no meaningful tolerance (`sigma: null`).
class Readout extends StatelessWidget {
  const Readout({
    super.key,
    required this.value,
    required this.unit,
    required this.sigma,
    this.label,
    this.style,
    this.color,
  });

  /// Pre-formatted. Formatting is a units concern, not a rendering one.
  final String value;
  final String unit;

  /// The `±` string, already formatted and in the same unit. Null means the
  /// quantity genuinely has no tolerance to report (a compass heading, a raw
  /// sensor reading) — not "we could not be bothered".
  final String? sigma;

  final String? label;
  final TextStyle? style;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final numeral = (style ?? ReadoutText.hero).copyWith(color: color);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Text(label!, style: kOverline),
          const SizedBox(height: Space.sm),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                value,
                style: numeral,
                maxLines: 1,
                // The number never shrinks to fit — a readout that silently
                // changes size as the value grows is unreadable at a glance,
                // which is the only way anyone reads it.
                overflow: TextOverflow.visible,
                softWrap: false,
              ),
            ),
            const SizedBox(width: Space.sm),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(unit, style: ReadoutText.unit),
            ),
          ],
        ),
        if (sigma != null) ...[
          const SizedBox(height: Space.xs),
          Text('± $sigma $unit', style: ReadoutText.small),
        ],
      ],
    );
  }
}

/// A small status pill. Carries an icon as well as a colour, because colour
/// alone is not allowed to be the signal.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.md,
        vertical: Space.sm,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(Radii.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: Space.sm),
          Text(
            label,
            style: TextStyle(
              fontFamily: AppFonts.ui,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: Space.xs),
            Icon(Icons.chevron_right, size: 15, color: color),
          ],
        ],
      ),
    );

    if (onTap == null) return pill;

    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.pill),
        child: pill,
      ),
    );
  }
}

/// The panel that holds a readout on a tool screen.
class InstrumentPanel extends StatelessWidget {
  const InstrumentPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(Space.xl),
  });

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: child,
    );
  }
}

/// A label/value line. Uses tabular figures so a column of these stays aligned
/// as the values change.
class StatLine extends StatelessWidget {
  const StatLine({
    super.key,
    required this.label,
    required this.value,
    this.color,
  });

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontFamily: AppFonts.ui,
              fontSize: 14,
              color: AppColors.textSecondary,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              fontFeatures: AppFonts.tabular,
              color: color ?? AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Coaching copy on a HUD: one short, actionable sentence over the camera.
///
/// Crossfades rather than cutting, because these change while the user is
/// concentrating on holding a phone still and a hard swap in their peripheral
/// vision reads as a glitch.
class CoachBanner extends StatelessWidget {
  const CoachBanner({
    super.key,
    required this.message,
    required this.icon,
    this.color = AppColors.textPrimary,
  });

  final String message;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Motion.base,
      switchInCurve: Motion.enter,
      switchOutCurve: Motion.exit,
      child: Container(
        key: ValueKey(message),
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.md,
        ),
        decoration: BoxDecoration(
          color: AppColors.scrim,
          borderRadius: BorderRadius.circular(Radii.pill),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: Space.md),
            Flexible(
              child: Text(
                message,
                style: TextStyle(
                  fontFamily: AppFonts.ui,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
