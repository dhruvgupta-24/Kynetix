import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../widgets/analytics_charts.dart' show shortDate;
import '../widgets/badge_book.dart';
import '../widgets/k_equal_height_row.dart';
import '../ui/k_rolling.dart';
import '../ui/k_segmented.dart';
import '../ui/k_text_morph.dart';
import '../models/insights_models.dart';
import '../models/day_log.dart';
import '../models/day_status.dart';
import '../services/insights_report_service.dart';
import '../services/insights_engine.dart';
import '../services/nutrition_target_engine.dart';
import '../services/persistence_service.dart';
import '../services/workout_service.dart';
import '../screens/onboarding_screen.dart'; // UserProfile

// ─── Local constants ──────────────────────────────────────────────────────────

const _kMonthsShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _kMonthsLong = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];
const _kTabular = [FontFeature.tabularFigures()];


class InsightsScreen extends StatefulWidget {
  const InsightsScreen({super.key});

  @override
  State<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends State<InsightsScreen>
    with SingleTickerProviderStateMixin {
  int _selectedTab = 0; // 0 = Week, 1 = Month, 2 = Year

  // Selected keys for period navigation
  String? _selectedWeekKey;
  String? _selectedMonthKey;
  String? _selectedYearKey;

  bool _isRecomputing = false;

  // ── UI-only state ──
  /// True while the very first background compute runs with no cache yet —
  /// drives the shaped skeleton instead of an "empty" message.
  bool _initialLoading = false;

  /// A manual refresh failed; the previous report stays on screen.
  bool _refreshFailed = false;

  /// The orchestrated entrance stagger plays once, for the first report shown.
  bool _revealDone = false;

  /// Cached so rebuilds don't re-fire the query (and flicker the alert).
  Future<bool>? _recoveryFuture;

  /// Spins the refresh glyph while a recompute is in flight.
  late final AnimationController _spin;

  /// What the report reads besides the report itself (streaks, a week's
  /// training days and outcomes, records, training trends, badge progress),
  /// computed once per change of the logs, the sessions or the reports. A
  /// tab flip, a chevron tap or the refresh spinner used to walk the whole
  /// history again on every build.
  final InsightsMemo _memo = InsightsMemo();

  /// Bumped when the workout service changes, so the memo never serves old
  /// training numbers. It schedules no rebuild of its own.
  int _workoutEpoch = 0;

  @override
  void initState() {
    super.initState();
    debugPrint('[InsightsScreen] initState called.');
    debugPrint('  - lastComputed: ${InsightsReportService.instance.lastComputed}');
    debugPrint('  - weekly cache keys: ${InsightsReportService.instance.weeklyCache.keys}');

    _spin = AnimationController(vsync: this, duration: KMotion.slow);

    InsightsReportService.instance.addListener(_onInsightsChanged);
    WorkoutService.instance.addListener(_onWorkoutsChanged);
    _initializeSelectedKeys();

    // Trigger recompute if necessary on screen init
    final profile = currentUserProfile;
    if (profile != null) {
      _initialLoading = InsightsReportService.instance.lastComputed == null;
      InsightsReportService.instance.maybeRecompute(profile).whenComplete(() {
        if (mounted && _initialLoading) {
          setState(() => _initialLoading = false);
        }
      }).ignore();
    }
  }

  @override
  void dispose() {
    InsightsReportService.instance.removeListener(_onInsightsChanged);
    WorkoutService.instance.removeListener(_onWorkoutsChanged);
    _spin.dispose();
    super.dispose();
  }

  void _onInsightsChanged() {
    if (mounted) {
      setState(() {
        _memo.clear();
        _initializeSelectedKeys();
        _initialLoading = false;
        _recoveryFuture = null;
      });
    }
  }

  void _onWorkoutsChanged() => _workoutEpoch++;

  /// Everything a memoised value depends on. A different stamp starts the
  /// memo from empty, so a logged meal, a saved session, a recompute, a new
  /// profile or a new day all show on the next build.
  Object _dataStamp() => (
        PersistenceService.dayLogNotifier.value,
        PersistenceService.lastLogsChangedAt,
        _workoutEpoch,
        InsightsReportService.instance.lastComputed,
        identityHashCode(currentUserProfile),
        dateKey(DateTime.now()),
      );

  T _memoised<T extends Object>(String key, T Function() compute) =>
      _memo.read(_dataStamp(), key, compute);

  void _initializeSelectedKeys() {
    final weeklyKeys = InsightsReportService.instance.weeklyCache.keys.toList()..sort();
    final monthlyKeys = InsightsReportService.instance.monthlyCache.keys.toList()..sort();
    final yearlyKeys = InsightsReportService.instance.yearlyCache.keys.toList()..sort();

    final now = DateTime.now();
    if (_selectedWeekKey == null || !weeklyKeys.contains(_selectedWeekKey)) {
      _selectedWeekKey = weeklyKeys.isNotEmpty ? weeklyKeys.last : InsightsEngine.weekKeyOf(now);
    }
    if (_selectedMonthKey == null || !monthlyKeys.contains(_selectedMonthKey)) {
      _selectedMonthKey = monthlyKeys.isNotEmpty ? monthlyKeys.last : InsightsEngine.monthKeyOf(now);
    }
    if (_selectedYearKey == null || !yearlyKeys.contains(_selectedYearKey)) {
      _selectedYearKey = yearlyKeys.isNotEmpty ? yearlyKeys.last : now.year.toString();
    }
  }

  Future<void> _handleRefresh() async {
    if (_isRecomputing) return;
    setState(() {
      _isRecomputing = true;
      _refreshFailed = false;
    });
    kHapticMedium();
    if (KMotion.ambientAllowed(context)) _spin.repeat();
    try {
      final profile = currentUserProfile;
      if (profile != null) {
        await InsightsReportService.instance.forceRecompute(profile);
        if (mounted) {
          setState(() {
            _memo.clear();
            _initializeSelectedKeys();
            _recoveryFuture = null;
          });
        }
      }
    } catch (e) {
      debugPrint('[InsightsScreen] Refresh error: $e');
      if (mounted) setState(() => _refreshFailed = true);
    } finally {
      if (mounted) {
        setState(() => _isRecomputing = false);
        if (_spin.isAnimating) {
          // Finish the current turn instead of snapping back.
          _spin.stop();
          _spin
              .animateTo(1.0, duration: KMotion.of(context, KMotion.standard))
              .whenComplete(() {
            if (mounted) _spin.value = 0;
          });
        }
      }
    }
  }

  // ─── Formatting helpers ─────────────────────────────────────────────────────

  String _formatWeekKey(String weekKey, WeeklyReport? report) {
    if (report == null) return weekKey;
    final start = report.weekStart;
    final end = start.add(const Duration(days: 6));
    const months = _kMonthsShort;
    return '${months[start.month - 1]} ${start.day} to ${months[end.month - 1]} ${end.day}, ${start.year}';
  }

  String _formatMonthKey(String monthKey) {
    final parts = monthKey.split('-');
    if (parts.length < 2) return monthKey;
    final year = parts[0];
    final monthInt = int.tryParse(parts[1]) ?? 1;
    return '${_kMonthsLong[monthInt - 1]} $year';
  }

  String _verdict(int score) {
    if (score >= 85) return 'Locked in';
    if (score >= 70) return 'Strong rhythm';
    if (score >= 50) return 'Building momentum';
    if (score >= 30) return 'Finding your feet';
    return 'Fresh start';
  }

  // ─── Period navigation ──────────────────────────────────────────────────────
  //
  // Moment declaration: period step
  //   trigger: a chevron tap that lands on another week, month or year
  //   change:  the report updates in place: the label morphs letter by
  //            letter, the score rolls, rings and bars glide from the old
  //            values
  //   duration role: KTextMorph's letter roll, KRollingNumber's roll, the
  //            ring and bar sweep (KMotion.slow, not waited on)
  //   haptic:  KHaptics.select(), once, only when the period changed. At
  //            either end the chevron is disabled and a tap does nothing.
  //   reduced motion: the new values appear at once

  void _navigateWeek(bool next) => _stepPeriod(
        InsightsReportService.instance.weeklyCache.keys, _selectedWeekKey, next,
        (key) => _selectedWeekKey = key,
      );

  void _navigateMonth(bool next) => _stepPeriod(
        InsightsReportService.instance.monthlyCache.keys, _selectedMonthKey, next,
        (key) => _selectedMonthKey = key,
      );

  void _navigateYear(bool next) => _stepPeriod(
        InsightsReportService.instance.yearlyCache.keys, _selectedYearKey, next,
        (key) => _selectedYearKey = key,
      );

  void _stepPeriod(Iterable<String> keys, String? selected, bool next, void Function(String key) select) {
    final target = insightsPeriodStep(keys, selected, next: next);
    if (target == null) return;
    KHaptics.select();
    setState(() => select(target));
  }

  /// The chevrons and label for the period [selected] among [keys]: which
  /// way each chevron can still move, and the label's place in the sequence
  /// (so the morph rolls up for a later period and down for an earlier one).
  Widget _periodNav({
    required Iterable<String> keys,
    required String? selected,
    required String label,
    required String caption,
    required void Function(bool next) onStep,
  }) {
    final sorted = keys.toList()..sort();
    return _buildPeriodNavRow(
      label: label,
      caption: caption,
      order: sorted.indexOf(selected ?? ''),
      onPrev: insightsPeriodStep(sorted, selected, next: false) == null ? null : () => onStep(false),
      onNext: insightsPeriodStep(sorted, selected, next: true) == null ? null : () => onStep(true),
    );
  }

  // ─── Motion helper ──────────────────────────────────────────────────────────

  /// One orchestrated entrance for the first report: each section fades in
  /// and rises 12 px, 55 ms after the one before, capped at the sixth, so
  /// the cascade has started everywhere within 275 ms. Afterwards every
  /// section mounts already at rest (zero duration); the tree shape never
  /// changes, so nothing remounts when the flag flips. A [key] keeps a
  /// section (and the ring, bars and numbers inside it) when the sections
  /// around it differ between two periods, so its values glide instead of
  /// starting over.
  Widget _reveal(int index, Widget child, {Key? key}) {
    final play = !_revealDone;
    return KReveal(
      key: key,
      index: index,
      maxIndex: 5,
      rise: 12,
      curve: KMotion.easeOut,
      duration: play ? KMotion.standard : Duration.zero,
      stagger: play ? KMotion.stagger : Duration.zero,
      child: child,
    );
  }

  // ─── Tabs UI ────────────────────────────────────────────────────────────────

  Widget _buildTabs() {
    return KSegmented<int>(
      segments: const [
        KSegment(0, 'Week'),
        KSegment(1, 'Month'),
        KSegment(2, 'Year'),
      ],
      value: _selectedTab,
      onChanged: (index) {
        setState(() {
          _selectedTab = index;
        });
      },
    );
  }

  // ─── Shared UI blocks ────────────────────────────────────────────────────────

  /// One period's report as whole days, which is how anyone thinks of a week.
  InsightsTally _weekTally(WeeklyReport r) =>
      InsightsTally.of(r.consistencyScore, logged: r.loggedDaysCount, trained: r.gymDaysCount);

  InsightsTally _monthTally(MonthlyReport r) =>
      InsightsTally.of(r.consistencyScore, logged: r.totalLoggedDays, trained: r.totalGymDays);

  /// The training the profile asks for in [days] days: "4 to 5" for a week,
  /// about so many for longer.
  String? _planFor(int days) {
    final p = currentUserProfile;
    if (p == null || p.workoutDaysMax <= 0) return null;
    if (days == 7) {
      return p.workoutDaysMin == p.workoutDaysMax ? '${p.workoutDaysMax}' : '${p.workoutDaysMin} to ${p.workoutDaysMax}';
    }
    return 'about ${((p.workoutDaysMin + p.workoutDaysMax) / 2 * days / 7).round()}';
  }

  /// The score, what it is made of, and the runs going right now.
  ///
  /// [before] is the report this one is measured against and [beforeName]
  /// what to call it ("the week before"); without one nothing is compared.
  /// [last] is the period's final day: while it is still ahead, days are not
  /// compared, since three days against seven would only read as a slump.
  Widget _buildHeroCard({
    required InsightsTally tally,
    required int planDays,
    required DateTime last,
    InsightsTally? before,
    String beforeName = '',
  }) {
    // Each streak walks back day by day through the targets: once per data
    // change, not once per build.
    final streaks = _memoised('streaks', () {
      final svc = InsightsReportService.instance;
      final profile = currentUserProfile;
      return (
        logging: svc.getLoggingStreak(),
        protein: profile != null ? svc.getProteinStreak(profile) : 0,
        calorie: profile != null ? svc.getCalorieStreak(profile) : 0,
      );
    });
    final score = tally.score;
    final plan = _planFor(planDays);
    final now = DateTime.now();
    final left = DateTime.utc(last.year, last.month, last.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    final running = left > 0;

    return KCard(
      padding: const EdgeInsets.all(KSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              RepaintBoundary(
                child: KRing(
                  progress: score.score / 100.0,
                  colors: KGradient.primary,
                  size: 112,
                  stroke: 10,
                  semanticsLabel: 'Consistency score',
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Rolls from the last period's score to this one's.
                      KRollingNumber.int(
                        score.score,
                        style: KText.numDisplay.copyWith(fontSize: 34),
                        alignment: Alignment.center,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '/100',
                        style: KText.caption.copyWith(color: KColor.textMuted, fontFeatures: _kTabular),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: KSpacing.xl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_verdict(score.score), style: KText.h2),
                    const SizedBox(height: 4),
                    Text(
                      running
                          ? 'So far, with ${plural(left, 'day')} still to go.'
                          : before == null
                              ? 'Your consistency score, out of 100.'
                              : insightsScoreLine(score.score - before.score.score, than: beforeName),
                      style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: KSpacing.xl),
          const KHairline(),
          const SizedBox(height: KSpacing.lg),
          // Calories wear the accent and protein its own colour; the rest are
          // ink tints, so each hue keeps one meaning. Every bar has its words.
          _buildMetricRow('Logged meals', score.loggingConsistency, tally.logged, ' of ${plural(tally.days, 'day')}',
              KColor.textPrimary, [KColor.fiber, KColor.fiber]),
          _buildMetricRow('Hit protein', score.proteinAdherence, tally.protein, tally.ofLogged, KColor.protein, KGradient.protein),
          _buildMetricRow('Hit calories', score.calorieAdherence, tally.calories, tally.ofLogged, KColor.calorie, KGradient.fuel),
          _buildMetricRow('Trained', score.gymAttendance, tally.trained,
              '${tally.trained == 1 ? ' day' : ' days'}${plan == null ? '' : ', plan is $plan'}', KColor.textPrimary, [KColor.fat, KColor.fat]),
          _ease(
            score.mealQuality > 0
                ? _buildMetricRow('Meal quality', score.mealQuality, tally.quality, ' out of 100', KColor.textPrimary,
                    [KColor.carbs, KColor.carbs])
                : const SizedBox(width: double.infinity),
          ),
          _ease(
            before == null || running
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: KSpacing.xs, bottom: KSpacing.lg),
                    child: Text(
                      insightsChangeLine(tally, before, than: beforeName),
                      style: KText.body.copyWith(fontSize: 13.5, height: 1.5, color: KColor.textSecondary),
                    ),
                  ),
          ),
          const KHairline(),
          const SizedBox(height: KSpacing.lg),
          Text('Days in a row, right now', style: KText.caption.copyWith(color: KColor.textMuted)),
          const SizedBox(height: KSpacing.md),
          _Trio([
            _TrioItem('${streaks.logging}', 'Logging', KColor.textPrimary),
            _TrioItem('${streaks.protein}', 'Protein', KColor.protein),
            _TrioItem('${streaks.calorie}', 'Calories', KColor.calorie),
          ]),
        ],
      ),
    );
  }

  /// "Hit protein" on the left, "4 of 6 logged days" on the right, a bar
  /// under both. The count rolls when the period changes.
  Widget _buildMetricRow(String label, double value, int count, String rest, Color accent, List<Color> gradient) {
    // Keyed by its label, so a row that only some periods have (meal
    // quality) never makes the others start over.
    return Padding(
      key: ValueKey('metric|$label'),
      padding: const EdgeInsets.only(bottom: KSpacing.lg),
      child: Semantics(
        label: '$label: $count$rest',
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Ends(
              Text(label, style: KText.bodyMedium),
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  KRollingNumber.int(count, style: KText.numSmall.copyWith(fontSize: 14.5, height: 1.4, color: accent)),
                  Flexible(
                    child: Text(
                      rest,
                      style: KText.caption.copyWith(fontSize: 13, height: 1.5, color: KColor.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 7),
            KBar(progress: value, colors: gradient, height: 6),
          ],
        ),
      ),
    );
  }

  // ─── Section scaffolding ────────────────────────────────────────────────────

  static const double _sectionGap = KSpacing.xxxl + KSpacing.xs;

  /// Eases a part whose height differs between two periods, so tapping
  /// through weeks slides what is below it instead of making it jump.
  Widget _ease(Widget child) => KEaseSize(alignment: Alignment.topCenter, child: child);

  /// Words that belong to one period: they crossfade when it changes, while
  /// the numbers around them roll.
  Widget _swap(String period, Widget child) => _ease(
        AnimatedSwitcher(
          duration: KMotion.of(context, KMotion.quick),
          switchInCurve: KMotion.easeOut,
          switchOutCurve: KMotion.easeOut,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [
              // Leaving words never hold the space open.
              for (final p in previous) Positioned(top: 0, left: 0, right: 0, child: p),
              ?current,
            ],
          ),
          child: KeyedSubtree(key: ValueKey(period), child: child),
        ),
      );

  // ─── Week View ──────────────────────────────────────────────────────────────

  Widget _buildWeekView(WeeklyReport? report) {
    if (report == null) {
      return _buildEmptyState('Log meals on 3 or more days this week and your report shows up here.');
    }

    final service = InsightsReportService.instance;
    final aiSummary = service.aiSummaryFor(report.weekKey);
    final narrative = aiSummary != null && !aiSummary.isStale ? aiSummary.narrative : '';
    final keys = service.weeklyCache.keys;
    final before = report.deltaVsPrior == null ? null : service.weeklyCache[insightsPeriodStep(keys, report.weekKey, next: false)];
    final next = report.weekStart.add(const Duration(days: 7));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reveal(2, key: const ValueKey('nav'), _periodNav(
          keys: keys,
          selected: _selectedWeekKey,
          label: _formatWeekKey(report.weekKey, report),
          caption: 'Weekly report',
          onStep: _navigateWeek,
        )),
        const SizedBox(height: KSpacing.sm),

        _reveal(3, key: const ValueKey('hero'), _buildHeroCard(
          tally: _weekTally(report),
          planDays: 7,
          last: report.weekStart.add(const Duration(days: 6)),
          before: before == null ? null : _weekTally(before),
          beforeName: before != null && report.weekStart.difference(before.weekStart).inHours <= 7 * 24 + 2
              ? 'the week before'
              : 'the report before',
        )),

        // ── Kyno's interpretation, clearly marked as such
        _reveal(4, key: const ValueKey('read'), _swap(report.weekKey, _buildRead(
          narrative: narrative,
          gain: report.topImprovement,
          alerts: report.regressions,
          well: report.coachingWhatWentWell,
          work: report.coachingNeedsImprovement,
          tryNext: report.coachingRecommendations,
        ))),

        // ── Measured numbers
        const SizedBox(height: _sectionGap),
        _reveal(5, key: const ValueKey('numbers'), const _SectionHeading('The numbers', caption: 'Straight from your logs and sessions.')),
        const SizedBox(height: KSpacing.md),
        _reveal(6, key: const ValueKey('macros'), _buildAveragesCard(report.avgCalories, report.avgProtein, report.avgFiber)),
        const SizedBox(height: KSpacing.md),
        _reveal(7, key: const ValueKey('gym'), _buildTrainedDaysCard(report)),
        _reveal(8, key: const ValueKey('outcomes'), _ease(_buildOutcomesCard(report))),
        const SizedBox(height: KSpacing.md),
        _reveal(9, key: const ValueKey('training'), _ease(_buildTrainingCard(report))),

        const SizedBox(height: _sectionGap),
        _reveal(10, key: const ValueKey('badges'), _buildPeriodBadges(report.weekStart, next, 'this week')),
      ],
    );
  }

  /// Kyno's side of the report in one card: the written summary, what moved
  /// most, what slipped, then what went well and what to try. Groups are
  /// divided by hairlines; ember marks only what needs attention.
  Widget _buildRead({
    String narrative = '',
    TopImprovement? gain,
    List<RegressionAlert> alerts = const [],
    List<String> well = const [],
    List<String> work = const [],
    List<String> tryNext = const [],
  }) {
    final groups = <Widget>[
      if (narrative.isNotEmpty) Text(narrative, style: KText.body.copyWith(fontSize: 16, height: 1.55, fontWeight: FontWeight.w500)),
      if (gain != null || alerts.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (gain != null) _ReadLine(icon: Icons.north_east_rounded, text: insightsGainLine(gain)),
            for (final a in alerts) _ReadLine(icon: Icons.south_east_rounded, text: a.message, attention: true),
          ],
        ),
      if (well.isNotEmpty) _ReadGroup('What went well', well),
      if (work.isNotEmpty) _ReadGroup('What needs work', work, attention: true),
      if (tryNext.isNotEmpty) _ReadGroup('Try next week', tryNext),
    ];
    if (groups.isEmpty) return const SizedBox(width: double.infinity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: _sectionGap),
        const _SectionHeading("Kyno's read", caption: 'What your numbers hint at. Coaching, not measurements.'),
        const SizedBox(height: KSpacing.md),
        KCard(
          padding: const EdgeInsets.all(KSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < groups.length; i++) ...[
                if (i > 0) const Padding(padding: EdgeInsets.symmetric(vertical: KSpacing.lg), child: KHairline()),
                groups[i],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTrainingCard(WeeklyReport report) {
    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Your training week', style: KText.h3),
          const SizedBox(height: KSpacing.lg),

          _buildScoreItem('Session quality', report.trainingQualityScore, report.trainingQualityExplanation),
          _buildScoreItem('Rest between sessions', report.trainingRecoveryScore, report.trainingRecoveryExplanation),
          _buildScoreItem('Enough sets', report.trainingVolumeScore, report.trainingVolumeExplanation),
          _buildScoreItem('Balance between muscles', report.trainingBalanceScore, report.trainingBalanceExplanation),
          _buildScoreItem('Days trained', report.trainingConsistencyScore, report.trainingConsistencyExplanation),

          if (report.muscleAnalyses.isNotEmpty) ...[
            const KHairline(),
            const SizedBox(height: KSpacing.lg),
            _buildMuscles(report.muscleAnalyses),
          ],
        ],
      ),
    );
  }

  Widget _buildScoreItem(String label, int score, String explanation) {
    // Strong in ink, fair set back, low in the accent. The grade word says it
    // too, so colour is never the only signal.
    final Color color = score >= 85
        ? KColor.ink
        : (score >= 65 ? KColor.fat : KColor.ember);
    final Color gradeColor = score >= 65 && score < 85 ? KColor.textSecondary : color;
    final String grade = score >= 85 ? 'Strong' : (score >= 65 ? 'Fair' : 'Low');
    return Padding(
      key: ValueKey('training|$label'),
      padding: const EdgeInsets.only(bottom: KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Ends(
            Text(label, style: KText.bodyMedium),
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Flexible(child: Text(grade, style: KText.caption.copyWith(height: 1.6, color: gradeColor, fontWeight: FontWeight.w600))),
                const SizedBox(width: 8),
                KRollingNumber.int(score, style: KText.numMedium.copyWith(fontSize: 18)),
              ],
            ),
          ),
          const SizedBox(height: 6),
          KBar(progress: score / 100.0, colors: [color, color], height: 5),
          const SizedBox(height: 6),
          Text(explanation.trim(), style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted, height: 1.4)),
        ],
      ),
    );
  }

  /// Sets and days for each muscle trained, then one line naming the rest:
  /// a column of zeros says nothing a sentence can't.
  Widget _buildMuscles(List<MuscleGroupAnalysis> analyses) {
    final head = KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted);
    final cell = KText.caption.copyWith(fontSize: 13, color: KColor.textPrimary, fontFeatures: _kTabular);
    final done = analyses.where((a) => a.hardSets > 0).toList();
    final rest = [for (final a in analyses) if (a.hardSets == 0) a.muscleGroup.toLowerCase()];

    TableRow row(List<Widget> cells, {double pad = 6}) => TableRow(
          children: [for (final c in cells) Padding(padding: EdgeInsets.symmetric(vertical: pad), child: c)],
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (done.isNotEmpty)
          Table(
            columnWidths: const {
              0: FlexColumnWidth(3.4),
              1: FlexColumnWidth(1.2),
              2: FlexColumnWidth(1.2),
              3: FlexColumnWidth(2.6),
            },
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              row(pad: 4, [
                Text('Muscle', style: head),
                Text('Sets', textAlign: TextAlign.right, style: head),
                Text('Days', textAlign: TextAlign.right, style: head),
                Text('Rest', textAlign: TextAlign.right, style: head),
              ]),
              for (final a in done)
                row([
                  Text(a.muscleGroup, style: cell.copyWith(fontWeight: FontWeight.w600)),
                  Text('${a.hardSets}', style: cell, textAlign: TextAlign.right),
                  Text('${a.sessionsTrained}', style: cell, textAlign: TextAlign.right),
                  Text(
                    switch (a.daysBetweenExposures) {
                      null => 'Once',
                      final gap when gap < 2.0 => '${amount(gap)} days, tight',
                      final gap => '${amount(gap)} days',
                    },
                    textAlign: TextAlign.right,
                    style: cell.copyWith(
                      color: switch (a.daysBetweenExposures) {
                        null => KColor.textMuted,
                        final gap when gap < 2.0 => KColor.ember,
                        _ => KColor.textPrimary,
                      },
                    ),
                  ),
                ]),
            ],
          ),
        if (rest.isNotEmpty) ...[
          if (done.isNotEmpty) const SizedBox(height: KSpacing.sm),
          Text(
            done.isEmpty ? 'No sets logged this week.' : 'Not trained: ${rest.join(', ')}.',
            style: KText.caption.copyWith(color: KColor.textMuted),
          ),
        ],
      ],
    );
  }

  /// A null [onPrev] or [onNext] disables that chevron: the first or last
  /// period with a report, where a tap would change nothing.
  Widget _buildPeriodNavRow({
    required String label,
    required String caption,
    required int order,
    required VoidCallback? onPrev,
    required VoidCallback? onNext,
  }) {
    return Row(
      children: [
        IconButton(
          tooltip: 'Previous period',
          icon: const Icon(Icons.chevron_left_rounded, size: 28),
          color: KColor.textPrimary,
          disabledColor: KColor.textDisabled,
          onPressed: onPrev,
        ),
        Expanded(
          child: Column(
            children: [
              Text(caption, style: KText.caption.copyWith(color: KColor.textMuted), textAlign: TextAlign.center),
              const SizedBox(height: 2),
              _PeriodLabel(
                label: label,
                order: order,
                style: KText.h3.copyWith(fontSize: 16, fontFeatures: _kTabular),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Next period',
          icon: const Icon(Icons.chevron_right_rounded, size: 28),
          color: KColor.textPrimary,
          disabledColor: KColor.textDisabled,
          onPressed: onNext,
        ),
      ],
    );
  }

  Widget _buildTrainedDaysCard(WeeklyReport report) {
    const weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    const weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final trained = _memoised('gym|${report.weekKey}', () => List<bool>.generate(7, (i) {
          final date = report.weekStart.add(Duration(days: i));
          return InsightsEngine.isGymDay(
            date: date,
            log: dayLogStore[InsightsEngine.dateKeyOf(date)],
            session: WorkoutService.instance.sessionFor(date),
          );
        }, growable: false));
    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Days you trained', style: KText.h3),
          const SizedBox(height: KSpacing.md),
          Row(
            children: List.generate(7, (i) {
              final didGym = trained[i];

              return Expanded(
                child: Semantics(
                  label: '${weekdayNames[i]}: ${didGym ? 'trained' : 'rest'}',
                  excludeSemantics: true,
                  child: Column(
                    children: [
                      Text(weekdays[i], style: KText.caption.copyWith(color: KColor.textMuted)),
                      const SizedBox(height: KSpacing.sm),
                      // Trained = solid ink and a check; rest = an empty slot.
                      // Shape and icon carry it, not colour.
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          gradient: didGym ? KShade.convex(KColor.ink) : KShade.sunken(KColor.card),
                          boxShadow: didGym ? KShadow.lifted : null,
                          shape: BoxShape.circle,
                          border: didGym ? null : Border.all(color: KColor.hairline),
                        ),
                        child: didGym ? Icon(Icons.check_rounded, size: 17, color: KColor.onInk) : null,
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  /// The average day. Numbers roll when the period changes.
  Widget _buildAveragesCard(double calories, double protein, [double? fiber]) => KCard(
        padding: const EdgeInsets.all(KSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Your average day', style: KText.h3),
            const SizedBox(height: KSpacing.lg),
            _Trio([
              _TrioItem(thousands(calories), 'kcal', KColor.calorie),
              _TrioItem('${protein.round()}', 'g protein', KColor.protein),
              if (fiber != null) _TrioItem('${fiber.round()}', 'g fiber', KColor.fiber),
            ]),
          ],
        ),
      );

  Widget _buildOutcomesCard(WeeklyReport report) {
    // Each logged day classified against its own target, counted by outcome.
    // Once per week and data change, not once per build.
    final entries = _memoised('outcomes|${report.weekKey}', () {
      final counts = <DayOutcome, int>{};
      for (int i = 0; i < 7; i++) {
        final date = report.weekStart.add(Duration(days: i));
        final log = dayLogStore[InsightsEngine.dateKeyOf(date)];
        if (log == null || log.isEmpty) continue;
        final target = NutritionTargetEngine.instance.effectiveTargetForDate(
          date,
          profile: currentUserProfile,
        );
        final outcome = DayStatusEngine.classify(log, target, now: date).outcome;
        counts[outcome] = (counts[outcome] ?? 0) + 1;
      }
      return counts.entries.toList(growable: false)..sort((a, b) => b.value.compareTo(a.value));
    });

    if (entries.isEmpty) return const SizedBox(width: double.infinity);

    return Padding(
      padding: const EdgeInsets.only(top: KSpacing.md),
      child: KCard(
        padding: const EdgeInsets.all(KSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('How the days went', style: KText.h3),
            const SizedBox(height: KSpacing.md),
            // One stacked bar of the week's days, 2 px of surface between.
            ExcludeSemantics(
              child: SizedBox(
                height: 12,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < entries.length; i++)
                      Expanded(
                        flex: entries[i].value,
                        child: Padding(
                          padding: EdgeInsetsDirectional.only(end: i == entries.length - 1 ? 0 : 2),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: _outcome(entries[i].key).color,
                              borderRadius: const BorderRadius.all(Radius.circular(4)),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: KSpacing.md),
            for (final entry in entries)
              Semantics(
                label: '${_outcome(entry.key).label}: ${plural(entry.value, 'day')}',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      KDot(color: _outcome(entry.key).color, size: 8),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _outcome(entry.key).label,
                          style: KText.caption.copyWith(fontSize: 13, color: KColor.textPrimary),
                        ),
                      ),
                      const SizedBox(width: KSpacing.sm),
                      Text(plural(entry.value, 'day'), style: KText.caption.copyWith(fontSize: 13, fontFeatures: _kTabular)),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  ({String label, Color color}) _outcome(DayOutcome outcome) {
    return switch (outcome) {
      // Met days in brass, the surplus in the accent, the in-between days in
      // tints. The legend names every swatch.
      DayOutcome.hitCaloriesAndProtein => (label: 'Calories and protein met', color: KColor.goal),
      DayOutcome.hitCaloriesMissedProtein => (label: 'Calories hit, protein low', color: KColor.fat),
      DayOutcome.hitProteinOverCalories => (label: 'Protein met, calories high', color: KColor.carbs),
      DayOutcome.underCaloriesUnderProtein => (label: 'Under calories and protein', color: KColor.fiber),
      DayOutcome.overCaloriesSignificantly => (label: 'Well over on calories', color: KColor.ember),
      DayOutcome.veryGoodFatLoss => (label: 'Fat loss on track', color: KColor.ink),
      DayOutcome.maintenanceLike => (label: 'Maintenance day', color: KColor.textSecondary),
      DayOutcome.incomplete => (label: 'Incomplete log', color: KColor.textMuted),
      DayOutcome.unlogged => (label: 'Not logged', color: KColor.textDisabled),
    };
  }

  // ─── Badges earned in the period ────────────────────────────────────────────

  /// Only what was won between [from] and [to]; every badge lives on Profile
  /// and behind "All badges". With none, it says what is closest instead.
  Widget _buildPeriodBadges(DateTime from, DateTime to, String when) {
    final book = BadgeBook.current();
    final won = [
      for (final e in book.earned)
        if (!e.badge.earnedAt.isBefore(from) && e.badge.earnedAt.isBefore(to)) e,
    ];
    final next = book.next;
    final nothing = next == null
        ? 'None $when.'
        : 'None $when. Next up is ${next.badge.title}${next.count == null ? '' : ', ${next.count}'}.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeading(
          'Badges $when',
          trailing: KTextAction('All badges', haptic: false, onTap: () => openAllBadges(context)),
        ),
        _swap(
          '$from',
          won.isEmpty
              ? SizedBox(width: double.infinity, child: Text(nothing, style: KText.caption.copyWith(fontSize: 13)))
              : Padding(
                  padding: const EdgeInsets.only(top: KSpacing.sm),
                  child: Column(
                    children: [
                      for (var i = 0; i < won.length; i++) ...[
                        if (i > 0) const KHairline(indent: 72),
                        _WonBadge(entry: won[i]),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  // ─── Month View ─────────────────────────────────────────────────────────────

  Widget _buildMonthView(MonthlyReport? report) {
    if (report == null) {
      return _buildEmptyState('Log meals on 10 or more days this month and your report shows up here.');
    }

    // The weeks that start in this month, for the score columns.
    final parts = report.monthKey.split('-');
    final year = int.tryParse(parts[0]) ?? 2026;
    final month = int.tryParse(parts[1]) ?? 6;

    final service = InsightsReportService.instance;
    final monthWeeks = _memoised('weeks|${report.monthKey}', () => service.weeklyCache.values
        .where((w) => w.weekStart.year == year && w.weekStart.month == month)
        .toList()
      ..sort((a, b) => a.weekKey.compareTo(b.weekKey)));

    final keys = service.monthlyCache.keys;
    final beforeKey = insightsPeriodStep(keys, report.monthKey, next: false);
    final before = report.deltaVsPrior == null ? null : service.monthlyCache[beforeKey];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reveal(2, key: const ValueKey('nav'), _periodNav(
          keys: keys,
          selected: _selectedMonthKey,
          label: _formatMonthKey(report.monthKey),
          caption: 'Monthly report',
          onStep: _navigateMonth,
        )),
        const SizedBox(height: KSpacing.sm),

        _reveal(3, key: const ValueKey('hero'), _buildHeroCard(
          tally: _monthTally(report),
          planDays: DateTime(year, month + 1, 0).day,
          last: DateTime(year, month + 1, 0),
          before: before == null ? null : _monthTally(before),
          beforeName: before != null && before.monthKey == InsightsEngine.monthKeyOf(DateTime(year, month - 1))
              ? _kMonthsLong[(month + 10) % 12]
              : 'the report before',
        )),

        _reveal(4, key: const ValueKey('read'), _swap(
          report.monthKey,
          _buildRead(gain: report.topImprovement, alerts: report.regressions),
        )),

        const SizedBox(height: _sectionGap),
        _reveal(5, key: const ValueKey('numbers'), const _SectionHeading('The numbers', caption: 'Straight from your logs and sessions.')),
        const SizedBox(height: KSpacing.md),
        _reveal(6, key: const ValueKey('macros'), _buildAveragesCard(report.avgCalories, report.avgProtein)),

        if (monthWeeks.isNotEmpty) ...[
          const SizedBox(height: KSpacing.md),
          _reveal(7, key: const ValueKey('weeks'), _buildWeeklyScores(monthWeeks)),
        ],

        const SizedBox(height: KSpacing.md),
        _reveal(8, key: const ValueKey('bestWorst'), _buildBestWorstWeeks(report)),

        const SizedBox(height: _sectionGap),
        _reveal(9, key: const ValueKey('badges'), _buildPeriodBadges(DateTime(year, month), DateTime(year, month + 1), 'this month')),
      ],
    );
  }

  /// "16 to 22 Nov", or "30 Nov to 6 Dec" across two months.
  static String _weekText(DateTime monday) {
    final sunday = monday.add(const Duration(days: 6));
    return monday.month == sunday.month
        ? '${monday.day} to ${shortDate(sunday)}'
        : '${shortDate(monday)} to ${shortDate(sunday)}';
  }

  Widget _buildWeeklyScores(List<WeeklyReport> reports) {
    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Score by week', style: KText.h3),
          const SizedBox(height: KSpacing.lg),
          RepaintBoundary(
            // Every slot is as tall as the next, so tops line up and a label
            // may take a second line at large text.
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final r in reports)
                  Expanded(
                    child: _ScoreColumn(
                      score: r.consistencyScore.score,
                      label: shortDate(r.weekStart),
                      spoken: 'Week of ${shortDate(r.weekStart)}',
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBestWorst({required String name, required (String, int)? best, required (String, int)? worst}) {
    if (best == null && worst == null) return const SizedBox.shrink();
    Widget side(String label, (String, int) at) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: KText.caption.copyWith(color: KColor.textMuted)),
            const SizedBox(height: 4),
            Text(at.$1, style: KText.h2.copyWith(fontSize: 17)),
            const SizedBox(height: 2),
            Text('Score ${at.$2}', style: KText.caption.copyWith(fontFeatures: _kTabular)),
          ],
        );
    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (best != null) Expanded(child: side('Best $name', best)),
          if (best != null && worst != null) const SizedBox(width: KSpacing.lg),
          if (worst != null) Expanded(child: side('Hardest $name', worst)),
        ],
      ),
    );
  }

  Widget _buildBestWorstWeeks(MonthlyReport report) {
    (String, int)? at(String? key) {
      final w = key == null ? null : InsightsReportService.instance.weeklyFor(key);
      return w == null ? null : (_weekText(w.weekStart), w.consistencyScore.score);
    }

    // One good week is not both the best and the hardest.
    return _buildBestWorst(
      name: 'week',
      best: at(report.bestWeekKey),
      worst: report.worstWeekKey == report.bestWeekKey ? null : at(report.worstWeekKey),
    );
  }

  // ─── Year View ──────────────────────────────────────────────────────────────

  Widget _buildYearView(YearlyReport? report) {
    if (report == null) {
      return _buildEmptyState('Log meals on 60 or more days this year and your report shows up here.');
    }
    final year = int.tryParse(report.yearKey) ?? DateTime.now().year;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reveal(2, key: const ValueKey('nav'), _periodNav(
          keys: InsightsReportService.instance.yearlyCache.keys,
          selected: _selectedYearKey,
          label: 'Year ${report.yearKey}',
          caption: 'Yearly report',
          onStep: _navigateYear,
        )),
        const SizedBox(height: KSpacing.sm),

        _reveal(3, key: const ValueKey('hero'), _buildHeroCard(
          tally: InsightsTally.of(report.consistencyScore, logged: report.totalLoggedDays, trained: report.totalGymDays),
          planDays: 365,
          last: DateTime(year, 12, 31),
        )),

        const SizedBox(height: _sectionGap),
        _reveal(4, key: const ValueKey('numbers'), const _SectionHeading('The numbers', caption: 'Straight from your logs and sessions.')),
        const SizedBox(height: KSpacing.md),
        _reveal(5, key: const ValueKey('macros'), _buildAveragesCard(report.avgCalories, report.avgProtein)),
        const SizedBox(height: KSpacing.md),
        _reveal(6, key: const ValueKey('months'), _buildMonthlyScores(report.monthlyScores)),
        if (report.monthlyScores.isNotEmpty) const SizedBox(height: KSpacing.md),
        _reveal(7, key: const ValueKey('bestWorst'), _buildBestWorstMonths(report)),

        const SizedBox(height: _sectionGap),
        _reveal(8, key: const ValueKey('badges'), _buildPeriodBadges(DateTime(year), DateTime(year + 1), 'this year')),
      ],
    );
  }

  Widget _buildMonthlyScores(Map<String, int> monthlyScores) {
    if (monthlyScores.isEmpty) return const SizedBox.shrink();
    final sortedMonths = monthlyScores.keys.toList()..sort();

    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Score by month', style: KText.h3),
          const SizedBox(height: KSpacing.lg),
          RepaintBoundary(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final m in sortedMonths)
                    SizedBox(
                      width: math.max(46, MediaQuery.textScalerOf(context).scale(30)),
                      child: _ScoreColumn(score: monthlyScores[m] ?? 0, label: _shortMonth(m), spoken: _formatMonthKey(m)),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _shortMonth(String key) {
    final parts = key.split('-');
    return parts.length < 2 ? key : _kMonthsShort[(int.tryParse(parts[1]) ?? 1) - 1];
  }

  Widget _buildBestWorstMonths(YearlyReport report) {
    (String, int)? at(String? key) =>
        key == null ? null : (_formatMonthKey(key).split(' ').first, report.monthlyScores[key] ?? 0);
    return _buildBestWorst(
      name: 'month',
      best: at(report.bestMonthKey),
      worst: report.worstMonthKey == report.bestMonthKey ? null : at(report.worstMonthKey),
    );
  }

  // ─── Records and trends (all time, whatever the period) ─────────────────────

  static String _dayOf(String? key) {
    final d = key == null ? null : DateTime.tryParse(key);
    return d == null ? '' : shortDate(d);
  }

  static String _weekOf(String? key) {
    final parts = (key ?? '').split('-W');
    final year = int.tryParse(parts.first), week = parts.length < 2 ? null : int.tryParse(parts[1]);
    return year == null || week == null ? '' : _weekText(InsightsEngine.mondayOfIsoWeek(year, week));
  }

  /// Personal bests as a ruled list. A record that has not been set yet is
  /// left out rather than shown as a dash.
  Widget? _buildRecords(PersonalBests? pbs, WeeklyReport? report) {
    if (pbs == null) return null;
    final proteinDay = DateTime.tryParse(pbs.highestProteinDayKey ?? '');
    final freshProtein = report != null &&
        proteinDay != null &&
        !proteinDay.isBefore(report.weekStart) &&
        proteinDay.isBefore(report.weekStart.add(const Duration(days: 7)));

    final rows = <({String label, String value, String when, bool fresh})>[
      if ((pbs.highestProteinDay ?? 0) > 0)
        (label: 'Most protein in a day', value: '${pbs.highestProteinDay!.round()} g', when: _dayOf(pbs.highestProteinDayKey), fresh: freshProtein),
      if (pbs.longestLoggingStreak > 0)
        (label: 'Longest logging streak', value: plural(pbs.longestLoggingStreak, 'day'), when: 'Back to back', fresh: false),
      if (pbs.bestMealQualityWeekScore != null)
        (
          label: 'Best week of meals',
          value: '${pbs.bestMealQualityWeekScore} of 100',
          when: _weekOf(pbs.bestMealQualityWeekKey),
          fresh: report != null && pbs.bestMealQualityWeekKey == report.weekKey,
        ),
      if (pbs.highestAvgStepsWeek != null)
        (label: 'Most steps in a week', value: '${thousands(pbs.highestAvgStepsWeek!)} a day', when: _weekOf(pbs.highestAvgStepsWeekKey), fresh: false),
      if (pbs.mostConsistentMonthScore != null)
        (
          label: 'Most consistent month',
          value: '${pbs.mostConsistentMonthScore} of 100',
          when: pbs.mostConsistentMonthKey == null ? '' : _formatMonthKey(pbs.mostConsistentMonthKey!),
          fresh: false,
        ),
    ];
    if (rows.isEmpty) return null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeading('Your records'),
        const SizedBox(height: KSpacing.xs),
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const KHairline(),
          _FactRow(label: rows[i].label, value: rows[i].value, when: rows[i].when, fresh: rows[i].fresh),
        ],
      ],
    );
  }

  Widget? _buildStrengthRecords() {
    // Walks every session: once per data change, not once per build.
    final prs = _memoised('records', () => WorkoutService.instance.getPersonalRecords());
    if (prs.isEmpty) return null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeading('Strength records'),
        const SizedBox(height: KSpacing.xs),
        for (var i = 0; i < prs.length; i++) ...[
          if (i > 0) const KHairline(),
          Builder(builder: (context) {
            final pr = prs[i];
            // The most reps done at any weight, and the weight.
            var reps = 0;
            var at = 0.0;
            pr.maxRepsAtWeight.forEach((w, r) {
              if (r > reps) {
                reps = r;
                at = w;
              }
            });
            Widget line(String what, String value, String? when) => MergeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _Ends(
                      Text.rich(TextSpan(children: [
                        TextSpan(text: what, style: KText.caption.copyWith(fontSize: 13)),
                        TextSpan(
                          text: '   ${_dayOf(when)}',
                          style: KText.caption.copyWith(color: KColor.textMuted, fontFeatures: _kTabular),
                        ),
                      ])),
                      Text(value, style: KText.numSmall.copyWith(fontSize: 13.5)),
                    ),
                  ),
                );
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: KSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(pr.exerciseName, style: KText.h3),
                  const SizedBox(height: 2),
                  line('Heaviest', kgText(pr.bestWeight), pr.bestWeightDate),
                  line('Estimated 1 rep max', kgText(pr.bestEstimatedOneRepMax), pr.bestEstimatedOneRepMaxDate),
                  line('Biggest set', kgText(pr.bestVolume), pr.bestVolumeDate),
                  if (reps > 0) line('Most reps', '$reps at ${kgText(at)}', pr.maxRepsAtWeightDate[at]),
                ],
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget? _buildTrainingTrends() {
    final wService = WorkoutService.instance;
    // Each of these walks the session history (even `sessions` copies it):
    // once per data change, not once per build.
    final trends = _memoised('trends', () {
      final has = wService.sessions.isNotEmpty;
      return (
        hasHistory: has,
        plateaus: has ? wService.getPlateauedExercises() : const <String>[],
        wowVolume: has ? wService.getWeekOverWeekVolumeChangeByMuscle() : const <String, double>{},
        freqTrends: has ? wService.getMuscleFrequencyTrends() : const <String, double>{},
      );
    });
    if (!trends.hasHistory) return null;

    _recoveryFuture ??= wService.hasRecoveryDeterioration();

    return FutureBuilder<bool>(
      future: _recoveryFuture,
      builder: (context, snapshot) {
        final muscles = trends.freqTrends.entries.toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionHeading('Training trends', caption: 'Sets times weight, this week against last.'),
            const SizedBox(height: KSpacing.xs),
            if (snapshot.data ?? false)
              const _ReadLine(
                icon: Icons.bedtime_outlined,
                attention: true,
                text: 'You have been low on recovery 3 days running. A lighter session, more sleep or some easy movement could help.',
              ),
            if (trends.plateaus.isNotEmpty)
              _ReadLine(
                icon: Icons.trending_flat_rounded,
                attention: true,
                text: 'Stuck on ${trends.plateaus.join(', ')}. Try a new rep range, swap the order, or take a lighter week.',
              ),
            if (muscles.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: KSpacing.sm),
                child: Text('No trends yet. A couple more logged sessions gets this going.', style: KText.caption.copyWith(fontSize: 13)),
              ),
            for (var i = 0; i < muscles.length; i++) ...[
              if (i > 0) const KHairline(),
              _FactRow(
                label: muscles[i].key,
                value: insightsShift(trends.wowVolume[muscles[i].key] ?? 0),
                when: 'Trained ${amount(muscles[i].value)} times a week',
              ),
            ],
          ],
        );
      },
    );
  }

  // ─── Helpers ────────────────────────────────────────────────────────────────

  Widget _buildEmptyState(String msg) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KSpacing.sm),
      child: KCard(
        padding: EdgeInsets.zero,
        child: KEmptyState(
          type: KEmptyStateType.general,
          title: 'Nothing to read yet',
          message: msg,
          kyno: true,
          actionLabel: 'Refresh insights',
          onAction: _handleRefresh,
        ),
      ),
    );
  }

  Widget _buildLoadingSkeleton() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 56,
          child: Center(
            child: KLoadingLabel(
              messages: ['Pulling your history…', 'Crunching your week…'],
            ),
          ),
        ),
        KCardShimmer(height: 168),
        SizedBox(height: KSpacing.md),
        KChartShimmer(),
        SizedBox(height: KSpacing.md),
        KCardShimmer(),
      ],
    );
  }

  /// Resolves the selected period to exactly one of skeleton / empty / report.
  ///
  /// The switcher is keyed by tab and state only. Stepping to another week,
  /// month or year keeps the report mounted and updates it in place: the
  /// label morphs, the score and averages roll, rings and bars glide from
  /// the old values. Only a new tab or a new state (loading, empty, report)
  /// cross-fades, with no travel: a fraction of this tall column used to
  /// slide it about 24 px.
  Widget _buildPeriodBody() {
    final bool hasReport;
    final Widget Function() content;
    switch (_selectedTab) {
      case 1:
        final r = InsightsReportService.instance.monthlyFor(_selectedMonthKey ?? '');
        hasReport = r != null;
        content = () => _buildMonthView(r);
      case 2:
        final r = InsightsReportService.instance.yearlyFor(_selectedYearKey ?? '');
        hasReport = r != null;
        content = () => _buildYearView(r);
      default:
        final r = InsightsReportService.instance.weeklyFor(_selectedWeekKey ?? '');
        hasReport = r != null;
        content = () => _buildWeekView(r);
    }

    final skeleton = !hasReport && _initialLoading;
    final state = hasReport ? 'report' : (skeleton ? 'loading' : 'empty');

    if (!skeleton && !_revealDone) {
      // The entrance plays for this first resolved state only.
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealDone = true);
    }

    return AnimatedSwitcher(
      duration: KMotion.of(context, KMotion.standard),
      reverseDuration: KMotion.of(context, KMotion.quick),
      switchInCurve: KMotion.easeOut,
      switchOutCurve: KMotion.accelerate,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
      child: KeyedSubtree(
        key: ValueKey('$_selectedTab|$state'),
        child: skeleton
            ? Semantics(label: 'Loading your report', child: _buildLoadingSkeleton())
            : content(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lastComputed = InsightsReportService.instance.lastComputed;
    final weeklyReport = InsightsReportService.instance.weeklyFor(_selectedWeekKey ?? '');
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return KPage(
      tone: KTone.kyno,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Insights', style: KText.h2),
        actions: [
          IconButton(
            tooltip: 'Refresh insights',
            icon: RotationTransition(
              turns: _spin,
              child: AnimatedOpacity(
                opacity: _isRecomputing ? 0.6 : 1.0,
                duration: KMotion.of(context, KMotion.quick),
                child: Icon(
                  Icons.refresh_rounded,
                  color: _isRecomputing ? KColor.textSecondary : KColor.textPrimary,
                ),
              ),
            ),
            onPressed: _handleRefresh,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: RefreshIndicator(
          onRefresh: _handleRefresh,
          color: KColor.ink,
          backgroundColor: KColor.surface,
          child: ListView(
            padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, bottomInset + 48),
            children: [
              // Data Freshness Indicator
              _reveal(0, Semantics(
                liveRegion: true,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _isRecomputing ? Icons.sync_rounded : Icons.schedule_rounded,
                      size: 13,
                      color: KColor.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        _isRecomputing
                            ? 'Updating from your logs…'
                            : lastComputed == null
                                ? 'Not updated yet'
                                : 'Updated ${agoText(lastComputed)}',
                        style: KText.caption.copyWith(fontFeatures: _kTabular),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              )),
              const SizedBox(height: KSpacing.lg),

              _reveal(1, _buildTabs()),

              // Refresh failure keeps the previous report on screen.
              _EasedSize(
                child: _refreshFailed
                    ? Padding(
                        padding: const EdgeInsets.only(top: KSpacing.lg),
                        child: KErrorCard(
                          title: "Couldn't refresh insights",
                          message: 'Your last report is still shown below. Check your connection and try again.',
                          onRetry: _handleRefresh,
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              const SizedBox(height: KSpacing.lg),

              // Sub-views based on Tab selection
              _buildPeriodBody(),

              // All time, whatever the period above. A part with nothing in
              // it takes its gap with it.
              for (final part in [
                _buildRecords(InsightsReportService.instance.personalBests, _selectedTab == 0 ? weeklyReport : null),
                _buildStrengthRecords(),
                _buildTrainingTrends(),
              ])
                if (part != null) ...[
                  const SizedBox(height: _sectionGap),
                  _reveal(10, part),
                ],
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Words for the numbers ────────────────────────────────────────────────────

/// A report's score, counted back into whole days: "4 of 6 days" is a week
/// anyone recognises, where "67% protein target hit rate" is not.
@immutable
@visibleForTesting
class InsightsTally {
  const InsightsTally({
    required this.score,
    required this.days,
    required this.logged,
    required this.protein,
    required this.calories,
    required this.trained,
    required this.quality,
  });

  /// The score keeps shares; [logged] and [trained] are the days behind
  /// them. The days in the period follow from the share of days logged (a
  /// week still running counts only the days so far).
  factory InsightsTally.of(ConsistencyScore s, {required int logged, required int trained}) => InsightsTally(
        score: s,
        days: s.loggingConsistency > 0 ? math.max(logged, (logged / s.loggingConsistency).round()) : logged,
        logged: logged,
        protein: (s.proteinAdherence * logged).round(),
        calories: (s.calorieAdherence * logged).round(),
        trained: trained,
        quality: (s.mealQuality * 100).round(),
      );

  final ConsistencyScore score;

  /// Days in the period, and of those: logged, on protein, on calories,
  /// trained.
  final int days, logged, protein, calories, trained;

  /// Meal quality out of 100; 0 when nothing could be scored.
  final int quality;

  /// Targets can only be judged on days with food in them.
  String get ofLogged => logged == days ? ' of ${plural(days, 'day')}' : ' of $logged logged days';
}

/// "Up 18 points on the week before."
@visibleForTesting
String insightsScoreLine(int change, {required String than}) => change == 0
    ? 'The same score as $than.'
    : '${change > 0 ? 'Up' : 'Down'} ${plural(change.abs(), 'point')} on $than.';

/// What moved between two reports, in days: "Against the week before: 2 more
/// logged days and 1 fewer protein day. No change in calories or training."
/// Works from whole numbers, so nothing can move by "-0%".
@visibleForTesting
String insightsChangeLine(InsightsTally now, InsightsTally before, {required String than}) {
  final moved = <String>[], same = <String>[];
  void days(int by, String what, String name) {
    if (by == 0) {
      same.add(name);
    } else {
      moved.add('${by.abs()} ${by > 0 ? 'more' : 'fewer'} $what ${by.abs() == 1 ? 'day' : 'days'}');
    }
  }

  days(now.logged - before.logged, 'logged', 'logging');
  days(now.protein - before.protein, 'protein', 'protein');
  days(now.calories - before.calories, 'calorie', 'calories');
  days(now.trained - before.trained, 'training', 'training');
  if (now.quality > 0 && before.quality > 0) {
    final by = now.quality - before.quality;
    by == 0 ? same.add('meal quality') : moved.add('meal quality ${by > 0 ? 'up' : 'down'} ${plural(by.abs(), 'point')}');
  }
  String list(List<String> parts, String last) =>
      parts.length < 2 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} $last ${parts.last}';
  if (moved.isEmpty) return 'No change from $than.';
  return 'Against $than: ${list(moved, 'and')}.${same.isEmpty ? '' : ' No change in ${list(same, 'or')}.'}';
}

/// The best move of the period, in a sentence.
@visibleForTesting
String insightsGainLine(TopImprovement gain) {
  final points = gain.delta.round();
  final by = points > 0 ? ', up ${plural(points, 'point')}' : '';
  return switch (gain.metric) {
    ImprovementMetric.consistencyScore => points > 0 ? 'Your score is up ${plural(points, 'point')}.' : 'Your score is up a touch.',
    ImprovementMetric.proteinAdherence => 'Protein improved the most.',
    ImprovementMetric.calorieAdherence => 'Calories improved the most.',
    ImprovementMetric.loggingConsistency => 'Logging improved the most.',
    ImprovementMetric.mealQuality => 'Meal quality improved the most$by.',
  };
}

/// A change in percent as words: "Up 12%", "Down 8%", "No change". Decided
/// after rounding, so -0.3 is no change, never "-0%".
@visibleForTesting
String insightsShift(double percent) {
  final p = percent.isFinite ? percent.round() : 0;
  if (p == 0) return 'No change';
  if (p <= -100) return 'None yet';
  return p > 0 ? 'Up ${thousands(p)}%' : 'Down ${p.abs()}%';
}

// ─── Private building blocks ──────────────────────────────────────────────────

/// A section's name as everywhere else in the app: a line of type over
/// space, with an optional quiet caption and one way onward.
class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title, {this.caption, this.trailing});

  final String title;
  final String? caption;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return _Ends(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(title, style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700))),
          if (caption != null) ...[
            const SizedBox(height: 2),
            Text(caption!, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted)),
          ],
        ],
      ),
      trailing,
      align: WrapCrossAlignment.center,
    );
  }
}

/// A name at one end of the line and its value at the other. The value drops
/// to its own line when large text leaves no room beside the name, so
/// neither is ever cut or squeezed.
class _Ends extends StatelessWidget {
  const _Ends(this.name, this.value, {this.align = WrapCrossAlignment.end});
  final Widget name;
  final Widget? value;
  final WrapCrossAlignment align;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: align,
          spacing: KSpacing.md,
          children: [name, ?value],
        ),
      );
}

/// One reading of the numbers: a small mark and a sentence. The mark is
/// ember when it asks for attention.
class _ReadLine extends StatelessWidget {
  const _ReadLine({required this.icon, required this.text, this.attention = false});
  final IconData icon;
  final String text;
  final bool attention;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: ExcludeSemantics(child: Icon(icon, size: 17, color: attention ? KColor.ember : KColor.textPrimary)),
            ),
            const SizedBox(width: KSpacing.md),
            Expanded(child: Text(text, style: KText.body.copyWith(height: 1.5))),
          ],
        ),
      );
}

