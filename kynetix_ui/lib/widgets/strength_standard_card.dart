import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_theme.dart';
import '../services/internal/scoped_prefs.dart';
import '../services/strength_standards_service.dart';
import '../services/workout_service.dart';
import '../ui/k_text_morph.dart';

/// A card displaying a lifter's strength tier, bodyweight ratio, and progress
/// towards the next milestone according to aggregate strength standards.
///
/// Palette: the tier you are at wears ember, the one accent; tiers behind
/// you are ink, tiers ahead are an empty track. Tiers are told apart by
/// more than colour too: the name in the badge, a filled or empty step, and
/// the current step drawn taller with a bold initial.
///
/// Moment declaration: new strength tier (a rare moment)
///   trigger: the card shows a tier above the highest one celebrated for this
///            lift (stored per lift, per user). The first time a lift is seen
///            its tier is stored silently, so history is never celebrated.
///   change:  the reached step fills with ember from the start edge and grows
///            to its full height, the steps passed on the way settle to ink,
///            and the badge's name morphs from the old tier to the new one
///            with a small overshoot pop
///   duration role: 600 ms, starting once the sheet has finished rising;
///            overshoot allowed (a celebration)
///   haptic:  KHaptics.milestone, once, when it starts
///   reduced motion: the end state shows at once; the haptic still fires once
///   plays once: the new tier is stored before anything moves
class StrengthStandardCard extends StatefulWidget {
  final StrengthStandardResult result;

  const StrengthStandardCard({
    super.key,
    required this.result,
  });

  /// The celebration's whole run.
  static const Duration celebrateDuration = Duration(milliseconds: 600);

  /// Where the highest celebrated tier is stored (per lift, per user).
  static String seenTierKey(String liftKey, String? userId) =>
      ScopedPrefs.key('strength_tier_seen_v1_$liftKey', userId);

  @override
  State<StrengthStandardCard> createState() => _StrengthStandardCardState();
}

