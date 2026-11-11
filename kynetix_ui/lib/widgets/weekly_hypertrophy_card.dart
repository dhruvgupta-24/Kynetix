import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/hypertrophy_volume_service.dart';

/// A card on the Train dashboard visualizing weekly direct and compound-assist
/// hypertrophy volume against evidence-based landmarks (10–20 sets/week).
class WeeklyHypertrophyCard extends StatefulWidget {
  final WeeklyHypertrophyReport report;

  const WeeklyHypertrophyCard({
    super.key,
    required this.report,
  });

  @override
  State<WeeklyHypertrophyCard> createState() => _WeeklyHypertrophyCardState();
}

class _WeeklyHypertrophyCardState extends State<WeeklyHypertrophyCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final report = widget.report;
    final isDark = KColor.isDark;

    if (report.isEmpty) {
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
        child: Row(
          children: [
            Icon(Icons.fitness_center_rounded, size: 20, color: KColor.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Log your workouts this week to track direct & compound hypertrophy volume per muscle group.',
                style: KText.caption.copyWith(
                  color: KColor.textSecondary,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final muscles = report.muscles;
    final displayMuscles = _expanded ? muscles : muscles.take(4).toList();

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
          // ── Summary Header Row
          Row(
            children: [
              Icon(
                Icons.analytics_outlined,
                size: 18,
                color: KColor.ink,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${report.totalWorkingSets} working sets this week',
                  style: KText.caption.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: KColor.textPrimary,
                  ),
                ),
              ),
              if (report.musclesInOptimalZone > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: KColor.protein.withValues(alpha: isDark ? 0.16 : 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: KColor.protein.withValues(alpha: isDark ? 0.35 : 0.25),
                      width: 1,
                    ),
                  ),
                  child: Text(
                    '${report.musclesInOptimalZone} in optimal zone',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: KColor.protein,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),

          // ── Muscles Progress List
          for (var i = 0; i < displayMuscles.length; i++) ...[
            _MuscleVolumeRow(item: displayMuscles[i]),
            if (i < displayMuscles.length - 1) const SizedBox(height: 12),
          ],

          // ── Expand / Collapse Button
          if (muscles.length > 4) ...[
            const SizedBox(height: 10),
            Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? 'Show less' : 'Show all ${muscles.length} muscles',
                        style: KText.caption.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: KColor.ink,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: KColor.ink,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MuscleVolumeRow extends StatelessWidget {
  final MuscleVolumeProgress item;

  const _MuscleVolumeRow({required this.item});

  @override
  Widget build(BuildContext context) {
    final isDark = KColor.isDark;

    final (zoneColor, zoneBadge) = switch (item.zone) {
      HypertrophyZone.optimal => (
        KColor.protein,
        'Optimal',
      ),
      HypertrophyZone.underStimulated => (
        KColor.textSecondary,
        item.effectiveSets == 0 ? '0 sets' : '${item.setsDisplay} (low)',
      ),
      HypertrophyZone.highVolume => (
        KColor.fat,
        'High volume',
      ),
    };

    // Calculate proportions for direct vs compound assist bars
    final totalRatio = (item.effectiveSets / item.optimalCeiling).clamp(0.0, 1.0);
    final directRatio = (item.directSets / item.optimalCeiling).clamp(0.0, 1.0);
    final indirectRatio = (totalRatio - directRatio).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Title & Status
        Row(
          children: [
            Expanded(
              child: Text(
                item.muscle,
                style: KText.body.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                  color: KColor.textPrimary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            if (item.indirectSets > 0)
              Text(
                '(${_fmt(item.directSets)} dir + ${_fmt(item.indirectSets)} ast)',
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: KColor.textSecondary,
                ),
              ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: zoneColor.withValues(alpha: isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                zoneBadge,
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: zoneColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),

        // Stacked Progress Bar (Direct solid + Indirect striped/alpha)
        LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final directW = w * directRatio;
            final indirectW = w * indirectRatio;
            final markerPos = w * (item.optimalFloor / item.optimalCeiling); // 50% = 10 sets

            return Stack(
              clipBehavior: Clip.none,
              children: [
                // Background Track
                Container(
                  height: 6,
                  width: w,
                  decoration: BoxDecoration(
                    color: KColor.fg.withValues(alpha: isDark ? 0.08 : 0.05),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),

                // Direct sets bar
                if (directW > 0)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: directW,
                    child: Container(
                      decoration: BoxDecoration(
                        color: zoneColor,
                        borderRadius: BorderRadius.horizontal(
                          left: const Radius.circular(3),
                          right: indirectW > 0 ? Radius.zero : const Radius.circular(3),
                        ),
                      ),
                    ),
                  ),

                // Indirect assist sets bar
                if (indirectW > 0)
                  Positioned(
                    left: directW,
                    top: 0,
                    bottom: 0,
                    width: indirectW,
                    child: Container(
                      decoration: BoxDecoration(
                        color: zoneColor.withValues(alpha: 0.50),
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(3),
                        ),
                      ),
                    ),
                  ),

                // Optimal minimum target vertical tick (10 sets)
                Positioned(
                  left: markerPos - 0.5,
                  top: -2,
                  bottom: -2,
                  child: Container(
                    width: 1.5,
                    decoration: BoxDecoration(
                      color: KColor.fg.withValues(alpha: isDark ? 0.40 : 0.30),
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  String _fmt(double v) {
    if (v == v.roundToDouble()) return v.toInt().toString();
    return v.toStringAsFixed(1);
  }
}