/// A named run of short lines ("What went well").
class _ReadGroup extends StatelessWidget {
  const _ReadGroup(this.title, this.items, {this.attention = false});
  final String title;
  final List<String> items;
  final bool attention;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (attention) ...[KDot(color: KColor.ember, size: 7), const SizedBox(width: 8)],
              Expanded(child: Semantics(header: true, child: Text(title, style: KText.h3))),
            ],
          ),
          const SizedBox(height: 4),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(item, style: KText.body.copyWith(height: 1.45, color: KColor.textSecondary)),
            ),
        ],
      );
}

@immutable
class _TrioItem {
  const _TrioItem(this.value, this.label, this.color);
  final String value, label;
  final Color color;
}

/// Two or three numbers side by side with hairline rules between, each
/// keyed to its meaning by a dot. The same rhythm as Profile's counts.
class _Trio extends StatelessWidget {
  const _Trio(this.items);
  final List<_TrioItem> items;

  @override
  Widget build(BuildContext context) => KEqualHeightRow(
        gap: 1,
        ruleColor: KColor.divider,
        children: [
          for (final item in items)
            Semantics(
              label: '${item.label}: ${item.value}',
              excludeSemantics: true,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Rolls from the last period's number when the period changes.
                  KRollingNumber(item.value, style: KText.numMedium, alignment: Alignment.center),
                  const SizedBox(height: 5),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      KDot(color: item.color, size: 6),
                      const SizedBox(width: 5),
                      Flexible(child: Text(item.label, textAlign: TextAlign.center, style: KText.caption.copyWith(fontSize: 12.5))),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
}

/// A fact and when it happened on the left, its number on the right.
class _FactRow extends StatelessWidget {
  const _FactRow({required this.label, required this.value, required this.when, this.fresh = false});
  final String label, value, when;

  /// Set in the period being read.
  final bool fresh;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: _Ends(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: KText.bodyMedium.copyWith(fontSize: 14.5)),
                if (when.isNotEmpty || fresh) ...[
                  const SizedBox(height: 1),
                  Text(
                    [if (fresh) 'New', if (when.isNotEmpty) when].join(', '),
                    style: KText.caption.copyWith(
                      fontSize: 12.5,
                      color: fresh ? KColor.textPrimary : KColor.textMuted,
                      fontFeatures: _kTabular,
                    ),
                  ),
                ],
              ],
            ),
            Text(value, style: KText.numSmall.copyWith(fontSize: 15)),
            align: WrapCrossAlignment.center,
          ),
        ),
      );
}