class _StrengthStandardCardState extends State<StrengthStandardCard>
    with SingleTickerProviderStateMixin {
  // Lifts celebrated in this run of the app, so a failed write can't make
  // the same tier play twice.
  static final Map<String, int> _celebratedThisRun = {};

  AnimationController? _celebrate;

  /// The tier the card shows as "before" while a celebration is pending or
  /// running; null when there is nothing to celebrate.
  StrengthTier? _from;

  /// Bumped when a celebration is armed, so the badge's morph starts from a
  /// fresh old name instead of morphing to it.
  int _morphEpoch = 0;

  /// The badge's name: the old tier while armed, the new one once it runs.
  String? _badgeName;

  @override
  void initState() {
    super.initState();
    _checkTier();
  }

  @override
  void didUpdateWidget(covariant StrengthStandardCard old) {
    super.didUpdateWidget(old);
    if (old.result.tier != widget.result.tier ||
        old.result.liftKey != widget.result.liftKey) {
      _checkTier();
    }
  }

  @override
  void dispose() {
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _celebrate?.dispose();
    super.dispose();
  }

  Future<void> _checkTier() async {
    final r = widget.result;
    final lift = r.liftKey;
    final now = r.tier.index;
    final uid = WorkoutService.instance.currentUserId;
    final runKey = '${uid ?? ''}|$lift';
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return; // no store (a test without one): nothing to celebrate
    }
    if (!mounted || widget.result.liftKey != lift || widget.result.tier.index != now) return;
    final key = StrengthStandardCard.seenTierKey(lift, uid);
    // The higher of what is stored and what this run already celebrated.
    int? seen = prefs.getInt(key);
    final run = _celebratedThisRun[runKey];
    if (run != null && (seen == null || run > seen)) seen = run;
    if (seen == null) {
      // First sight of this lift: today's tier is the baseline, silently.
      _celebratedThisRun[runKey] = now;
      try {
        await prefs.setInt(key, now);
      } catch (_) {}
      return;
    }
    if (now <= seen) return; // already celebrated (a lower tier stays quiet)
    // Store it before anything moves: the moment plays once.
    _celebratedThisRun[runKey] = now;
    try {
      await prefs.setInt(key, now);
    } catch (_) {}
    if (!mounted) return;
    _arm(StrengthTier.values[seen.clamp(0, StrengthTier.values.length - 1)]);
  }

  ModalRoute<dynamic>? _route;

  void _arm(StrengthTier from) {
    setState(() {
      _from = from;
      _badgeName = from.displayName;
      _morphEpoch++;
    });
    final ctrl = _celebrate ??= AnimationController(
      vsync: this,
      duration: StrengthStandardCard.celebrateDuration,
    )..addStatusListener(_onCelebrateStatus);
    ctrl.value = 0;
    // Wait for the sheet (or page) to finish rising, so the moment is seen.
    // Either way the old roadmap is drawn for a frame first, so the badge
    // has an old name to morph from.
    final anim = ModalRoute.of(context)?.animation;
    if (anim == null || anim.status == AnimationStatus.completed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start();
      });
    } else {
      _route?.animation?.removeStatusListener(_onRouteStatus);
      _route = ModalRoute.of(context);
      anim.addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus s) {
    if (s != AnimationStatus.completed) return;
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _route = null;
    if (mounted) _start();
  }

  void _start() {
    final ctrl = _celebrate;
    if (ctrl == null || _from == null) return;
    KHaptics.milestone();
    setState(() => _badgeName = widget.result.tier.displayName);
    if (KMotion.reduced(context)) {
      ctrl.value = 1;
      _finish();
      return;
    }
    ctrl.forward(from: 0);
  }

  void _onCelebrateStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed) _finish();
  }

  void _finish() {
    if (!mounted) return;
    setState(() {
      _from = null;
      _badgeName = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    final activeColor = KColor.ember;
    final isDark = KColor.isDark;
    final ctrl = _celebrate;
    final from = _from;
    final Animation<double> t = from != null && ctrl != null ? ctrl : kAlwaysCompleteAnimation;
    // The badge pops with an overshoot over most of the run.
    const pop = Interval(0.15, 1.0, curve: KMotion.overshoot);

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
              AnimatedBuilder(
                animation: t,
                builder: (context, child) => Transform.scale(
                  scale: from == null ? 1.0 : 0.9 + 0.1 * pop.transform(t.value),
                  child: child,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: activeColor.withValues(alpha: isDark ? 0.16 : 0.12),
                    borderRadius: KRadius.pill,
                    border: Border.all(
                      color: activeColor.withValues(alpha: isDark ? 0.35 : 0.25),
                      width: 1,
                    ),
                  ),
                  child: KTextMorph(
                    _badgeName ?? result.tier.displayName,
                    key: ValueKey('tier-badge-$_morphEpoch'),
                    order: StrengthTier.values.indexWhere((x) => x.displayName == (_badgeName ?? result.tier.displayName)),
                    style: KText.label.copyWith(
                      fontWeight: FontWeight.w700,
                      color: activeColor,
                    ),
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
              child: AnimatedBuilder(
                animation: t,
                builder: (context, _) => Row(
                  // Initials share one line; the current step rises above.
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final tier in StrengthTier.values) ...[
                      Expanded(
                        child: _TierStepSegment(
                          tier: tier,
                          isCompleted: tier.index < result.tier.index,
                          isCurrent: tier == result.tier,
                          from: from,
                          t: t.value,
                        ),
                      ),
                      if (tier != StrengthTier.elite) const SizedBox(width: 4),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // ── Progress Bar & Next Tier Milestone
          if (result.nextTier != null) ...[
            KBar(
              progress: result.progressFraction,
              colors: [activeColor],
              height: 5,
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
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ] else ...[
            Row(
              children: [
                ExcludeSemantics(child: Icon(Icons.stars_rounded, size: 16, color: KColor.textSecondary)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Top tier on this standard.',
                    style: KText.caption.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: KColor.textSecondary,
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

  /// The tier that was current before a celebration (null when settled).
  final StrengthTier? from;

  /// Celebration progress, 0 (the old roadmap) to 1 (today's).
  final double t;

  const _TierStepSegment({
    required this.tier,
    required this.isCompleted,
    required this.isCurrent,
    this.from,
    this.t = 1,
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
    final height = isCurrent ? 8.0 : 6.0;
    final old = from;

    if (old == null) {
      return Column(
        children: [
          Container(
            height: height,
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

    // Mid-celebration: each step eases from how it looked at the old tier.
    final wasCurrent = tier == old;
    final wasCompleted = tier.index < old.index;
    final oldFill = wasCurrent
        ? KColor.ember
        : wasCompleted
            ? KColor.textSecondary
            : KColor.track;
    final oldInitial = wasCurrent
        ? KColor.ember
        : wasCompleted
            ? KColor.textSecondary
            : KColor.textMuted;
    final oldHeight = wasCurrent ? 8.0 : 6.0;
    final settle = KMotion.easeOut.transform(t.clamp(0.0, 1.0));
    // The new step fills from its start edge over the first 70%.
    final sweep = isCurrent ? KMotion.easeOut.transform((t / 0.7).clamp(0.0, 1.0)) : 1.0;
    // Its height rises with a celebration overshoot.
    final rise = isCurrent ? KMotion.overshoot.transform(t.clamp(0.0, 1.0)) : settle;

    return Column(
      children: [
        SizedBox(
          height: lerpDouble(oldHeight, height, rise)!.clamp(4.0, 10.0),
          child: isCurrent
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(color: KColor.track, borderRadius: KRadius.pill),
                    ),
                    FractionallySizedBox(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: sweep,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: fill, borderRadius: KRadius.pill),
                      ),
                    ),
                  ],
                )
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color.lerp(oldFill, fill, settle),
                    borderRadius: KRadius.pill,
                  ),
                ),
        ),
        const SizedBox(height: 4),
        Text(
          tier.displayName[0],
          style: KText.label.copyWith(
            fontSize: 10,
            fontWeight: (isCurrent ? t >= 0.5 : wasCurrent && t < 0.5) ? FontWeight.w700 : FontWeight.w500,
            color: Color.lerp(oldInitial, initial, settle),
          ),
        ),
      ],
    );
  }
}
