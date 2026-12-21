import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/hypertrophy_volume_service.dart';

/// A card on the Train dashboard visualizing weekly direct and compound-assist
/// hypertrophy volume against evidence-based landmarks (10 to 20 sets/week).
///
/// Zones are told by the word first: "Optimal" carries a check, "High volume"
/// a rising arrow, a low count reads as "(low)". All of it is ink; colour
/// never carries the zone (the protein colour means protein only).
///
/// Moment declaration: show all / show less
///   trigger: tapping "Show all N muscles" (or the chevron beside it)
///   change:  the list grows or shrinks in place (AnimatedSize), the chevron
///            turns half a turn
///   duration role: standard, KMotion.easeOut
///   haptic:  KHaptics.select, once, on the tap (KTextAction fires it)
///   reduced motion: the list and the chevron jump to their end state
class WeeklyHypertrophyCard extends StatefulWidget {
  final WeeklyHypertrophyReport report;

  const WeeklyHypertrophyCard({
    super.key,
    required this.report,
  });

  /// How many muscles show before "Show all".
  static const int collapsedCount = 4;

  @override
  State<WeeklyHypertrophyCard> createState() => _WeeklyHypertrophyCardState();
}

class _WeeklyHypertrophyCardState extends State<WeeklyHypertrophyCard> {
  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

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
            ExcludeSemantics(
              child: Icon(Icons.fitness_center_rounded, size: 20, color: KColor.textSecondary),
            ),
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
    final canExpand = muscles.length > WeeklyHypertrophyCard.collapsedCount;
    final displayMuscles = _expanded || !canExpand
        ? muscles
        : muscles.take(WeeklyHypertrophyCard.collapsedCount).toList();
    final d = KMotion.of(context, KMotion.standard);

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
          // ── Summary header: wraps the chip under the line at large text.
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: KSpacing.sm,
            runSpacing: 6,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      Icons.analytics_outlined,
                      size: 18,
                      color: KColor.ink,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '${report.totalWorkingSets} working sets this week',
                      style: KText.caption.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: KColor.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              if (report.musclesInOptimalZone > 0)
                _ZoneChip(
                  icon: Icons.check_rounded,
                  label: '${report.musclesInOptimalZone} in optimal zone',
                ),
            ],
          ),
          const SizedBox(height: 14),

          // ── Muscles: grows and shrinks in place instead of snapping.
          AnimatedSize(
            duration: d,
            curve: KMotion.easeOut,
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < displayMuscles.length; i++) ...[
                  _MuscleVolumeRow(
                    key: ValueKey('hv-${displayMuscles[i].muscle}'),
                    item: displayMuscles[i],
                  ),
                  if (i < displayMuscles.length - 1) const SizedBox(height: 12),
                ],
              ],
            ),
          ),

          // ── Show all / show less: a 48dp text action and its chevron.
          if (canExpand) ...[
            const SizedBox(height: 4),
            Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: KTextAction(
                      _expanded ? 'Show less' : 'Show all ${muscles.length} muscles',
                      onTap: _toggle,
                    ),
                  ),
                  // The chevron toggles too; KTextAction already speaks the
                  // action, so it stays out of the semantics tree.
                  ExcludeSemantics(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        KHaptics.select();
                        _toggle();
                      },
                      child: SizedBox(
                        width: 32,
                        height: 48,
                        child: Center(
                          child: AnimatedRotation(
                            turns: _expanded ? 0.5 : 0,
                            duration: d,
                            curve: KMotion.easeOut,
                            child: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 20,
                              color: KColor.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A quiet hairline tag: an ink glyph and the word. No tint.
class _ZoneChip extends StatelessWidget {
  const _ZoneChip({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.16),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: Icon(icon, size: 13, color: KColor.textPrimary)),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              style: KText.label.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: KColor.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MuscleVolumeRow extends StatelessWidget {
  final MuscleVolumeProgress item;

  const _MuscleVolumeRow({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final isDark = KColor.isDark;

    // The word carries the zone; the glyph backs it up. Ink throughout, a
    // low count recedes to secondary.
    final (zoneColor, zoneIcon, zoneBadge) = switch (item.zone) {
      HypertrophyZone.optimal => (
        KColor.ink,
        Icons.check_rounded,
        'Optimal',
      ),
      HypertrophyZone.underStimulated => (
        KColor.textSecondary,
        null,
        item.effectiveSets == 0 ? '0 sets' : '${item.setsDisplay} (low)',
      ),
      HypertrophyZone.highVolume => (
        KColor.ink,
        Icons.trending_up_rounded,
        'High volume',
      ),
    };
    final badgeText = item.zone == HypertrophyZone.underStimulated
        ? KColor.textSecondary
        : KColor.textPrimary;

    // Calculate proportions for direct vs compound assist bars
    final totalRatio = (item.effectiveSets / item.optimalCeiling).clamp(0.0, 1.0);
    final directRatio = (item.directSets / item.optimalCeiling).clamp(0.0, 1.0);
    final indirectRatio = (totalRatio - directRatio).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Name (wraps) with the direct + assist split under it; the zone on
        // the right. Nothing is cut off at large text.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.muscle,
                    style: KText.body.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                      color: KColor.textPrimary,
                      height: 1.3,
                    ),
                  ),
                  if (item.indirectSets > 0)
                    Text(
                      '${_fmt(item.directSets)} dir + ${_fmt(item.indirectSets)} ast',
                      style: KText.caption.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: KColor.textSecondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // The zone word may wrap at large text rather than push the row
            // past the card's edge.
            Flexible(
              flex: 2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: item.zone == HypertrophyZone.underStimulated
                      ? Colors.transparent
                      : KColor.fg.withValues(alpha: isDark ? 0.08 : 0.06),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (zoneIcon != null) ...[
                      ExcludeSemantics(child: Icon(zoneIcon, size: 12, color: badgeText)),
                      const SizedBox(width: 3),
                    ],
                    Flexible(
                      child: Text(
                        zoneBadge,
                        style: KText.label.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: badgeText,
                        ),
                      ),
                    ),
                  ],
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