/// A badge won in the period: its medal, name and day.
class _WonBadge extends StatelessWidget {
  const _WonBadge({required this.entry});
  final BadgeEntry entry;

  @override
  Widget build(BuildContext context) {
    final tag = 'insights:${entry.id}';
    return Pressable(
      key: ValueKey('achievement_${entry.id}'),
      onTap: () => openBadge(context, entry.id, heroTag: tag),
      semanticLabel: '${entry.spoken}. ${entry.badge.description}',
      borderRadius: KRadius.sm,
      scale: 0.985,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
        child: Row(
          children: [
            BadgeHero(entry: entry, size: 56, tag: tag),
            const SizedBox(width: KSpacing.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.badge.title, style: KText.h3),
                  const SizedBox(height: 2),
                  Text(
                    entry.standing,
                    style: KText.caption.copyWith(
                      fontSize: 12.5,
                      fontFeatures: _kTabular,
                      color: entry.isNew ? KColor.textPrimary : KColor.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The key one step from [selected] among [keys] (sorted, which is time
/// order for week, month and year keys), or null when the step would change
/// nothing: at the first or last key, or with no keys at all. An unknown
/// [selected] steps to the latest key.
@visibleForTesting
String? insightsPeriodStep(Iterable<String> keys, String? selected, {required bool next}) {
  final sorted = keys.toList()..sort();
  if (sorted.isEmpty) return null;
  final i = sorted.indexOf(selected ?? '');
  final target = i == -1 ? sorted.last : sorted[(i + (next ? 1 : -1)).clamp(0, sorted.length - 1)];
  return target == selected ? null : target;
}

/// Values worked out from the logs and sessions, kept until those change.
///
/// [read] returns the cached value for a key while the stamp stays the
/// same; a new stamp (a logged meal, a saved session, a recompute, another
/// profile, a new day) empties the memo first, so nothing stale survives.
@visibleForTesting
class InsightsMemo {
  Object? _stamp;
  final Map<String, Object> _values = {};

  T read<T extends Object>(Object stamp, String key, T Function() compute) {
    if (stamp != _stamp) {
      _values.clear();
      _stamp = stamp;
    }
    return _values.putIfAbsent(key, compute) as T;
  }

  void clear() {
    _values.clear();
    _stamp = null;
  }
}

/// Eases its child's height changes (KMotion.standard, easeOut, top edge
/// fixed). Under reduced motion the child just takes its new size: an
/// AnimatedSize with a zero duration finishes inside its own layout and
/// asserts.
class _EasedSize extends StatelessWidget {
  const _EasedSize({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (KMotion.reduced(context)) return child;
    return AnimatedSize(
      duration: KMotion.standard,
      curve: KMotion.easeOut,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

/// The period's name ("Jun 1 to Jun 7, 2026"). When the period changes it
/// morphs letter by letter, rolling up for a later period and down for an
/// earlier one ([order] is its place in the sequence). A morph is one line,
/// so when the name needs two lines at the user's text size it is a plain
/// wrapping Text instead: the name is never cut or shrunk.
class _PeriodLabel extends StatelessWidget {
  const _PeriodLabel({required this.label, required this.order, required this.style});
  final String label;
  final int order;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: DefaultTextStyle.of(context).style.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final fits = painter.width <= box.maxWidth;
        painter.dispose();
        if (!fits) return Text(label, style: style, textAlign: TextAlign.center);
        return KTextMorph(label, style: style, order: order);
      },
    );
  }
}

/// Single bar in a score column chart: value on top, rounded data-end, label.
class _ScoreColumn extends StatelessWidget {
  const _ScoreColumn({required this.score, required this.label, required this.spoken});
  final int score;
  final String label, spoken;

  static const _slot = BorderRadius.vertical(top: Radius.circular(4), bottom: Radius.circular(2));

  @override
  Widget build(BuildContext context) {
    final fraction = (score / 100.0).clamp(0.0, 1.0);
    return Semantics(
      label: '$spoken: score $score',
      excludeSemantics: true,
      child: Column(
        children: [
          Text('$score', style: KText.numSmall.copyWith(fontSize: 12)),
          const SizedBox(height: 6),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: fraction),
            duration: KMotion.of(context, KMotion.slow),
            curve: KMotion.emphasizedCurve,
            // A slot as tall as 100, filled to the score in ink.
            builder: (context, v, _) => Container(
              width: 18,
              height: 72,
              alignment: Alignment.bottomCenter,
              decoration: BoxDecoration(color: KColor.track.withValues(alpha: 0.55), borderRadius: _slot),
              child: Container(
                width: 18,
                height: 4 + 68 * v,
                decoration: BoxDecoration(
                  color: KColor.ink.withValues(alpha: KColor.isDark ? 0.9 : 0.85),
                  borderRadius: _slot,
                ),
              ),
            ),
          ),
          const SizedBox(height: KSpacing.sm),
          Text(label, textAlign: TextAlign.center, style: KText.caption.copyWith(fontSize: 11, color: KColor.textMuted)),
        ],
      ),
    );
  }
}
