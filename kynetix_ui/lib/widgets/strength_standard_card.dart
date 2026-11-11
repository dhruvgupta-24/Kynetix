import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/strength_standards_service.dart';

/// A card displaying a lifter's strength tier, bodyweight ratio, and progress
/// towards the next milestone according to aggregate strength standards.
class StrengthStandardCard extends StatelessWidget {
  final StrengthStandardResult result;

  const StrengthStandardCard({
    super.key,
    required this.result,
  });

  Color _tierColor(StrengthTier tier) => switch (tier) {
    StrengthTier.beginner     => const Color(0xFF94A3B8), // Slate 400
    StrengthTier.novice       => const Color(0xFF38BDF8), // Sky 400
    StrengthTier.intermediate => const Color(0xFFA855F7), // Purple 500
    StrengthTier.advanced     => KColor.ember,            // Ember Flame
    StrengthTier.elite        => const Color(0xFFFBBF24), // Amber Gold
  };

  @override
  Widget build(BuildContext context) {
    final activeColor = _tierColor(result.tier);
    final isDark = KColor.isDark;

    return Container(
      decoration: BoxDecoration(
        color: KColor.fg.withValues(alpha: isDark ? 0.04 : 0.03),
        borderRadius: KRadius.lg,
        border: Border.all(
          color: isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border,
          width: 1,
        ),
      ),
      padding: const EdgeInsets.all(KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header: Title & Tier Badge
          Row(
            children: [
              Icon(
                Icons.military_tech_rounded,
                size: 20,
                color: activeColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Strength Standard',
                  style: KText.caption.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                    fontSize: 13,
                    color: KColor.textSecondary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: activeColor.withValues(alpha: isDark ? 0.16 : 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: activeColor.withValues(alpha: isDark ? 0.35 : 0.25),
                    width: 1,
                  ),
                ),
                child: Text(
                  result.tier.displayName,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: activeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // ── Headline: Ratio & E1RM vs Bodyweight
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                '${result.ratio.toStringAsFixed(2)}×',
                style: KText.display.copyWith(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                  color: KColor.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'bodyweight',
                style: KText.body.copyWith(
                  color: KColor.textSecondary,
                  fontSize: 13,
                ),
              ),
              const Spacer(),
              Text(
                '${result.bestE1rmKg.toStringAsFixed(1)} kg 1RM',
                style: KText.numSmall.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: KColor.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // ── Stepped Tier Roadmap
          Row(
            children: [
              for (final tier in StrengthTier.values) ...[
                Expanded(
                  child: _TierStepSegment(
                    tier: tier,
                    isCompleted: tier.index < result.tier.index,
                    isCurrent: tier == result.tier,
                    color: _tierColor(tier),
                  ),
                ),
                if (tier != StrengthTier.elite) const SizedBox(width: 4),
              ],
            ],
          ),
          const SizedBox(height: 10),

          // ── Progress Bar & Next Tier Milestone
          if (result.nextTier != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: result.progressFraction,
                minHeight: 5,
                backgroundColor: KColor.fg.withValues(alpha: isDark ? 0.08 : 0.06),
                valueColor: AlwaysStoppedAnimation<Color>(activeColor),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    result.kgToNextTier != null
                        ? '+${result.kgToNextTier!.toStringAsFixed(1)} kg to ${result.nextTier!.displayName}'
                        : 'Advancing to ${result.nextTier!.displayName}',
                    style: KText.caption.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: KColor.textSecondary,
                    ),
                  ),
                ),
                Text(
                  '${(result.progressFraction * 100).round()}%',
                  style: KText.caption.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: activeColor,
                  ),
                ),
              ],
            ),
          ] else ...[
            Row(
              children: [
                Icon(Icons.stars_rounded, size: 16, color: activeColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Top 5% lifter. Elite strength standard achieved!',
                    style: KText.caption.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: activeColor,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _TierStepSegment extends StatelessWidget {
  final StrengthTier tier;
  final bool isCompleted;
  final bool isCurrent;
  final Color color;

  const _TierStepSegment({
    required this.tier,
    required this.isCompleted,
    required this.isCurrent,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = KColor.isDark;
    final bg = isCurrent
        ? color.withValues(alpha: isDark ? 0.28 : 0.20)
        : isCompleted
            ? color.withValues(alpha: isDark ? 0.16 : 0.10)
            : KColor.fg.withValues(alpha: isDark ? 0.05 : 0.03);

    final borderColor = isCurrent
        ? color
        : isCompleted
            ? color.withValues(alpha: 0.40)
            : KColor.fg.withValues(alpha: 0.08);

    return Column(
      children: [
        Container(
          height: 6,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: borderColor, width: isCurrent ? 1.5 : 1),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          tier.displayName[0],
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 10,
            fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
            color: isCurrent
                ? color
                : isCompleted
                    ? color.withValues(alpha: 0.70)
                    : KColor.textSecondary.withValues(alpha: 0.50),
          ),
        ),
      ],
    );
  }
}
