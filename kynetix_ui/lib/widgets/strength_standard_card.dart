import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/strength_standards_service.dart';

/// A card displaying a lifter's strength tier, bodyweight ratio, and progress
/// towards the next milestone according to aggregate strength standards.
///
/// Palette: the tier you are at wears ember, the one accent; tiers behind
/// you are ink, tiers ahead are an empty track. Tiers are told apart by
/// more than colour too: the name in the badge, a filled or empty step, and
/// the current step drawn taller with a bold initial.
class StrengthStandardCard extends StatelessWidget {
  final StrengthStandardResult result;

  const StrengthStandardCard({
    super.key,
    required this.result,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = KColor.ember;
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
              ExcludeSemantics(
                child: Icon(
                  Icons.military_tech_rounded,
                  size: 20,
                  color: KColor.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Strength standard',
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
                  borderRadius: KRadius.pill,
                  border: Border.all(
                    color: activeColor.withValues(alpha: isDark ? 0.35 : 0.25),
                    width: 1,
                  ),
                ),
                child: Text(
                  result.tier.displayName,
                  style: KText.label.copyWith(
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
                  fontWeight: FontWeight.w700,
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

          // ── Stepped Tier Roadmap (one spoken line, not five initials)
          Semantics(
            label: '${result.tier.displayName}, tier ${result.tier.index + 1} of ${StrengthTier.values.length}',
            child: ExcludeSemantics(
              child: Row(
                // Initials share one line; the current step rises above.
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final tier in StrengthTier.values) ...[
                    Expanded(
                      child: _TierStepSegment(
                        tier: tier,
                        isCompleted: tier.index < result.tier.index,
                        isCurrent: tier == result.tier,
                      ),
                    ),
                    if (tier != StrengthTier.elite) const SizedBox(width: 4),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // ── Progress Bar & Next Tier Milestone
          if (result.nextTier != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: result.progressFraction,
                minHeight: 5,
                backgroundColor: KColor.track,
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
                ExcludeSemantics(child: Icon(Icons.stars_rounded, size: 16, color: activeColor)),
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

  const _TierStepSegment({
    required this.tier,
    required this.isCompleted,
    required this.isCurrent,
  });

  @override
  Widget build(BuildContext context) {
    // Reached: ember, taller, bold initial. Passed: ink, filled. Ahead: an
    // empty track with a muted initial.
    final fill = isCurrent
        ? KColor.ember
        : isCompleted
            ? KColor.textSecondary
            : KColor.track;
    final initial = isCurrent
        ? KColor.ember
        : isCompleted
            ? KColor.textSecondary
            : KColor.textMuted;

    return Column(
      children: [
        Container(
          height: isCurrent ? 8 : 6,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: KRadius.pill,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          tier.displayName[0],
          style: KText.label.copyWith(
            fontSize: 10,
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
            color: initial,
          ),
        ),
      ],
    );
  }
}
