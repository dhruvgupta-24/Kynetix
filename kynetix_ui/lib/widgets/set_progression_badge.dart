import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/set_progression_trend.dart';

/// A compact, high-contrast micro-badge showing progressive overload comparison
/// for a logged set against last session's counterpart.
class SetProgressionBadge extends StatelessWidget {
  final SetProgressionTrendResult trend;

  const SetProgressionBadge({
    super.key,
    required this.trend,
  });

  @override
  Widget build(BuildContext context) {
    final (tintColor, bgAlpha, borderAlpha) = switch (trend.direction) {
      // Up is ink: the protein colour means protein and nothing else.
      ProgressionDirection.up => (
        KColor.ink,
        KColor.isDark ? 0.18 : 0.12,
        KColor.isDark ? 0.40 : 0.28,
      ),
      ProgressionDirection.same => (
        KColor.textSecondary,
        KColor.isDark ? 0.08 : 0.06,
        KColor.isDark ? 0.16 : 0.12,
      ),
      ProgressionDirection.down => (
        KColor.fat,
        KColor.isDark ? 0.16 : 0.10,
        KColor.isDark ? 0.35 : 0.24,
      ),
    };

    return Semantics(
      label: trend.accessibleLabel,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
        decoration: BoxDecoration(
          color: tintColor.withValues(alpha: bgAlpha),
          borderRadius: KRadius.xs,
          border: Border.all(
            color: tintColor.withValues(alpha: borderAlpha),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              trend.glyph,
              style: KText.numSmall.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: tintColor,
                height: 1.1,
              ),
            ),
            if (!trend.isSame) ...[
              const SizedBox(width: 3),
              Text(
                trend.compactLabel,
                style: KText.numSmall.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tintColor,
                  height: 1.1,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
