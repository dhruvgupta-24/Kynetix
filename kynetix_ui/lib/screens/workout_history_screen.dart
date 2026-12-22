import 'dart:async' show scheduleMicrotask;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_theme.dart';
import '../ui/k_rolling.dart';
import '../ui/k_segmented.dart';
import '../ui/k_text_morph.dart';
import '../ui/k_toast.dart';
import '../models/workout_history_view_model.dart';
import '../models/workout_session.dart';
import '../models/workout_split.dart';
import '../services/achievement_engine.dart' show AchievementInfo;
import '../services/workout_service.dart';
import '../widgets/k_equal_height_row.dart';
import '../widgets/muscle_body_map.dart';
import '../widgets/muscle_crop.dart';
import '../widgets/session_exercise_card.dart';
import '../widgets/session_summary.dart';
import '../widgets/workout_share_card.dart';

// ─── WorkoutHistoryScreen ─────────────────────────────────────────────────────
//
// Dedicated screen for viewing all workout history and dashboard analytics.
// Uses a cached WorkoutHistoryViewModel to avoid redundant computations.
//
// Lives in the Train world. Chrome is monochrome (ink selected states,
// hairlines); data is drawn in ink (series lines, the heatmap, the latest
// bar). Ember marks a new best (a small dot, always with the words) and what
// needs attention (a muscle left out, a session still running), nothing else.
//
// Tabs:
//   1. Analytics — Bento stats grid, contribution heatmap, achievements,
//                  muscle group balance, and exercise trends.
//   2. Sessions  — Timeline of sessions grouped by week with calendar strip
//                  and search functionality.

class WorkoutHistoryScreen extends StatefulWidget {
  const WorkoutHistoryScreen({super.key});

  @override
  State<WorkoutHistoryScreen> createState() => _WorkoutHistoryScreenState();
}

class _WorkoutHistoryScreenState extends State<WorkoutHistoryScreen>
    with SingleTickerProviderStateMixin {
  final _svc = WorkoutService.instance;

  // Selected time filter
  TimeRangeFilter _selectedFilter = TimeRangeFilter.last30Days;
  // Selected heatmap year
  int _selectedHeatmapYear = DateTime.now().year;

  late final TabController _tabCtrl;

  /// Computed view models by (range, heatmap year), all from the history in
  /// [_vmSource]. Flipping between ranges or years reuses what was already
  /// worked out instead of recomputing the whole screen on every tap; any
  /// change to the history itself empties it.
  final Map<(TimeRangeFilter, int), WorkoutHistoryViewModel> _vmCache = {};

  /// The session rows' heroes fly only to a session's own page. Train's last
  /// workout chip shares a tag with one row, so they are switched off the
  /// moment this screen pops: closing history never flings a row at Train.
  final _sessionHeroes = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    _svc.addListener(_onServiceChange);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _svc.removeListener(_onServiceChange);
    _sessionHeroes.dispose();
    super.dispose();
  }

  /// Identity of the history the cached view model was computed from. The
  /// service also notifies for things the history screen doesn't show (draft
  /// edits, sleep/HRV sync), and recomputing the view model is the most
  /// expensive thing on this screen, so it's only rebuilt when this changes.
  Object? _vmSource;

  Object _historySignature() => (
    _svc.lastWorkoutsChangedAt,
    _svc.sessions.length,
    _svc.isReady,
    _svc.split.name,
    _svc.trainingDays.map((d) => d.weekday).join(','),
  );

  void _onServiceChange() {
    if (!mounted) return;
    if (_vmCache.isNotEmpty && _vmSource == _historySignature()) return;
    setState(_vmCache.clear);
  }

  WorkoutHistoryViewModel _getVm() {
    final source = _historySignature();
    if (source != _vmSource) {
      _vmCache.clear();
      _vmSource = source;
    }
    return _vmCache[(_selectedFilter, _selectedHeatmapYear)] ??=
        WorkoutHistoryViewModel.compute(
          service: _svc,
          filter: _selectedFilter,
          heatmapYear: _selectedHeatmapYear,
        );
  }

  @override
  Widget build(BuildContext context) {
    // History lives in WorkoutService; until it has hydrated, an empty view
    // model would wrongly read as "nothing logged yet". The wait is a
    // skeleton shaped like the screen (shown only if it lasts), cross-faded
    // to the real thing.
    final ready = _svc.isReady;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _sessionHeroes.value = false;
      },
      child: KPage(
        tone: KTone.train,
        body: KSkeletonSwitcher(
          fill: true,
          loading: !ready,
          skeleton: const _HistoryLoading(),
          child: ready ? _buildHistory(context, _getVm()) : const SizedBox.shrink(),
        ),
      ),
    );
  }

  Widget _buildHistory(BuildContext context, WorkoutHistoryViewModel vm) {
    return NestedScrollView(
      headerSliverBuilder: (context, inner) => [
        SliverAppBar(
          // Opaque: at 86% the cards scrolling under the title and the
          // Analytics / Sessions switch showed through and muddied both.
          backgroundColor: KColor.bg,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          pinned: true,
          toolbarHeight: 64,
          iconTheme: IconThemeData(color: KColor.textPrimary),
          titleSpacing: 0,
          title: Text(
            'Workout history',
            maxLines: 2,
            style: KText.h2.copyWith(fontSize: 17, height: 1.15),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KSpacing.lg,
                2,
                KSpacing.lg,
                10,
              ),
              child: _SegmentedTabs(controller: _tabCtrl),
            ),
          ),
        ),
      ],
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _AnalyticsTab(
            vm: vm,
            selectedHeatmapYear: _selectedHeatmapYear,
            // The cache keys on both; a range or year seen before is
            // instant.
            onFilterChanged: (filter) {
              setState(() => _selectedFilter = filter);
            },
            onHeatmapYearChanged: (year) {
              setState(() => _selectedHeatmapYear = year);
            },
          ),
          ValueListenableBuilder<bool>(
            valueListenable: _sessionHeroes,
            builder: (context, on, tab) => HeroMode(enabled: on, child: tab!),
            child: _SessionsTab(vm: vm, service: _svc),
          ),
        ],
      ),
    );
  }
}

/// Waiting state while workout history hydrates. The back button and title
/// are there at once; the body is a skeleton shaped like the Analytics page
/// (tabs, range chips, the overview bento, the heatmap) that only appears if
/// the wait passes ~200 ms, so a quick load never flashes it. No Timer: one
/// controller holds the delay and the fade.
class _HistoryLoading extends StatefulWidget {
  const _HistoryLoading();

  /// How long a load may take before the skeleton shows.
  static const Duration delay = Duration(milliseconds: 200);

  @override
  State<_HistoryLoading> createState() => _HistoryLoadingState();
}

class _HistoryLoadingState extends State<_HistoryLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this);
  Animation<double> _shown = kAlwaysDismissedAnimation;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // The delay holds under reduced motion too (it avoids a flash, it is
    // not motion); only the fade after it goes.
    final fade = KMotion.of(context, KMotion.quick);
    final total = _HistoryLoading.delay + fade;
    final start = _HistoryLoading.delay.inMicroseconds / total.inMicroseconds;
    _shown = _ctrl.drive(CurveTween(
      curve: fade == Duration.zero
          ? const Threshold(1.0)
          : Interval(start, 1.0, curve: KMotion.easeOut),
    ));
    _ctrl
      ..duration = total
      ..forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  static Widget _box({double? width, required double height, BorderRadius radius = KRadius.md}) =>
      Container(
        width: width,
        height: height,
        // A mask only: KShimmer tints it.
        decoration: BoxDecoration(color: Colors.white, borderRadius: radius),
      );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          toolbarHeight: 64,
          iconTheme: IconThemeData(color: KColor.textPrimary),
          titleSpacing: 0,
          title: Text(
            'Workout history',
            style: KText.h2.copyWith(fontSize: 17, height: 1.15),
          ),
        ),
        Expanded(
          child: Semantics(
            label: 'Loading workout history',
            child: FadeTransition(
              opacity: _shown,
              child: KShimmer(
                child: ListView(
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(KSpacing.lg, 2, KSpacing.lg, KSpacing.lg),
                  children: [
                    // Analytics / Sessions switch
                    _box(height: 48, radius: KRadius.md),
                    const SizedBox(height: KSpacing.lg),
                    // Range chips
                    Row(
                      children: [
                        for (final w in const [92.0, 84.0, 96.0])
                          Padding(
                            padding: const EdgeInsets.only(right: KSpacing.sm),
                            child: _box(width: w, height: 40, radius: KRadius.pill),
                          ),
                      ],
                    ),
                    const SizedBox(height: KSpacing.lg),
                    // Overview: the hero and its two satellites
                    _box(width: 96, height: 14, radius: KRadius.pill),
                    const SizedBox(height: KSpacing.md),
                    SizedBox(
                      height: 176,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 11, child: _box(height: 176, radius: KRadius.xl)),
                          const SizedBox(width: KSpacing.sm),
                          Expanded(
                            flex: 9,
                            child: Column(
                              children: [
                                Expanded(child: _box(height: 84, radius: KRadius.lg)),
                                const SizedBox(height: KSpacing.sm),
                                Expanded(child: _box(height: 84, radius: KRadius.lg)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: KSpacing.sm),
                    _box(height: 80, radius: KRadius.lg),
                    const SizedBox(height: KSpacing.xxl),
                    // Workout consistency
                    _box(width: 150, height: 14, radius: KRadius.pill),
                    const SizedBox(height: KSpacing.md),
                    _box(height: 132, radius: KRadius.lg),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ─── Shared private building blocks ──────────────────────────────────────────

const _kTabular = [FontFeature.tabularFigures()];

const _kMonthsShort = [
  '',
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Tabular numeric style at an arbitrary size.
TextStyle _num(
  double size, {
  Color? color,
  FontWeight weight = FontWeight.w700,
}) => KText.numSmall.copyWith(
  fontSize: size,
  color: color ?? KColor.textPrimary,
  fontWeight: weight,
);

/// Card / row hairline: a light seam on Carbon, the warm border on Paper.
/// A getter so it follows the active theme.
Color get _hairline =>
    KColor.isDark ? KColor.fg.withValues(alpha: 0.07) : KColor.border;

/// Chart gridline: faint on Carbon, a touch firmer on Paper so it survives
/// the warm white.
Color get _gridline => KColor.fg.withValues(alpha: KColor.isDark ? 0.08 : 0.1);

/// Sentence-case form field label.
TextStyle get _formLabel => KText.caption.copyWith(
  fontSize: 13,
  color: KColor.textSecondary,
  fontWeight: FontWeight.w600,
);

/// Analytics / Sessions switch. The thumb rides the TabController's
/// animation, so it tracks a swipe between the two pages.
class _SegmentedTabs extends StatelessWidget {
  const _SegmentedTabs({required this.controller});
  final TabController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => KSegmented<int>(
        segments: const [
          KSegment(0, 'Analytics'),
          KSegment(1, 'Sessions'),
        ],
        value: controller.index,
        height: 44,
        position: controller.animation,
        onChanged: (i) => controller.animateTo(
          i,
          duration: KMotion.of(context, KMotion.standard),
          curve: KMotion.emphasizedCurve,
        ),
      ),
    );
  }
}

/// Section heading, the plain one every screen uses, with room for a quiet
/// caption at its far end.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.caption});
  final String title;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final heading = Semantics(
      container: true,
      header: true,
      child: Text(title, style: KText.h3.copyWith(fontSize: 17, fontWeight: FontWeight.w700)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.md),
      child: caption == null
          ? heading
          // The caption drops under the heading when large text leaves no
          // room beside it.
          : Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: KSpacing.md,
              runSpacing: 2,
              children: [
                heading,
                Text(caption!, style: KText.caption.copyWith(fontSize: 13, fontFeatures: _kTabular)),
              ],
            ),
    );
  }
}

/// Small pill badge: icon + label, tinted by [color]. The icon/label carry
/// the meaning; colour only decorates.
class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color, this.icon});
  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: KColor.isDark ? 0.14 : 0.1),
        borderRadius: KRadius.pill,
        border: Border.all(color: color.withValues(alpha: 0.28), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            ExcludeSemantics(child: Icon(icon, size: 12, color: color)),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: Text(
              label,
              style: KText.caption.copyWith(
                fontSize: 11,
                color: color,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                fontFeatures: _kTabular,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "3 new bests" beside an ember dot: the mark a record wears everywhere (the
/// finish screen's tick, the trend lines), kept small so a list full of
/// records doesn't read as a list full of alerts.
class _BestsLabel extends StatelessWidget {
  const _BestsLabel(this.count);
  final int count;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      KDot(color: KColor.ember, size: 6),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          plural(count, 'new best'),
          style: _num(13, color: KColor.textPrimary, weight: FontWeight.w600),
        ),
      ),
    ],
  );
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.status);
  final WorkoutStatus status;

  @override
  Widget build(BuildContext context) {
    final (Color color, String label, IconData icon) = switch (status) {
      WorkoutStatus.completed => (
        KColor.green,
        'Completed',
        Icons.check_circle_rounded,
      ),
      WorkoutStatus.partial => (
        KColor.textSecondary,
        'Partial',
        Icons.timelapse_rounded,
      ),
      WorkoutStatus.abandoned => (
        KColor.textMuted,
        'Abandoned',
        Icons.cancel_outlined,
      ),
      WorkoutStatus.active => (
        KColor.ember,
        'Active',
        Icons.play_circle_fill_rounded,
      ),
    };
    return _Badge(label: label, color: color, icon: icon);
  }
}

/// Rounded neutral square holding an icon; only the glyph carries [color].
class _IconTile extends StatelessWidget {
  const _IconTile({required this.icon, required this.color, this.size = 30});
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.05),
          borderRadius: const BorderRadius.all(Radius.circular(10)),
        ),
        child: Icon(icon, color: color, size: size * 0.52),
      ),
    );
  }
}

/// Keeps a tab's subtree (scroll position, one-shot entrance) alive while the
/// other tab is shown.
class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});
  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// Plays a one-shot 0→1 draw-in the first time it mounts; cut to the end state
/// under reduced motion. The animation is handed to painters as `repaint:`.
class _DrawIn extends StatefulWidget {
  const _DrawIn({required this.builder});
  final Widget Function(BuildContext context, Animation<double> progress)
  builder;

  @override
  State<_DrawIn> createState() => _DrawInState();
}

class _DrawInState extends State<_DrawIn> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: KMotion.slow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final d = KMotion.of(context, KMotion.slow);
    if (d == Duration.zero) {
      _ctrl.value = 1;
    } else {
      _ctrl.duration = d;
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _ctrl);
}

/// Shared series renderer: an ink line over a faint ink wash, revealed
/// along its path length. Subclasses supply the point offsets for a size.
abstract class _RevealSeriesPainter extends CustomPainter {
  _RevealSeriesPainter(this.reveal) : super(repaint: reveal);

  final Animation<double> reveal;

  /// Palette at construction (painters are rebuilt every build). Compared in
  /// subclasses' shouldRepaint so a theme switch repaints the gridlines.
  final bool dark = KColor.isDark;

  final Paint _line = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final Paint _area = Paint()..style = PaintingStyle.fill;

  Size? _laidOut;
  List<Offset> offsets = const [];
  Path _linePath = Path();
  Path _areaPath = Path();
  ui.PathMetric? _metric;

  double get strokeWidth => 2.0;

  List<Offset> computeOffsets(Size size);

  void ensureLayout(Size size) {
    if (_laidOut == size) return;
    _laidOut = size;
    offsets = computeOffsets(size);
    if (offsets.isEmpty) return;
    // The app's one smooth curve: through every point, never past them.
    _linePath = kSmoothPath(offsets);
    _areaPath = Path.from(_linePath)
      ..lineTo(offsets.last.dx, size.height)
      ..lineTo(offsets.first.dx, size.height)
      ..close();
    final metrics = _linePath.computeMetrics().toList();
    _metric = metrics.isEmpty ? null : metrics.first;
    _line
      ..strokeWidth = strokeWidth
      ..shader = null
      ..color = KColor.ink;
    // The same faint wash as KSparkline, so every line looks like one family.
    _area.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        KColor.ink.withValues(alpha: 0.14),
        KColor.ink.withValues(alpha: 0),
      ],
    ).createShader(Offset.zero & size);
  }

  /// Paints the revealed series and returns the x of the line's tip.
  double paintSeries(Canvas canvas, Size size) {
    final metric = _metric;
    if (offsets.length < 2 || metric == null) return size.width;
    final t = KMotion.emphasizedCurve.transform(reveal.value.clamp(0.0, 1.0));
    final done = t >= 1.0;
    final len = metric.length * t;
    final tipX = done
        ? size.width
        : (metric.getTangentForOffset(len)?.position.dx ?? size.width);
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, tipX + 0.5, size.height));
    canvas.drawPath(_areaPath, _area);
    canvas.restore();
    canvas.drawPath(done ? _linePath : metric.extractPath(0, len), _line);
    return tipX;
  }

  bool get revealDone => reveal.value >= 1.0;
}

// ─── Analytics Tab ────────────────────────────────────────────────────────────

class _AnalyticsTab extends StatelessWidget {
  final WorkoutHistoryViewModel vm;
  final int selectedHeatmapYear;
  final ValueChanged<TimeRangeFilter> onFilterChanged;
  final ValueChanged<int> onHeatmapYearChanged;

  const _AnalyticsTab({
    required this.vm,
    required this.selectedHeatmapYear,
    required this.onFilterChanged,
    required this.onHeatmapYearChanged,
  });

  @override
  Widget build(BuildContext context) {
    if (vm.allSessions.isEmpty) {
      return LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: const Center(
              child: _EmptyHistoryPlaceholder(
                title: 'Nothing logged yet',
                subtitle:
                    'Your first session sets the tone. Charts, streaks and new bests show up once you save one.',
                ctaText: 'Back to Train',
              ),
            ),
          ),
        ),
      );
    }

    final bottom = MediaQuery.paddingOf(context).bottom + KSpacing.xxxl;
    final unlocked = vm.achievements.where((a) => a.achieved).length;

    // Slivers: the fixed sections lay out lazily, and the exercise directory
    // (one card per exercise, can be dozens) is a lazy builder instead of a
    // shrink-wrapped list that built every card the moment it scrolled near.
    return _KeepAlive(
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              KSpacing.lg,
              KSpacing.md,
              KSpacing.lg,
              0,
            ),
            sliver: SliverList.list(
              children: [
                // Time filter chip row
                KReveal(
                  index: 0,
                  child: _FilterChips(
                    selected: vm.filter,
                    onChanged: onFilterChanged,
                  ),
                ),
                const SizedBox(height: KSpacing.lg),

                // Bento Stats Grid
                _KeepAlive(
                  child: KReveal(
                    index: 1,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _SectionHeader('Overview'),
                        _BentoGrid(vm: vm),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: KSpacing.sm),
                KReveal(
                  index: 2,
                  child: _HighlightInfoRow(
                    mostTrainedMuscle: vm.mostTrainedMuscle,
                    mostPerformedExercise: vm.mostPerformedExercise,
                  ),
                ),
                const SizedBox(height: KSpacing.xxl),

                // Workout heatmap contribution graph
                _KeepAlive(
                  child: KReveal(
                    index: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _SectionHeader('Workout consistency'),
                        _HeatmapGrid(
                          vm: vm,
                          selectedYear: selectedHeatmapYear,
                          onYearChanged: onHeatmapYearChanged,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: KSpacing.xxl),

                // Consistency Analytics Dashboard Card
                const _SectionHeader('Training habits'),
                _KeepAlive(child: _ConsistencyDashboardCard(vm: vm)),
                const SizedBox(height: KSpacing.xxl),

                // Muscle Analytics & neglect detection
                const _SectionHeader('Muscle balance'),
                _KeepAlive(child: _MuscleAnalyticsCard(vm: vm)),
                const SizedBox(height: KSpacing.xxl),

                // Achievements Section
                _SectionHeader(
                  'Achievements',
                  caption: '$unlocked of ${vm.achievements.length} unlocked',
                ),
                _KeepAlive(
                  child: _AchievementsList(achievements: vm.achievements),
                ),
                const SizedBox(height: KSpacing.xxl),

                // Exercise Rankings Card
                const _SectionHeader('Exercise rankings'),
                _KeepAlive(child: _ExerciseRankingsCard(vm: vm)),
                const SizedBox(height: KSpacing.xxl),

                // Exercise progression trends directory
                const _SectionHeader(
                  'Exercise progression',
                  caption: 'Estimated max, last 3 sessions',
                ),
              ],
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(KSpacing.lg, 0, KSpacing.lg, bottom),
            sliver: _ExerciseAnalyticsList(vm: vm),
          ),
        ],
      ),
    );
  }
}

// ─── Time filter chips ────────────────────────────────────────────────────────

/// "30 days", "This year": the model's labels, in sentence case.
String _rangeLabel(TimeRangeFilter f) => _sentenceCase(f.label);

class _FilterChips extends StatelessWidget {
  const _FilterChips({required this.selected, required this.onChanged});
  final TimeRangeFilter selected;
  final ValueChanged<TimeRangeFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: TimeRangeFilter.values.map((f) {
          final isSelected = selected == f;
          return Padding(
            padding: const EdgeInsets.only(right: KSpacing.sm),
            child: Semantics(
              button: true,
              selected: isSelected,
              label: '${_rangeLabel(f)} range',
              excludeSemantics: true,
              child: Pressable(
                borderRadius: KRadius.pill,
                onTap: () {
                  KHaptics.select();
                  onChanged(f);
                },
                child: AnimatedContainer(
                  duration: KMotion.of(context, KMotion.quick),
                  curve: KMotion.emphasizedCurve,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? null
                        : (KColor.isDark
                              ? KColor.fg.withValues(alpha: 0.05)
                              : KColor.card),
                    gradient: isSelected ? KShade.convex(KColor.ink) : null,
                    boxShadow: isSelected ? KShadow.lifted : null,
                    borderRadius: KRadius.pill,
                    border: Border.all(
                      color: isSelected ? KColor.ink : _hairline,
                    ),
                  ),
                  child: Text(
                    _rangeLabel(f),
                    style: KText.caption.copyWith(
                      fontSize: 13,
                      color: isSelected ? KColor.onInk : KColor.textSecondary,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ─── Bento Grid ───────────────────────────────────────────────────────────────
//
// Hierarchy: one hero (workouts), two compact satellites (streak, PRs), one
// wide strip (volume with a per-session area trend), and a footer pair.

class _BentoGrid extends StatelessWidget {
  const _BentoGrid({required this.vm});
  final WorkoutHistoryViewModel vm;

  @override
  Widget build(BuildContext context) {
    final sorted = [...vm.filteredSessions]
      ..sort((a, b) => a.date.compareTo(b.date));
    // The number each session finished on (drop sets count, warm-ups don't).
    final volumes = [for (final s in sorted) s.totalVolume];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The hero and its two satellites share one height, which only an
        // intrinsic pass can give them. It is cheap now: the counts inside
        // roll by moving digits (paint only), so it no longer re-runs on
        // every frame of an 800 ms count.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 11,
                child: _BentoHero(
                  workouts: vm.totalWorkouts,
                  range: switch (vm.filter) {
                    TimeRangeFilter.last7Days => 'in the last 7 days',
                    TimeRangeFilter.last30Days => 'in the last 30 days',
                    TimeRangeFilter.last90Days => 'in the last 90 days',
                    TimeRangeFilter.thisYear => 'this year',
                    TimeRangeFilter.allTime => 'since you started',
                  },
                  averageDuration: vm.averageDuration,
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Expanded(
                flex: 9,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _BentoCard(
                        title: 'Current streak',
                        value: vm.currentStreak,
                        icon: Icons.local_fire_department_rounded,
                        color: KColor.textSecondary,
                        unit: vm.currentStreak == 1 ? 'day' : 'days',
                        subtitle: vm.currentStreak == 0
                            ? 'Next session starts one'
                            : 'Longest: ${plural(vm.longestStreak, 'day')}',
                      ),
                    ),
                    const SizedBox(height: KSpacing.sm),
                    Expanded(
                      child: _BentoCard(
                        title: 'New bests',
                        value: vm.totalPrs,
                        icon: Icons.emoji_events_rounded,
                        color: KColor.ember,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        _BentoVolume(volumes: volumes),
        const SizedBox(height: KSpacing.sm),
        // Two cards of the same build line up on their own; no intrinsic
        // pass around their numbers.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _BentoCard(
                title: 'Sets logged',
                value: vm.totalSets,
                icon: Icons.playlist_add_check_rounded,
                color: KColor.textSecondary,
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            Expanded(
              child: _BentoCard(
                title: 'Time trained',
                value: vm.totalHours,
                icon: Icons.timer_rounded,
                color: KColor.textSecondary,
                unit: amount(vm.totalHours) == '1' ? 'hour' : 'hours',
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _BentoHero extends StatelessWidget {
  const _BentoHero({
    required this.workouts,
    required this.range,
    required this.averageDuration,
  });

  final int workouts;

  /// "in the last 30 days": the chosen range, said after the count.
  final String range;
  final double averageDuration;

  @override
  Widget build(BuildContext context) {
    final each = averageDuration > 0
        ? '${averageDuration.round()} min a session'
        : null;
    return Semantics(
      container: true,
      label:
          '${plural(workouts, 'workout')} $range${each == null ? '' : ', $each'}',
      excludeSemantics: true,
      child: KCard(
        padding: const EdgeInsets.all(KSpacing.lg),
        borderRadius: KRadius.xl,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              workouts == 1 ? 'Workout' : 'Workouts',
              style: KText.caption.copyWith(color: KColor.textSecondary),
            ),
            const SizedBox(height: KSpacing.md),
            const Spacer(),
            // Solid ink figure: numbers are the hero, never gradient text.
            // It rolls only when the count really changes (a new range),
            // by moving its digits, so the row around it never relays out
            // frame by frame.
            KRollingNumber.int(
              workouts,
              style: KText.numDisplay.copyWith(fontSize: 64, letterSpacing: -2.6),
              alignment: AlignmentDirectional.centerStart,
            ),
            const SizedBox(height: KSpacing.sm),
            Text(
              range,
              style: KText.caption.copyWith(
                fontSize: 13,
                color: KColor.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (each != null) ...[
              const SizedBox(height: 2),
              Text(
                each,
                style: KText.caption.copyWith(
                  fontSize: 13,
                  color: KColor.textSecondary,
                  fontFeatures: _kTabular,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─── Bento Card Stat ──────────────────────────────────────────────────────────

class _BentoCard extends StatelessWidget {
  final String title;
  final num value;
  final IconData icon;
  final Color color;

  /// Said after the number, smaller: "12 hours".
  final String? unit;
  final String? subtitle;

  const _BentoCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    this.unit,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final number = value >= 100 ? thousands(value) : amount(value);
    final valueText = unit == null ? number : '$number $unit';
    return Semantics(
      container: true,
      label: '$title: $valueText${subtitle != null ? ', $subtitle' : ''}',
      excludeSemantics: true,
      child: KCard(
        padding: const EdgeInsets.all(KSpacing.md),
        borderRadius: KRadius.lg,
        boxShadow: const [],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: KText.caption.copyWith(
                      fontSize: 12,
                      color: KColor.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _IconTile(icon: icon, color: color, size: 24),
              ],
            ),
            const SizedBox(height: KSpacing.sm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _NumberAndUnit(number, unit),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: KText.caption.copyWith(
                      fontSize: 11.5,
                      fontFeatures: _kTabular,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A rolling figure with its unit, smaller, on the same baseline.
class _NumberAndUnit extends StatelessWidget {
  const _NumberAndUnit(this.number, this.unit);
  final String number;
  final String? unit;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [
      Flexible(
        child: KRollingNumber(
          number,
          style: KText.numMedium.copyWith(fontSize: 24),
          alignment: AlignmentDirectional.centerStart,
        ),
      ),
      if (unit != null) ...[
        const SizedBox(width: 4),
        Text(
          unit!,
          style: KText.caption.copyWith(
            fontSize: 13,
            color: KColor.textSecondary,
          ),
        ),
      ],
    ],
  );
}

/// Every kilo moved in the range, over one line of what each session moved.
class _BentoVolume extends StatelessWidget {
  const _BentoVolume({required this.volumes});
  final List<double> volumes;

  @override
  Widget build(BuildContext context) {
    final total = thousands(volumes.fold<double>(0, (a, v) => a + v));
    final caption = KText.caption.copyWith(
      fontSize: 12,
      color: KColor.textSecondary,
    );
    return Semantics(
      container: true,
      label: 'Weight moved: $total kg across ${plural(volumes.length, 'session')}',
      excludeSemantics: true,
      child: KCard(
        padding: const EdgeInsets.fromLTRB(
          KSpacing.lg,
          KSpacing.md,
          KSpacing.lg,
          KSpacing.md,
        ),
        borderRadius: KRadius.lg,
        boxShadow: const [],
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              flex: 6,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Weight moved', style: caption),
                  const SizedBox(height: 6),
                  _NumberAndUnit(total, 'kg'),
                ],
              ),
            ),
            if (volumes.length >= 2) ...[
              const SizedBox(width: KSpacing.md),
              Expanded(
                flex: 5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    KSparkline(values: volumes),
                    const SizedBox(height: 2),
                    Text('Each session', style: caption.copyWith(fontSize: 11.5, color: KColor.textMuted)),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─── Highlight Info Row ───────────────────────────────────────────────────────

class _HighlightInfoRow extends StatelessWidget {
  final String mostTrainedMuscle;
  final String mostPerformedExercise;

  const _HighlightInfoRow({
    required this.mostTrainedMuscle,
    required this.mostPerformedExercise,
  });

  @override
  Widget build(BuildContext context) {
    // The model says 'N/A' when the range holds nothing.
    String named(String v) => v == 'N/A' ? 'Nothing yet' : v;
    Widget half(String label, String value, {String? muscle}) =>
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (muscle != null && MuscleThumb.canShow(muscle)) ...[
              MuscleCrop(muscle, size: 40),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: KText.caption.copyWith(
                      fontSize: 11.5,
                      color: KColor.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  // A long exercise name wraps; it is never cut short.
                  Text(
                    value,
                    style: KText.caption.copyWith(
                      fontSize: 13.5,
                      color: KColor.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );

    // The divider is the second half's leading border, so it spans that
    // half without an intrinsic-height pass over the row.
    return KCard(
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: KSpacing.md,
      ),
      borderRadius: KRadius.md,
      boxShadow: const [],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: half(
              'Most trained muscle',
              named(mostTrainedMuscle),
              muscle: mostTrainedMuscle,
            ),
          ),
          const SizedBox(width: KSpacing.md),
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: BorderDirectional(start: BorderSide(color: _hairline)),
              ),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: KSpacing.md),
                child: half(
                  'Most done exercise',
                  named(mostPerformedExercise),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Heatmap ──────────────────────────────────────────────────────────────────

/// Sequential single-hue ramp in ink, level 0 = empty. The empty cell is a
/// faint ink step so the grid reads on both Graphite and Paper.
List<Color> get _kHeatRamp => [
  KColor.fg.withValues(alpha: KColor.isDark ? 0.07 : 0.08),
  KColor.ink.withValues(alpha: KColor.isDark ? 0.28 : 0.24),
  KColor.ink.withValues(alpha: KColor.isDark ? 0.50 : 0.46),
  KColor.ink.withValues(alpha: KColor.isDark ? 0.74 : 0.70),
  KColor.ink,
];

const double _kHeatCell = 11.0;
const double _kHeatPitch = 14.0;

class _HeatmapGrid extends StatefulWidget {
  final WorkoutHistoryViewModel vm;
  final int selectedYear;
  final ValueChanged<int> onYearChanged;

  const _HeatmapGrid({
    required this.vm,
    required this.selectedYear,
    required this.onYearChanged,
  });

  @override
  State<_HeatmapGrid> createState() => _HeatmapGridState();
}

class _HeatmapGridState extends State<_HeatmapGrid> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _jumpToMonth(int month) {
    final days = widget.vm.heatmapDays;
    int dayIdx = days.indexWhere(
      (d) => d.date.month == month && d.date.year == widget.selectedYear,
    );
    if (dayIdx != -1) {
      final colIdx = (dayIdx / 7).floor();
      final offset = (colIdx * _kHeatPitch).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      final d = KMotion.of(context, KMotion.standard);
      if (d == Duration.zero) {
        _scroll.jumpTo(offset);
      } else {
        _scroll.animateTo(offset, duration: d, curve: KMotion.emphasizedCurve);
      }
    }
  }

  int _levelFor(HeatmapDay day) {
    final hasWorkout = day.sessions.isNotEmpty;
    if (!hasWorkout) return 0;
    final refVol = widget.vm.percentileVolume90;
    double relative = 0;
    if (refVol > 0) {
      relative = (day.totalVolume / refVol).clamp(0.0, 1.0);
    }
    if (relative < 0.25) return 1;
    if (relative < 0.50) return 2;
    if (relative < 0.75) return 3;
    return 4;
  }

  @override
  Widget build(BuildContext context) {
    final days = widget.vm.heatmapDays;
    final cols = (days.length / 7).ceil();
    final levels = [for (final d in days) _levelFor(d)];
    final trainedDays = levels.where((l) => l > 0).length;

    final now = DateTime.now();
    final todayIndex = days.indexWhere(
      (d) =>
          d.date.year == now.year &&
          d.date.month == now.month &&
          d.date.day == now.day,
    );

    // Month labels at the column that contains the 1st of each month.
    final monthLabels = <(int, String)>[];
    for (var c = 0; c < cols; c++) {
      for (var r = 0; r < 7; r++) {
        final i = c * 7 + r;
        if (i >= days.length) break;
        if (days[i].date.day == 1) {
          if (monthLabels.isEmpty || c - monthLabels.last.$1 >= 3) {
            monthLabels.add((c, _kMonthsShort[days[i].date.month]));
          }
          break;
        }
      }
    }

    final width = max(cols * _kHeatPitch, 0.0);
    // The months sit over the grid, at any text size.
    final monthRow = max(_kHeatPitch, MediaQuery.textScalerOf(context).scale(12.5));
    final scene = _HeatScene(levels: levels, todayIndex: todayIndex);
    final canGoForward = widget.selectedYear < DateTime.now().year;

    return KCard(
      padding: const EdgeInsets.fromLTRB(
        KSpacing.sm,
        KSpacing.sm,
        KSpacing.md,
        KSpacing.md,
      ),
      borderRadius: KRadius.lg,
      boxShadow: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Previous year',
                icon: Icon(
                  Icons.chevron_left_rounded,
                  color: KColor.textPrimary,
                  size: 22,
                ),
                onPressed: () {
                  KHaptics.select();
                  widget.onYearChanged(widget.selectedYear - 1);
                },
              ),
              // The year rolls in the direction you went.
              KTextMorph(
                '${widget.selectedYear}',
                order: widget.selectedYear,
                style: _num(15),
              ),
              IconButton(
                tooltip: 'Next year',
                icon: Icon(
                  Icons.chevron_right_rounded,
                  color: canGoForward
                      ? KColor.textPrimary
                      : KColor.textDisabled,
                  size: 22,
                ),
                onPressed: !canGoForward
                    ? null
                    : () {
                        KHaptics.select();
                        widget.onYearChanged(widget.selectedYear + 1);
                      },
              ),
              const Spacer(),
              PopupMenuButton<int>(
                icon: Icon(
                  Icons.calendar_month_rounded,
                  color: KColor.textSecondary,
                  size: 20,
                ),
                color: KColor.surface,
                shape: const RoundedRectangleBorder(borderRadius: KRadius.md),
                tooltip: 'Jump to month',
                onSelected: _jumpToMonth,
                itemBuilder: (context) {
                  return List.generate(12, (index) {
                    return PopupMenuItem<int>(
                      value: index + 1,
                      child: Text(
                        _kMonthsShort[index + 1],
                        style: KText.body.copyWith(fontSize: 13),
                      ),
                    );
                  });
                },
              ),
            ],
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.only(left: KSpacing.sm),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: KSpacing.md,
              runSpacing: 6,
              children: [
                KTextMorph(
                  plural(trainedDays, 'training day'),
                  order: widget.selectedYear,
                  style: KText.caption.copyWith(
                    fontSize: 12,
                    color: KColor.textSecondary,
                    fontFeatures: _kTabular,
                  ),
                ),
                ExcludeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Less ',
                        style: KText.caption.copyWith(
                          fontSize: 10.5,
                          color: KColor.textMuted,
                        ),
                      ),
                      for (var l = 0; l <= 4; l++) ...[
                        _HeatmapCellColor(level: l),
                        if (l < 4) const SizedBox(width: 2),
                      ],
                      Text(
                        ' More',
                        style: KText.caption.copyWith(
                          fontSize: 10.5,
                          color: KColor.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Semantics(
            label:
                'Workout heatmap for ${widget.selectedYear}: ${plural(trainedDays, 'training day')}. '
                'Use the Sessions tab calendar for day-by-day detail.',
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Weekday axis labels (Mon, Wed, Fri).
                ExcludeSemantics(
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: KSpacing.sm,
                      right: 6,
                      top: monthRow,
                    ),
                    child: Column(
                      children: [
                        for (final d in const ['M', '', 'W', '', 'F', '', ''])
                          SizedBox(
                            height: _kHeatPitch,
                            child: Text(
                              d,
                              style: KText.caption.copyWith(
                                fontSize: 10,
                                color: KColor.textSecondary,
                                height: 1.2,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: ExcludeSemantics(
                    child: SingleChildScrollView(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      // A new year cross-fades in (quick, eased) instead of
                      // snapping; the year going out takes no taps.
                      child: AnimatedSwitcher(
                        duration: KMotion.of(context, KMotion.quick),
                        switchInCurve: KMotion.easeOut,
                        switchOutCurve: KMotion.accelerate,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: AlignmentDirectional.topStart,
                          children: [...previous, ?current],
                        ),
                        transitionBuilder: (child, anim) => IgnorePointer(
                          ignoring: child.key != ValueKey(widget.selectedYear),
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: SizedBox(
                          key: ValueKey(widget.selectedYear),
                          width: width,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                height: monthRow,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    for (final (c, label) in monthLabels)
                                      Positioned(
                                        left: c * _kHeatPitch,
                                        top: 0,
                                        child: Text(
                                          label,
                                          style: KText.caption.copyWith(
                                            fontSize: 10,
                                            color: KColor.textSecondary,
                                            height: 1.1,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapUp: (details) {
                                  final p = details.localPosition;
                                  final col = (p.dx / _kHeatPitch).floor();
                                  final row = (p.dy / _kHeatPitch).floor();
                                  if (col < 0 || row < 0 || row > 6) return;
                                  final idx = col * 7 + row;
                                  if (idx < 0 || idx >= days.length) return;
                                  _showDayDetails(days[idx]);
                                },
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    size: Size(width, 7 * _kHeatPitch),
                                    painter: _HeatmapPainter(scene),
                                  ),
                                ),
                              ),
                            ],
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
      ),
    );
  }

  void _showDayDetails(HeatmapDay day) {
    KHaptics.select();
    showKSheet(
      context: context,
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          KSpacing.xl,
          0,
          KSpacing.xl,
          MediaQuery.paddingOf(context).bottom + KSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: KDragHandle()),
            const SizedBox(height: KSpacing.sm),
            Semantics(
              header: true,
              child: Text(longDate(day.date), style: KText.h2),
            ),
            const SizedBox(height: KSpacing.xs),
            if (day.sessions.isEmpty) ...[
              Text('Nothing logged this day.', style: KText.body),
              const SizedBox(height: 2),
              Text(
                "Rest days count too. That's when the muscle gets built.",
                style: KText.body.copyWith(color: KColor.textSecondary),
              ),
            ] else ...[
              const SizedBox(height: KSpacing.md),
              // The day is the sheet's title, so its rows don't repeat it.
              // They open the session, like the rows on the Sessions tab.
              HeroMode(
                enabled: false,
                child: Column(
                  children: [
                    for (final s in day.sessions)
                      _SessionTile(
                        session: s,
                        service: WorkoutService.instance,
                        showDate: false,
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

@immutable
class _HeatScene {
  const _HeatScene({required this.levels, required this.todayIndex});
  final List<int> levels;
  final int todayIndex;

  @override
  bool operator ==(Object other) =>
      other is _HeatScene &&
      other.todayIndex == todayIndex &&
      listEquals(other.levels, levels);

  @override
  int get hashCode => Object.hash(todayIndex, Object.hashAll(levels));
}

/// Paints the whole year grid in one pass (lattice geometry: col = i ~/ 7,
/// row = i % 7) instead of hundreds of Container widgets.
class _HeatmapPainter extends CustomPainter {
  _HeatmapPainter(this.scene);
  final _HeatScene scene;

  /// Palette at construction; a theme switch repaints the empty cells.
  final bool dark = KColor.isDark;

  final Paint _cell = Paint()..style = PaintingStyle.fill;
  final Paint _today = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..color = KColor.fg.withValues(alpha: 0.6);

  /// The ramp, resolved once per painter: the [_kHeatRamp] getter builds a
  /// new list each call, which paint() used to do for every one of ~370
  /// cells.
  final List<Color> _ramp = _kHeatRamp;

  static const _radius = Radius.circular(2.5);

  @override
  void paint(Canvas canvas, Size size) {
    final levels = scene.levels;
    final ramp = _ramp;
    for (var i = 0; i < levels.length; i++) {
      final col = i ~/ 7;
      final row = i % 7;
      final rect = Rect.fromLTWH(
        col * _kHeatPitch,
        row * _kHeatPitch,
        _kHeatCell,
        _kHeatCell,
      );
      _cell.color = ramp[levels[i].clamp(0, 4)];
      canvas.drawRRect(RRect.fromRectAndRadius(rect, _radius), _cell);
      if (i == scene.todayIndex) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(1.2), _radius),
          _today,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HeatmapPainter oldDelegate) =>
      oldDelegate.scene != scene || oldDelegate.dark != dark;
}

class _HeatmapCellColor extends StatelessWidget {
  final int level;
  const _HeatmapCellColor({required this.level});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        color: _kHeatRamp[level.clamp(0, 4)],
        borderRadius: const BorderRadius.all(Radius.circular(2)),
      ),
    );
  }
}

// ─── Muscle Analytics & Neglect Card ─────────────────────────────────────────

class _MuscleAnalyticsCard extends StatelessWidget {
  final WorkoutHistoryViewModel vm;
  const _MuscleAnalyticsCard({required this.vm});

  @override
  Widget build(BuildContext context) {
    // List of neglected muscles (> 10 days)
    final neglected = vm.neglectedMuscles
        .where((m) => m.daysSinceLastTrained > 10)
        .toList();

    return KCard(
      padding: const EdgeInsets.all(KSpacing.lg),
      borderRadius: KRadius.xl,
      boxShadow: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Anatomical Body Heatmap
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4.0),
              child: MuscleBodyMap(
                view: BodyView.sideBySide,
                muscleHeatmap: _computeMuscleHeatmap(vm),
                height: 176,
              ),
            ),
          ),
          const SizedBox(height: KSpacing.lg),

          _BalanceBar(share: vm.pushPullRatio, left: 'Push', right: 'Pull'),
          const SizedBox(height: KSpacing.lg),
          _BalanceBar(
            share: vm.upperLowerRatio,
            left: 'Upper body',
            right: 'Lower body',
          ),
          const SizedBox(height: KSpacing.lg),
          Container(height: 1, color: KColor.divider),
          const SizedBox(height: KSpacing.md),
          Text(
            'Due for some attention',
            style: KText.caption.copyWith(
              color: KColor.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: KSpacing.sm),
          if (neglected.isEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.check_rounded,
                    color: KColor.ink,
                    size: 16,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Every key muscle group got work recently. Nicely balanced.',
                    style: KText.caption.copyWith(fontSize: 12.5),
                  ),
                ),
              ],
            )
          else
            Wrap(
              spacing: KSpacing.sm,
              runSpacing: KSpacing.sm,
              children: [
                for (final item in neglected)
                  _Badge(
                    label: item.daysSinceLastTrained == 999
                        ? '${item.muscleGroup}: not yet'
                        : '${item.muscleGroup}: ${plural(item.daysSinceLastTrained, 'day')} ago',
                    color: KColor.danger,
                    icon: Icons.warning_amber_rounded,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Map<String, double> _computeMuscleHeatmap(WorkoutHistoryViewModel vm) {
    final heatmap = <String, double>{};
    final maxVol = vm.muscleVolumes.values.fold(0.0, (m, v) => v > m ? v : m);
    if (maxVol <= 0) return heatmap;

    for (final entry in vm.muscleVolumes.entries) {
      final canonical = entry.key.toLowerCase();
      final intensity = (entry.value / maxVol).clamp(0.1, 1.0);
      heatmap[canonical] = intensity;
    }
    return heatmap;
  }
}

/// How the sets split between two halves of the training: each half's name
/// and share at its own end, one bar between them, and a tick at the middle
/// to read the lean against.
class _BalanceBar extends StatelessWidget {
  const _BalanceBar({
    required this.share,
    required this.left,
    required this.right,
  });

  /// The left half's part of the sets, 0 to 1.
  final double share;
  final String left;
  final String right;

  static const double _bar = 10;
  static const double _tick = 18;

  @override
  Widget build(BuildContext context) {
    final part = share.isFinite ? share.clamp(0.0, 1.0) : 0.5;
    final leftPct = (part * 100).round();
    final rightPct = 100 - leftPct;
    // A sliver of the smaller side always shows.
    final target = part.clamp(0.02, 0.98);

    Widget end(String name, int pct, CrossAxisAlignment side) => Column(
      crossAxisAlignment: side,
      children: [
        Text(
          name,
          textAlign: side == CrossAxisAlignment.end ? TextAlign.end : null,
          style: KText.caption.copyWith(
            fontSize: 13,
            color: KColor.textSecondary,
          ),
        ),
        const SizedBox(height: 1),
        Text('$pct%', style: _num(17)),
      ],
    );

    return Semantics(
      container: true,
      label: '$left $leftPct%, $right $rightPct%',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Flexible(child: end(left, leftPct, CrossAxisAlignment.start)),
              const SizedBox(width: KSpacing.md),
              Flexible(child: end(right, rightPct, CrossAxisAlignment.end)),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: _tick,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  height: _bar,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0.5, end: target),
                    duration: KMotion.of(context, KMotion.slow),
                    curve: KMotion.emphasizedCurve,
                    // Stretched: a coloured box with no child of its own
                    // takes no height from a Row and used to draw nothing.
                    builder: (context, v, _) => Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: (v * 1000).round(),
                          child: DecoratedBox(
                            key: ValueKey('balance-$left'),
                            decoration: BoxDecoration(
                              color: KColor.ink,
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(_bar / 2),
                                right: Radius.circular(2),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Expanded(
                          flex: ((1 - v) * 1000).round(),
                          child: DecoratedBox(
                            key: ValueKey('balance-$right'),
                            decoration: BoxDecoration(
                              color: KColor.ink.withValues(
                                alpha: KColor.isDark ? 0.34 : 0.28,
                              ),
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(2),
                                right: Radius.circular(_bar / 2),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // The middle: a tick proud of the bar, cut out of it so it
                // reads on either half.
                Container(
                  key: const ValueKey('balance-middle'),
                  width: 6,
                  height: _tick,
                  color: KColor.card,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 2,
                    height: _tick,
                    child: ColoredBox(color: KColor.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Achievement marks from the shared icon language (the engine still carries
/// its legacy emoji; the screen never shows them).
IconData _achievementIcon(String title) {
  final s = title.toLowerCase();
  if (s.contains('streak')) return KIcons.calories;
  if (s.contains('record')) return KIcons.record;
  if (s.contains('heavy')) return KIcons.train;
  if (s.contains('century')) return KIcons.target;
  if (s.contains('first')) return KIcons.baseline;
  return KIcons.record;
}

/// "First Workout" -> "First workout". Display only.
String _sentenceCase(String s) {
  if (s.isEmpty) return s;
  return s[0] + s.substring(1).toLowerCase();
}

class _AchievementsList extends StatelessWidget {
  final List<AchievementInfo> achievements;
  const _AchievementsList({required this.achievements});

  // No fixed strip height: the cards grow with the text (at 2x a fixed
  // 132 px strip cut the description and overflowed), wrap instead of
  // ellipsizing, and all take the tallest card's height.
  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in achievements) _card(item),
          ],
        ),
      ),
    );
  }

  Widget _card(AchievementInfo item) {
    final progressRatio = item.targetProgress > 0
        ? (item.currentProgress / item.targetProgress).clamp(0.0, 1.0)
        : 0.0;

    return Padding(
      padding: const EdgeInsets.only(right: KSpacing.sm),
      child: Semantics(
        container: true,
        label:
            '${item.title}, ${item.achieved ? 'unlocked' : 'locked'}. ${item.description}. ${item.progressLabel}',
        excludeSemantics: true,
        child: Container(
          width: 172,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            gradient: KShade.raised(item.achieved ? KColor.cardHigh : KColor.card),
            borderRadius: KRadius.md,
            border: Border.all(
              color: item.achieved
                  ? KColor.ink.withValues(alpha: 0.30)
                  : _hairline,
            ),
            boxShadow: KShadow.card,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 30,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Locked badges fade via the glyph colour (no
                    // Opacity layer per list row).
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: KIcon(
                        _achievementIcon(item.title),
                        size: KIcons.lg,
                        color: item.achieved ? KColor.ink : KColor.textMuted.withValues(alpha: KColor.textMuted.a * 0.3),
                      ),
                    ),
                    if (!item.achieved)
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Icon(
                          Icons.lock_rounded,
                          size: 12,
                          color: KColor.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _sentenceCase(item.title),
                      style: KText.caption.copyWith(
                        fontSize: 12.5,
                        color: item.achieved
                            ? KColor.textPrimary
                            : KColor.textSecondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.description,
                      style: KText.caption.copyWith(
                        fontSize: 11,
                        color: KColor.textSecondary,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: KSpacing.sm),
                    const Spacer(),
                    if (!item.achieved && item.targetProgress > 0) ...[
                      KBar(
                        progress: progressRatio,
                        colors: KGradient.primary,
                        height: 4,
                      ),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      item.progressLabel,
                      style: _num(
                        11,
                        color: item.achieved
                            ? KColor.textPrimary
                            : KColor.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Exercise Trends Directory ────────────────────────────────────────────────

/// Each exercise's recent sessions, worked out once per view model. The
/// model's own trend counts a skipped day as a lift of 0 kg ("-66.7 kg"
/// after one skip), so the screen reads the logged sessions instead.
final _liftsOf = Expando<Map<String, LiftHistory?>>('exerciseLifts');

LiftHistory? _recentLift(WorkoutHistoryViewModel vm, String exerciseId) =>
    (_liftsOf[vm] ??= {}).putIfAbsent(
      exerciseId,
      () => liftHistoryOf(
        WorkoutService.instance.historyFor(exerciseId, limit: 14),
      )?.last(10),
    );

/// How many sessions "recently" means in the directory and the rankings.
const int _kRecentSessions = 3;

class _ExerciseAnalyticsList extends StatelessWidget {
  final WorkoutHistoryViewModel vm;
  const _ExerciseAnalyticsList({required this.vm});

  @override
  Widget build(BuildContext context) {
    // The lifts trained most come first; ties go to the latest.
    final list = [...vm.exerciseAnalytics]
      ..sort((a, b) {
        final bySessions = b.totalSessions.compareTo(a.totalSessions);
        return bySessions != 0
            ? bySessions
            : b.lastPerformed.compareTo(a.lastPerformed);
      });
    // The little line gives its room to the words at large text.
    final roomy = MediaQuery.textScalerOf(context).scale(10) <= 12.5;
    return SliverList.builder(
      itemCount: list.length,
      itemBuilder: (context, i) {
        final item = list[i];
        final lift = _recentLift(vm, item.exercise.id);
        // One session has nothing to compare with yet, so it says nothing.
        final change = lift == null || lift.points.length < 2
            ? null
            : lift.changeText(_kRecentSessions);
        final moved = change != null && change != 'Steady';
        final words = '${item.exercise.muscleGroup}, ${plural(item.totalSessions, 'session')}';

        return Padding(
          padding: const EdgeInsets.only(bottom: KSpacing.sm),
          child: Pressable(
            semanticLabel:
                '${item.exercise.name}, $words'
                '${change == null ? '' : ', ${lift!.measureName.toLowerCase()} ${moved ? '$change over the last $_kRecentSessions sessions' : 'steady'}'}'
                '. Open details',
            borderRadius: KRadius.md,
            scale: 0.98,
            onTap: () => _openExerciseDetails(context, item),
            child: KCard(
              padding: const EdgeInsets.fromLTRB(14, KSpacing.md, 10, KSpacing.md),
              borderRadius: KRadius.md,
              boxShadow: const [],
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.exercise.name,
                          style: KText.h3.copyWith(fontSize: 14.5),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          words,
                          style: KText.caption.copyWith(
                            fontSize: 12.5,
                            color: KColor.textSecondary,
                            fontFeatures: _kTabular,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (roomy && lift != null && lift.points.length > 1) ...[
                    const SizedBox(width: KSpacing.md),
                    SizedBox(
                      width: 60,
                      // Drawn at once: dozens of lines drawing themselves as
                      // the list scrolls would be noise.
                      child: KSparkline(
                        values: [for (final p in lift.points) p.value],
                        height: 32,
                        wash: false,
                        duration: Duration.zero,
                      ),
                    ),
                  ],
                  if (change != null) ...[
                    const SizedBox(width: KSpacing.md),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 58),
                      child: Text(
                        change,
                        textAlign: TextAlign.end,
                        style: _num(
                          13.5,
                          color: moved ? KColor.textPrimary : KColor.textMuted,
                          weight: moved ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 2),
                  ExcludeSemantics(
                    child: Icon(
                      Icons.chevron_right_rounded,
                      color: KColor.textMuted,
                      size: 18,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _openExerciseDetails(BuildContext context, ExerciseAnalyticInfo info) {
    showKSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        // Every session that logged it (a skipped day logged nothing); the
        // chart shows the last ten.
        final logs = WorkoutService.instance
            .historyFor(info.exercise.id, limit: null)
            .where((h) => !h.entry.isSkipped && h.entry.sets.isNotEmpty)
            .toList()
          ..sort((a, b) => a.date.compareTo(b.date));
        final all = liftHistoryOf(logs);
        final lift = all?.last(10);
        final entriesList = [
          for (final h in logs.sublist(max(0, logs.length - 10))) h.entry,
        ];
        final moved = lift != null && lift.points.length > 1
            ? lift.changeText(_kRecentSessions)
            : 'Steady';
        final insights = [
          // The model's trend line counts skipped days; this one doesn't.
          for (final t in info.insights)
            if (!t.contains('e1RM')) t,
          if (lift != null && moved.startsWith('+'))
            '${lift.measureName} is up ${moved.substring(1)} over the last ${min(_kRecentSessions, lift.points.length)} sessions.',
        ];

        return DraggableScrollableSheet(
          initialChildSize: 0.75,
          maxChildSize: 0.95,
          minChildSize: 0.5,
          expand: false,
          builder: (context, scrollCtrl) {
            return Column(
              children: [
                Stack(
                  children: [
                    KSheetHeader(
                      info.exercise.name,
                      subtitle: info.exercise.muscleGroup,
                    ),
                    Positioned(
                      top: 0,
                      right: KSpacing.sm,
                      child: IconButton(
                        tooltip: 'Close',
                        style: IconButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: Icon(
                          Icons.close_rounded,
                          color: KColor.textSecondary,
                          size: 20,
                        ),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: ListView(
                    controller: scrollCtrl,
                    padding: EdgeInsets.fromLTRB(
                      KSpacing.xl,
                      0,
                      KSpacing.xl,
                      MediaQuery.paddingOf(context).bottom + KSpacing.xxxl,
                    ),
                    children: [
                      const SizedBox(height: KSpacing.md),

                      // Best first, then what it adds up to.
                      if (all != null) ...[
                        _DetailStatBox(
                          title: 'Best ${all.measureName.toLowerCase()}',
                          value: all.measure == LiftMeasure.estimatedMax
                              ? '${amount(all.bestPoint.value)} kg'
                              : liftText(all.bestPoint.set),
                          caption:
                              '${liftText(all.bestPoint.set)} on ${dayMonth(all.bestPoint.date)}',
                          emphasis: true,
                        ),
                        const SizedBox(height: KSpacing.sm),
                      ],
                      KEqualHeightRow(
                        gap: KSpacing.sm,
                        children: [
                          _DetailStatBox(
                            title: 'Sessions',
                            value: thousands(info.totalSessions),
                          ),
                          _DetailStatBox(
                            title: 'Sets',
                            value: thousands(info.totalSets),
                          ),
                          if (info.lifetimeVolume > 0)
                            _DetailStatBox(
                              title: 'Moved in all',
                              value: '${thousands(info.lifetimeVolume)} kg',
                            ),
                        ],
                      ),
                      const SizedBox(height: KSpacing.xl),

                      // Insights section
                      if (insights.isNotEmpty) ...[
                        const _SectionHeader('Worth knowing'),
                        for (final (i, insight) in insights.indexed) ...[
                          if (i > 0) const KHairline(),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text(
                              insight,
                              style: KText.body.copyWith(height: 1.45),
                            ),
                          ),
                        ],
                        const SizedBox(height: KSpacing.lg),
                      ],

                      // Interactive Chart
                      _SectionHeader(
                        '${all?.measureName ?? 'Estimated max'} over time',
                      ),
                      if (lift == null || lift.points.length < 2)
                        Text(
                          'One more session and the trend shows up here.',
                          style: KText.body.copyWith(
                            color: KColor.textSecondary,
                          ),
                        )
                      else
                        _InteractiveLineChart(lift: lift, entries: entriesList),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _DetailStatBox extends StatelessWidget {
  final String title;
  final String value;
  final String? caption;
  final bool emphasis;
  const _DetailStatBox({
    required this.title,
    required this.value,
    this.caption,
    this.emphasis = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(KSpacing.md),
      decoration: BoxDecoration(
        gradient: KShade.raised(emphasis ? KColor.cardHigh : KColor.card),
        borderRadius: KRadius.md,
        border: Border.all(
          color: emphasis ? KColor.ink.withValues(alpha: 0.30) : _hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            title,
            style: KText.caption.copyWith(
              fontSize: 12,
              color: KColor.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: emphasis ? KText.numMedium.copyWith(fontSize: 28) : _num(16),
          ),
          if (caption != null) ...[
            const SizedBox(height: 4),
            Text(
              caption!,
              style: KText.caption.copyWith(
                fontSize: 13,
                color: KColor.textSecondary,
                fontFeatures: _kTabular,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Custom Interactive Line Chart ───────────────────────────────────────────

class _InteractiveLineChart extends StatefulWidget {
  /// The sessions on the chart, oldest first, and the entry behind each.
  final LiftHistory lift;
  final List<ExerciseEntry> entries;
  const _InteractiveLineChart({required this.lift, required this.entries});

  @override
  State<_InteractiveLineChart> createState() => _InteractiveLineChartState();
}

class _InteractiveLineChartState extends State<_InteractiveLineChart>
    with SingleTickerProviderStateMixin {
  int? _selectedIndex;
  late final AnimationController _reveal;
  bool _revealStarted = false;

  static const double _plotHeight = 150;
  static const double _axisWidth = 36;

  @override
  void initState() {
    super.initState();
    _reveal = AnimationController(vsync: this, duration: KMotion.slow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_revealStarted) return;
    _revealStarted = true;
    final d = KMotion.of(context, KMotion.slow);
    if (d == Duration.zero) {
      _reveal.value = 1;
    } else {
      _reveal.duration = d;
      _reveal.forward();
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  /// 1 swapped in, 2 added that day, 3 a new best, 0 an ordinary session.
  List<int> get _markers => [
    for (final (i, e) in widget.entries.indexed)
      if (widget.lift.records.contains(i))
        3
      else if (e.isSubstitution)
        1
      else if (e.isTemporaryAddition)
        2
      else
        0,
  ];

  @override
  Widget build(BuildContext context) {
    final lift = widget.lift;
    final points = lift.points;
    final values = [for (final p in points) p.value];
    final markers = _markers;
    final hasSubs = markers.contains(1);
    final hasAdded = markers.contains(2);
    final hasBests = markers.contains(3);

    final hi = values.reduce(max);
    final lo = values.reduce(min);
    final decimals = (hi - lo) < 10 ? 1 : 0;
    final scene = _LineScene(
      values: values,
      markers: markers,
      selectedIndex: _selectedIndex,
      hairline: 1.0 / MediaQuery.devicePixelRatioOf(context),
    );
    final sel = _selectedIndex;
    final axisStyle = _num(
      10.5,
      color: KColor.textSecondary,
      weight: FontWeight.w600,
    );

    return KCard(
      padding: const EdgeInsets.fromLTRB(
        KSpacing.md,
        14,
        KSpacing.lg,
        KSpacing.md,
      ),
      borderRadius: KRadius.lg,
      boxShadow: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Scrub tooltip / hint
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 34),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: (sel != null && sel < values.length)
                  ? Semantics(
                      liveRegion: true,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          gradient: KShade.raised(KColor.cardHigh),
                          borderRadius: KRadius.sm,
                          border: Border.all(color: _hairline),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${dayMonth(points[sel].date)}: ${lift.valueText(points[sel])}',
                              style: _num(13),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'From ${liftText(points[sel].set)}',
                              style: KText.caption.copyWith(
                                fontFeatures: _kTabular,
                              ),
                            ),
                            if (markers[sel] == 1) ...[
                              const SizedBox(height: 2),
                              const _MarkerLabel(kind: 1, text: 'Swapped in'),
                            ],
                            if (markers[sel] == 2) ...[
                              const SizedBox(height: 2),
                              const _MarkerLabel(kind: 2, text: 'Added that day'),
                            ],
                            if (markers[sel] == 3) ...[
                              const SizedBox(height: 2),
                              const _MarkerLabel(kind: 3, text: 'New best'),
                            ],
                          ],
                        ),
                      ),
                    )
                  : Text(
                      'Touch and drag to inspect each session',
                      style: KText.caption.copyWith(
                        fontSize: 12,
                        color: KColor.textSecondary,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: KSpacing.sm),
          SizedBox(
            height: _plotHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Y axis (kg) labels at the three hairline levels.
                SizedBox(
                  width: _axisWidth,
                  child: ExcludeSemantics(
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (final (y, v) in _LineGeometry.axisLevels(
                          _plotHeight,
                          hi,
                          lo,
                        ))
                          Positioned(
                            right: 6,
                            top: y - 7,
                            child: Text(
                              v.toStringAsFixed(decimals),
                              style: axisStyle,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final geo = _LineGeometry(
                        box.maxWidth,
                        _plotHeight,
                        values.length,
                      );
                      // Touch shows a session; a sideways drag scrubs. Only a
                      // horizontal drag is claimed (past the usual touch
                      // slop), so a vertical swipe still scrolls the sheet,
                      // and lifting the finger, or losing the gesture to the
                      // scroll, always clears the readout.
                      return Semantics(
                        label:
                            '${lift.measureName} chart: ${lift.valueText(points.first)} on '
                            '${dayMonth(points.first.date)} to ${lift.valueText(points.last)} on '
                            '${dayMonth(points.last.date)}, ${plural(values.length, 'session')}',
                        child: ExcludeSemantics(
                          child: Listener(
                            onPointerDown: (_) => _tickX = null,
                            onPointerUp: (_) => _release(),
                            onPointerCancel: (_) => _release(),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: (d) => _scrub(geo, d.localPosition.dx),
                              onTapCancel: () => scheduleMicrotask(() {
                                // A drag that just won keeps the readout.
                                if (!_dragging) _release();
                              }),
                              onHorizontalDragStart: (d) {
                                _dragging = true;
                                _scrub(geo, d.localPosition.dx);
                              },
                              onHorizontalDragUpdate: (d) =>
                                  _scrub(geo, d.localPosition.dx),
                              onHorizontalDragEnd: (_) => _release(),
                              onHorizontalDragCancel: _release,
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  size: Size(box.maxWidth, _plotHeight),
                                  isComplex: true,
                                  painter: _LineChartPainter(
                                    scene: scene,
                                    reveal: _reveal,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // X axis (date) labels.
          Padding(
            padding: const EdgeInsets.only(left: _axisWidth),
            child: ExcludeSemantics(
              child: Row(
                children: [
                  Text(dayMonth(points.first.date), style: axisStyle),
                  Expanded(
                    child: Text(
                      switch (lift.measure) {
                        LiftMeasure.estimatedMax => 'kg',
                        LiftMeasure.reps => 'reps',
                        LiftMeasure.time => 'seconds',
                        LiftMeasure.distance => 'metres',
                      },
                      textAlign: TextAlign.center,
                      style: KText.caption.copyWith(
                        fontSize: 10.5,
                        color: KColor.textMuted,
                      ),
                    ),
                  ),
                  Text(dayMonth(points.last.date), style: axisStyle),
                ],
              ),
            ),
          ),
          if (hasSubs || hasAdded || hasBests) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: KSpacing.md,
              runSpacing: 4,
              children: [
                if (hasBests) const _MarkerLabel(kind: 3, text: 'New best'),
                if (hasSubs) const _MarkerLabel(kind: 1, text: 'Swapped in'),
                if (hasAdded)
                  const _MarkerLabel(kind: 2, text: 'Added that day'),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Scrub haptics: one tick when the finger lands on a session, then one
  // only when the selection has travelled at least 12 px from the last
  // tick, so a dense chart never turns a drag into a buzz.
  static const double _tickSpacing = 12;
  double? _tickX;
  bool _dragging = false;

  void _scrub(_LineGeometry geo, double dx) {
    final idx = geo.indexAt(dx);
    if (idx == null) return;
    final x = geo.xFor(idx);
    final last = _tickX;
    if (last == null || (idx != _selectedIndex && (x - last).abs() >= _tickSpacing)) {
      KHaptics.select();
      _tickX = x;
    }
    if (idx != _selectedIndex) setState(() => _selectedIndex = idx);
  }

  void _release() {
    _dragging = false;
    _tickX = null;
    if (_selectedIndex != null && mounted) setState(() => _selectedIndex = null);
  }

}

/// Legend / tooltip marker: shape + colour + word (swapped in = diamond,
/// added that day = square, new best = ember dot).
class _MarkerLabel extends StatelessWidget {
  const _MarkerLabel({required this.kind, required this.text});
  final int kind;
  final String text;

  @override
  Widget build(BuildContext context) {
    final color = switch (kind) {
      1 => KColor.blue,
      3 => KColor.ember,
      _ => KColor.textSecondary,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Transform.rotate(
            angle: kind == 1 ? 0.785398 : 0,
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.all(Radius.circular(kind == 3 ? 4 : 1.5)),
              ),
            ),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          text,
          style: KText.caption.copyWith(
            fontSize: 12,
            color: KColor.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// The single index ↔ pixel mapping shared by painter and touch handler.
@immutable
class _LineGeometry {
  const _LineGeometry(this.width, this.height, this.count);
  final double width;
  final double height;
  final int count;

  static const double insetX = 8;
  static const double padY = 12;

  double get _step => count <= 1 ? 0 : (width - 2 * insetX) / (count - 1);

  double xFor(int i) => count <= 1 ? width / 2 : insetX + i * _step;

  double yFor(double v, double hi, double lo) {
    if (hi == lo) return height / 2;
    return height - padY - ((v - lo) / (hi - lo)) * (height - 2 * padY);
  }

  int? indexAt(double dx) {
    if (count <= 0 || width <= 0) return null;
    if (count == 1) return 0;
    return ((dx - insetX) / _step).round().clamp(0, count - 1);
  }

  /// Gridline y positions with their axis values (top, middle, bottom).
  static List<(double, double)> axisLevels(
    double height,
    double hi,
    double lo,
  ) {
    if (hi == lo) return [(height / 2, hi)];
    return [(padY, hi), (height / 2, (hi + lo) / 2), (height - padY, lo)];
  }
}

@immutable
class _LineScene {
  const _LineScene({
    required this.values,
    required this.markers,
    required this.selectedIndex,
    required this.hairline,
  });

  final List<double> values;
  final List<int> markers;
  final int? selectedIndex;
  final double hairline;

  @override
  bool operator ==(Object other) =>
      other is _LineScene &&
      other.selectedIndex == selectedIndex &&
      other.hairline == hairline &&
      listEquals(other.values, values) &&
      listEquals(other.markers, markers);

  @override
  int get hashCode => Object.hash(
    selectedIndex,
    hairline,
    Object.hashAll(values),
    Object.hashAll(markers),
  );
}

class _LineChartPainter extends _RevealSeriesPainter {
  _LineChartPainter({required this.scene, required Animation<double> reveal})
    : super(reveal);

  final _LineScene scene;

  final Paint _grid = Paint()..style = PaintingStyle.stroke;
  final Paint _dotFill = Paint()..style = PaintingStyle.fill;
  final Paint _dotStroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.6;
  final Paint _cross = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  final Path _shape = Path();
  List<double> _gridYs = const [];

  @override
  List<Offset> computeOffsets(Size size) {
    final v = scene.values;
    if (v.isEmpty) return const [];
    final hi = v.reduce(max);
    final lo = v.reduce(min);
    _gridYs = [
      for (final (y, _) in _LineGeometry.axisLevels(size.height, hi, lo)) y,
    ];
    final geo = _LineGeometry(size.width, size.height, v.length);
    return [
      for (var i = 0; i < v.length; i++)
        Offset(geo.xFor(i), geo.yFor(v[i], hi, lo)),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (scene.values.isEmpty || size.isEmpty) return;
    ensureLayout(size);

    // Hairline grid at the labelled axis levels.
    _grid
      ..strokeWidth = scene.hairline
      ..color = _gridline;
    for (final y in _gridYs) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), _grid);
    }

    final tip = offsets.length > 1 ? paintSeries(canvas, size) : size.width;

    final sel = scene.selectedIndex;
    if (sel != null && sel < offsets.length && revealDone) {
      _cross.color = KColor.fg.withValues(alpha: dark ? 0.22 : 0.26);
      canvas.drawLine(
        Offset(offsets[sel].dx, 0),
        Offset(offsets[sel].dx, size.height),
        _cross,
      );
    }

    for (var i = 0; i < offsets.length; i++) {
      final pt = offsets[i];
      if (pt.dx > tip + 0.5) break;
      final isSelected = sel == i;
      final kind = i < scene.markers.length ? scene.markers[i] : 0;
      final color = switch (kind) {
        1 => KColor.blue,
        2 => KColor.textSecondary,
        3 => KColor.ember,
        _ => KColor.ink,
      };
      final r = isSelected ? 5.5 : 3.8;

      if (isSelected) {
        _dotFill.color = KColor.ink.withValues(alpha: dark ? 0.18 : 0.12);
        canvas.drawCircle(pt, 11, _dotFill);
      }
      _dotFill.color = KColor.card;
      _dotStroke.color = isSelected ? KColor.textPrimary : color;

      if (kind == 3) {
        // A new best: a solid ember point, ringed off the line.
        canvas.drawCircle(pt, r + 2, _dotFill);
        _dotFill.color = color;
        canvas.drawCircle(pt, r, _dotFill);
      } else if (kind == 0) {
        canvas.drawCircle(pt, r, _dotFill);
        canvas.drawCircle(pt, r, _dotStroke);
      } else {
        // Diamond (substituted) or square (manually added) — shape, not only hue.
        _shape.reset();
        if (kind == 1) {
          _shape
            ..moveTo(pt.dx, pt.dy - r - 1)
            ..lineTo(pt.dx + r + 1, pt.dy)
            ..lineTo(pt.dx, pt.dy + r + 1)
            ..lineTo(pt.dx - r - 1, pt.dy)
            ..close();
        } else {
          _shape.addRect(Rect.fromCircle(center: pt, radius: r));
        }
        canvas.drawPath(_shape, _dotFill);
        canvas.drawPath(_shape, _dotStroke);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) =>
      oldDelegate.scene != scene || oldDelegate.dark != dark;
}

// ─── Calendar Strip (month view) ──────────────────────────────────────────────

class _CalendarStrip extends StatefulWidget {
  final List<WorkoutSession> sessions;
  final DateTime? selectedDate;
  final ValueChanged<DateTime> onDateSelected;

  const _CalendarStrip({
    required this.sessions,
    required this.selectedDate,
    required this.onDateSelected,
  });

  @override
  State<_CalendarStrip> createState() => _CalendarStripState();
}

class _CalendarStripState extends State<_CalendarStrip> {
  late DateTime _displayMonth;
  late Set<String> _sessionDates;

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _displayMonth = DateTime.now();
    _rebuildIndex();
  }

  @override
  void didUpdateWidget(_CalendarStrip old) {
    super.didUpdateWidget(old);
    if (old.sessions.length != widget.sessions.length) _rebuildIndex();
  }

  void _rebuildIndex() {
    _sessionDates = widget.sessions.map((s) => _dateKey(s.date)).toSet();
  }

  bool _hasSession(DateTime d) => _sessionDates.contains(_dateKey(d));

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final firstDay = DateTime(_displayMonth.year, _displayMonth.month, 1);
    // Pad so grid starts on Monday
    final startOffset = (firstDay.weekday - 1) % 7;
    final daysInMonth = DateTime(
      _displayMonth.year,
      _displayMonth.month + 1,
      0,
    ).day;
    final totalCells = startOffset + daysInMonth;
    final rows = (totalCells / 7).ceil();
    var trainedThisMonth = 0;
    for (var d = 1; d <= daysInMonth; d++) {
      if (_hasSession(DateTime(_displayMonth.year, _displayMonth.month, d))) {
        trainedThisMonth++;
      }
    }
    final monthOrder = _displayMonth.year * 12 + _displayMonth.month;
    // Paging stops at this month, or at the latest session if an edit put one
    // ahead of today (newest first).
    final latest = widget.sessions.isEmpty ? now : widget.sessions.first.date;
    final canGoForward =
        monthOrder < max(now.year * 12 + now.month, latest.year * 12 + latest.month);

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        KSpacing.lg,
        KSpacing.md,
        KSpacing.lg,
        KSpacing.sm,
      ),
      child: KCard(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, KSpacing.md),
        borderRadius: KRadius.xl,
        boxShadow: const [],
        // A month with five rows or six: the card eases to its new height.
        child: KEaseSize(
          alignment: Alignment.topCenter,
          child: Column(
            children: [
              // Month navigation
              Row(
                children: [
                  IconButton(
                    tooltip: 'Previous month',
                    icon: Icon(
                      Icons.chevron_left_rounded,
                      color: KColor.textSecondary,
                    ),
                    onPressed: () {
                      KHaptics.select();
                      setState(
                        () => _displayMonth = DateTime(
                          _displayMonth.year,
                          _displayMonth.month - 1,
                        ),
                      );
                    },
                  ),
                  // The month and its count roll the way you paged.
                  Expanded(
                    child: Column(
                      children: [
                        KTextMorph(
                          '${_kMonthsShort[_displayMonth.month]} ${_displayMonth.year}',
                          order: monthOrder,
                          style: KText.h3.copyWith(fontFeatures: _kTabular),
                        ),
                        KTextMorph(
                          '$trainedThisMonth training ${trainedThisMonth == 1 ? 'day' : 'days'}',
                          order: monthOrder,
                          style: KText.caption.copyWith(
                            fontSize: 12,
                            color: KColor.textSecondary,
                            fontFeatures: _kTabular,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next month',
                    icon: Icon(
                      Icons.chevron_right_rounded,
                      color: canGoForward
                          ? KColor.textSecondary
                          : KColor.textDisabled,
                    ),
                    onPressed: !canGoForward
                        ? null
                        : () {
                            KHaptics.select();
                            setState(
                              () => _displayMonth = DateTime(
                                _displayMonth.year,
                                _displayMonth.month + 1,
                              ),
                            );
                          },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Day headers
              ExcludeSemantics(
                child: Row(
                  children: const ['M', 'T', 'W', 'T', 'F', 'S', 'S']
                      .map(
                        (d) => Expanded(
                          child: Center(
                            child: Text(
                              d,
                              style: KText.label.copyWith(
                                fontSize: 11,
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
              const SizedBox(height: 4),
              // Grid: a new month cross-fades in (quick) instead of snapping;
              // the month going out takes no taps.
              AnimatedSwitcher(
                duration: KMotion.of(context, KMotion.quick),
                switchInCurve: KMotion.easeOut,
                switchOutCurve: KMotion.accelerate,
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.topCenter,
                  children: [...previous, ?current],
                ),
                transitionBuilder: (child, anim) => IgnorePointer(
                  ignoring: child.key != ValueKey(monthOrder),
                  child: FadeTransition(opacity: anim, child: child),
                ),
                child: Column(
                  key: ValueKey(monthOrder),
                  children: [
                    for (int row = 0; row < rows; row++)
                      Row(
                        children: List.generate(7, (col) {
                          final cell = row * 7 + col;
                          if (cell < startOffset || cell >= startOffset + daysInMonth) {
                            return const Expanded(child: SizedBox(height: 48));
                          }
                          final day = cell - startOffset + 1;
                          final date = DateTime(
                            _displayMonth.year,
                            _displayMonth.month,
                            day,
                          );
                          final trained = _hasSession(date);
                          final isToday = _dateKey(date) == _dateKey(now);
                          final isSelected =
                              widget.selectedDate != null &&
                              _dateKey(date) == _dateKey(widget.selectedDate!);
        
                          final VoidCallback? pick = trained
                              ? () {
                                  KHaptics.select();
                                  widget.onDateSelected(date);
                                }
                              : null;
                          return Expanded(
                            child: Semantics(
                              button: trained,
                              selected: isSelected,
                              label:
                                  '$day ${_kMonthsShort[_displayMonth.month]}'
                                  '${trained ? ', workout logged' : ''}${isToday ? ', today' : ''}',
                              // excludeSemantics drops the detector's tap, so a
                              // screen reader gets it back here.
                              onTap: pick,
                              excludeSemantics: true,
                              // The whole 48 dp cell takes the tap; the visible day
                              // sits inside it.
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: pick,
                                child: SizedBox(
                                  height: 48,
                                  // An even circle: as wide as the cell
                                  // allows, up to 40 dp. (It used to take its
                                  // width from the digits inside it: a
                                  // centred box is only as wide as its child.)
                                  child: Center(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 1),
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 40, maxHeight: 40),
                                        child: AspectRatio(
                                          aspectRatio: 1,
                                          child: AnimatedContainer(
                                            duration: KMotion.of(context, KMotion.quick),
                                            curve: KMotion.easeOut,
                                            alignment: Alignment.center,
                                            // Selected = ink; trained = an ink
                                            // tint and a bold day; today = a
                                            // hairline ring.
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: isSelected
                                                  ? KColor.ink
                                                  : KColor.ink.withValues(
                                                      alpha: trained
                                                          ? (KColor.isDark ? 0.16 : 0.12)
                                                          : 0,
                                                    ),
                                              border: isToday && !isSelected
                                                  ? Border.all(
                                                      color: KColor.fg.withValues(alpha: 0.45),
                                                    )
                                                  : null,
                                            ),
                                            child: Text(
                                              '$day',
                                              style: _num(
                                                13,
                                                color: isSelected
                                                    ? KColor.onInk
                                                    : trained
                                                    ? KColor.textPrimary
                                                    : KColor.textMuted,
                                                weight: trained
                                                    ? FontWeight.w700
                                                    : FontWeight.w400,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Sessions Tab ─────────────────────────────────────────────────────────────

class _SessionsTab extends StatefulWidget {
  final WorkoutHistoryViewModel vm;
  final WorkoutService service;

  const _SessionsTab({required this.vm, required this.service});

  @override
  State<_SessionsTab> createState() => _SessionsTabState();
}

class _SessionsTabState extends State<_SessionsTab>
    with SingleTickerProviderStateMixin {
  DateTime? _selectedDate;
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();

  /// Picking or clearing a calendar day swaps the list: the new results fade
  /// in (quick) instead of snapping. Typing in search updates in place.
  late final AnimationController _listFade = AnimationController(
    vsync: this,
    value: 1,
  );

  void _fadeInResults() {
    final d = KMotion.of(context, KMotion.quick);
    if (d == Duration.zero) {
      _listFade.value = 1;
      return;
    }
    _listFade
      ..duration = d
      ..forward(from: 0);
  }

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _weekdayName(int weekday) => const [
    '',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ][weekday];

  @override
  void dispose() {
    _searchCtrl.dispose();
    _listFade.dispose();
    super.dispose();
  }

  /// Splits the "Older" bucket into calendar weeks (Monday start) so the
  /// timeline reads week by week. Other groups keep their existing labels.
  static List<(String, List<WorkoutSession>)> _weekBuckets(
    List<String> orderedKeys,
    Map<String, List<WorkoutSession>> groups,
  ) {
    final now = DateTime.now();
    final out = <(String, List<WorkoutSession>)>[];
    for (final key in orderedKeys) {
      final sessions = groups[key]!;
      if (key != 'Older') {
        out.add((key, sessions));
        continue;
      }
      final byWeek = <String, List<WorkoutSession>>{};
      final titles = <String, String>{};
      for (final s in sessions) {
        final day = DateTime(s.date.year, s.date.month, s.date.day);
        final monday = day.subtract(Duration(days: day.weekday - 1));
        final k = _dateKey(monday);
        byWeek.putIfAbsent(k, () => []).add(s);
        titles[k] =
            'Week of ${monday.day} ${_kMonthsShort[monday.month]}'
            '${monday.year != now.year ? ' ${monday.year}' : ''}';
      }
      byWeek.forEach((k, list) => out.add((titles[k]!, list)));
    }
    return out;
  }

  void _clearAll() {
    setState(() {
      _searchQuery = '';
      _selectedDate = null;
      _searchCtrl.clear();
    });
    _fadeInResults();
  }

  // Filtered buckets, memoised on what they depend on: the calendar tap,
  // focus changes and parent rebuilds no longer re-filter and re-bucket the
  // whole history; a keystroke filters once.
  Object? _bucketsKey;
  List<(String, List<WorkoutSession>)> _bucketsCache = const [];

  List<(String, List<WorkoutSession>)> _filteredBuckets() {
    final query = _searchQuery.trim().toLowerCase();
    final key = (widget.vm, widget.service.split.name, query, _selectedDate == null ? null : _dateKey(_selectedDate!));
    if (key == _bucketsKey) return _bucketsCache;
    final filteredGroups = <String, List<WorkoutSession>>{};

    widget.vm.chronologicalGroups.forEach((groupName, sessions) {
      final filteredList = sessions.where((s) {
        // Date filter
        if (_selectedDate != null) {
          if (_dateKey(s.date) != _dateKey(_selectedDate!)) return false;
        }
        // Query filter
        if (query.isEmpty) return true;
        if (s.splitDayName.toLowerCase().contains(query)) return true;
        if (s.entries.any(
          (e) => e.exercise.name.toLowerCase().contains(query),
        )) {
          return true;
        }
        if (widget.service.split.name.toLowerCase().contains(query)) {
          return true;
        }
        final wdName = _weekdayName(s.date.weekday).toLowerCase();
        if (wdName.contains(query)) return true;
        if (s.notes?.toLowerCase().contains(query) ?? false) return true;
        return false;
      }).toList();

      if (filteredList.isNotEmpty) {
        filteredGroups[groupName] = filteredList;
      }
    });

    final orderedKeys = [
      'Today',
      'Yesterday',
      'This Week',
      'Last Week',
      'Older',
    ].where((k) => filteredGroups.containsKey(k)).toList();
    _bucketsKey = key;
    return _bucketsCache = _weekBuckets(orderedKeys, filteredGroups);
  }

  @override
  Widget build(BuildContext context) {
    final buckets = _filteredBuckets();
    final bottom = MediaQuery.paddingOf(context).bottom + 48;

    return CustomScrollView(
      slivers: [
        // Calendar mini-strip
        SliverToBoxAdapter(
          child: _CalendarStrip(
            sessions: widget.vm.allSessions,
            selectedDate: _selectedDate,
            onDateSelected: (date) {
              setState(() {
                _selectedDate =
                    _selectedDate != null &&
                        _dateKey(_selectedDate!) == _dateKey(date)
                    ? null
                    : date;
              });
              _fadeInResults();
            },
          ),
        ),
        // Search bar
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: KSpacing.lg,
              vertical: KSpacing.sm,
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (val) {
                setState(() {
                  _searchQuery = val;
                });
              },
              style: KText.body.copyWith(fontSize: 14),
              cursorColor: KColor.ink,
              decoration: InputDecoration(
                hintText: 'Search lifts, days or notes',
                hintStyle: KText.body.copyWith(
                  fontSize: 14,
                  color: KColor.textMuted,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: KColor.textMuted,
                  size: 20,
                ),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        icon: Icon(
                          Icons.clear_rounded,
                          color: KColor.textMuted,
                          size: 18,
                        ),
                        onPressed: () {
                          setState(() {
                            _searchQuery = '';
                            _searchCtrl.clear();
                          });
                        },
                      )
                    : null,
                filled: true,
                fillColor: KColor.isDark
                    ? KColor.fg.withValues(alpha: 0.05)
                    : KColor.card,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: KRadius.pill,
                  borderSide: BorderSide(color: _hairline),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: KRadius.pill,
                  borderSide: BorderSide(color: _hairline),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: KRadius.pill,
                  borderSide: BorderSide(color: KColor.ink, width: 1.4),
                ),
              ),
            ),
          ),
        ),
        if (widget.vm.allSessions.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _EmptyHistoryPlaceholder(
                title: 'Nothing logged yet',
                subtitle:
                    'Your sessions land here once you save one. The first one sets the tone.',
                ctaText: 'Back to Train',
              ),
            ),
          )
        else if (buckets.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: FadeTransition(
              opacity: _listFade,
              child: KEmptyState(
                type: KEmptyStateType.general,
                title: 'No matches',
                message: 'Try a different search, or clear the date you picked.',
                actionLabel: 'Clear filters',
                onAction: _clearAll,
              ),
            ),
          )
        else
          // One group per week: its header pins under the app bar while
          // the week's sessions scroll beneath it, then leaves with them.
          for (final (title, sessions) in buckets)
            SliverFadeTransition(
              key: ValueKey('week-$title'),
              opacity: _listFade,
              sliver: SliverMainAxisGroup(
                slivers: [
                  PinnedHeaderSliver(
                    child: _SessionGroupHeader(title: title, sessions: sessions),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(KSpacing.lg, 0, KSpacing.lg, 4),
                    sliver: SliverList.builder(
                      itemCount: sessions.length,
                      itemBuilder: (context, i) => _SessionTile(
                        session: sessions[i],
                        service: widget.service,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        SliverPadding(padding: EdgeInsets.only(bottom: bottom)),
      ],
    );
  }
}

// ─── Session Group Header (one week on the timeline) ──────────────────────────
// Pinned while its week scrolls by (PinnedHeaderSliver), so it sits on the
// page colour: the sessions pass beneath it, never through it.

class _SessionGroupHeader extends StatelessWidget {
  final String title;
  final List<WorkoutSession> sessions;

  const _SessionGroupHeader({required this.title, required this.sessions});

  @override
  Widget build(BuildContext context) {
    final moved = sessions.fold<double>(0, (a, w) => a + w.totalVolume);
    return ColoredBox(
      color: KColor.bg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.xl, KSpacing.lg, 2),
        // Sentence case: 'This Week' to 'This week'; 'Week of ...' already
        // reads correctly. One session's own row says its numbers.
        child: _SectionHeader(
          title.replaceAll(' Week', ' week'),
          caption: sessions.length < 2
              ? null
              : '${plural(sessions.length, 'session')}'
                    '${moved > 0 ? ', ${thousands(moved)} kg' : ''}',
        ),
      ),
    );
  }
}

// ─── Session Tile ─────────────────────────────────────────────────────────────
// One session: its date (once), what the day was, what it added up to, the
// muscles it worked and its best lift.

class _SessionTile extends StatelessWidget {
  final WorkoutSession session;
  final WorkoutService service;

  /// Off where the date is already the heading (the heatmap's day sheet).
  final bool showDate;

  const _SessionTile({
    required this.session,
    required this.service,
    this.showDate = true,
  });

  @override
  Widget build(BuildContext context) {
    final head = headlineOf(session);
    final minutes = session.durationMinutes;
    final facts = [
      '${thousands(head.value)} ${head.unit}',
      if (!head.unit.startsWith('set')) plural(session.totalSets, 'set'),
      if (minutes != null) '$minutes min',
    ];
    final (bests: bests, top: top) = _read();
    final name = session.splitDayName.trim().isEmpty
        ? 'Workout'
        : session.splitDayName;
    final muscles = MuscleCrop.distinct([
      for (final m in musclesOf(session)) m.muscle,
    ]);
    // The muscles it worked most; the session's page has them all. Large
    // text needs the room they take.
    final roomy = MediaQuery.textScalerOf(context).scale(10) <= 12.5;
    final shown = !roomy
        ? 0
        : MediaQuery.sizeOf(context).width < 390
        ? 2
        : 3;
    final partial = session.status != WorkoutStatus.completed;

    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.sm),
      child: Pressable(
        semanticLabel: '${[
          name,
          longDate(session.date),
          if (partial) 'partial',
          ...facts,
          if (top != null) 'top lift ${top.name}, ${liftText(top.set)}',
          if (bests > 0) plural(bests, 'new best'),
        ].join(', ')}. Open session',
        borderRadius: KRadius.lg,
        scale: 0.98,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                SessionDetailPage(session: session, service: service),
          ),
        ),
        child: KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, 14, KSpacing.lg, 14),
          borderRadius: KRadius.lg,
          boxShadow: const [],
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showDate) ...[
                // The date, once. It flies into the date line of the
                // session's own page (SessionHero), and back.
                SessionHero(
                  sessionId: session.id,
                  child: _DateBlock(session.date),
                ),
                const SizedBox(width: KSpacing.lg),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: KSpacing.sm,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(name, style: KText.h3.copyWith(fontSize: 17, height: 1.25)),
                                  if (partial) _StatusBadge(session.status),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 10,
                                runSpacing: 2,
                                children: [
                                  for (final (i, f) in facts.indexed)
                                    Text(
                                      f,
                                      style: _num(
                                        13.5,
                                        color: i == 0
                                            ? KColor.textPrimary
                                            : KColor.textSecondary,
                                        weight: i == 0
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                      ).copyWith(height: 1.35),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        for (final (i, m) in muscles.take(shown).indexed)
                          Padding(
                            padding: EdgeInsets.only(left: i == 0 ? KSpacing.sm : 4),
                            child: MuscleCrop(m, size: 34, radius: KRadius.xs),
                          ),
                      ],
                    ),
                    if (top != null) ...[
                      const SizedBox(height: 5),
                      // The set stays in one piece when the line wraps.
                      Text(
                        unbroken('${top.name}, ${liftText(top.set)}'),
                        style: KText.caption.copyWith(
                          fontSize: 13,
                          color: KColor.textSecondary,
                          fontFeatures: _kTabular,
                        ),
                      ),
                    ],
                    if (bests > 0) ...[
                      const SizedBox(height: 7),
                      _BestsLabel(bests),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Bests per session, valid while the workout history is unchanged.
  /// Finding them walks the whole history for every exercise in the session,
  /// so it must not rerun every time a tile scrolls back into view.
  static final _cache = Expando<(DateTime, _TileFacts)>('sessionTile');

  _TileFacts _read() {
    final stamp = service.lastWorkoutsChangedAt;
    final cached = _cache[session];
    if (cached != null && cached.$1 == stamp) return cached.$2;
    final bests = sessionBests(session, service);
    final facts = (bests: bests.length, top: topLiftOf(session));
    _cache[session] = (stamp, facts);
    return facts;
  }
}

typedef _TileFacts = ({int bests, ({String name, SetEntry set})? top});

/// "Mon / 21 / Dec", set like a page of a desk calendar, without a box.
class _DateBlock extends StatelessWidget {
  const _DateBlock(this.date);
  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final small = KText.caption.copyWith(
      fontSize: 12,
      height: 1.2,
      color: KColor.textSecondary,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(weekdayShort(date), style: small),
          const SizedBox(height: 1),
          Text('${date.day}', style: KText.numMedium.copyWith(fontSize: 26, fontWeight: FontWeight.w700)),
          const SizedBox(height: 1),
          Text(_kMonthsShort[date.month], style: small),
        ],
      ),
    );
  }
}

// ─── SessionHero ──────────────────────────────────────────────────────────────
// One session's shared element. The date block on a history row and the
// "Last workout" chip on Train fly into the date line at the top of
// [SessionDetailPage] (and back on pop). While flying, the two faces
// cross-fade inside the moving box, each scaled down to fit it, so neither is
// squeezed into the other's shape.
//
// The child is laid out unconstrained while it flies, so it must not hold an
// Expanded or Flexible: use a single Text (it still wraps in place) or a
// min-size Row of fixed pieces.
//
// Moment declaration: session continuity
//   trigger: opening a session from history or from Train's last workout
//   change:  the date flies from the row into the detail page's header
//   duration role: the route's own (KMotion.page)
//   haptic:  none (the tap that opened it is the commit)
//   reduced motion: the route is instant, so there is no flight
class SessionHero extends StatelessWidget {
  const SessionHero({super.key, required this.sessionId, required this.child});

  final String sessionId;
  final Widget child;

  /// The tag both ends share.
  static Object tagFor(String sessionId) => 'session-$sessionId';

  @override
  Widget build(BuildContext context) {
    return Hero(
      tag: tagFor(sessionId),
      flightShuttleBuilder: _shuttle,
      child: Material(type: MaterialType.transparency, child: child),
    );
  }

  static Widget _shuttle(
    BuildContext flightContext,
    Animation<double> animation,
    HeroFlightDirection direction,
    BuildContext fromContext,
    BuildContext toContext,
  ) {
    final from = (fromContext.widget as Hero).child;
    final to = (toContext.widget as Hero).child;
    // [animation] is how present the detail page is: 0 to 1 on the push, back
    // to 0 on the pop, so the detail face always rides it.
    final push = direction == HeroFlightDirection.push;
    final detail = push ? to : from;
    final origin = push ? from : to;
    Widget face(Widget c) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: c,
        );
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          FadeTransition(opacity: ReverseAnimation(animation), child: face(origin)),
          FadeTransition(opacity: animation, child: face(detail)),
        ],
      ),
    );
  }
}

// ─── Session Detail & Edit Page ───────────────────────────────────────────────

class SessionDetailPage extends StatefulWidget {
  final WorkoutSession session;
  final WorkoutService service;

  const SessionDetailPage({
    super.key,
    required this.session,
    required this.service,
  });

  @override
  State<SessionDetailPage> createState() => _SessionDetailPageState();
}

/// What the page says about its session, worked out from the history once
/// per change of either.
class _SessionReport {
  _SessionReport(this.session, WorkoutService service)
    : stamp = service.lastWorkoutsChangedAt,
      bests = sessionBests(session, service),
      previous = previousOf(session, service),
      changes = planChangesOf(session),
      muscles = musclesOf(session),
      lifts = [
        for (final e in session.entries)
          if (e.logicalSets.isNotEmpty)
            (entry: e, history: liftHistory(e, session.date, service)),
      ];

  final WorkoutSession session;
  final DateTime stamp;
  final List<SessionBest> bests;
  final WorkoutSession? previous;
  final List<PlanChange> changes;
  final List<({String muscle, int sets})> muscles;
  final List<({ExerciseEntry entry, LiftHistory? history})> lifts;

  SessionBest? bestFor(String exerciseId) {
    for (final b in bests) {
      if (b.exerciseId == exerciseId) return b;
    }
    return null;
  }

  /// The other lifts in [entry]'s superset that were done, by name.
  List<String> partnersOf(ExerciseEntry entry) {
    final group = entry.exercise.supersetGroupId ?? '';
    if (group.isEmpty) return const [];
    return [
      for (final l in lifts)
        if (!identical(l.entry, entry) && l.entry.exercise.supersetGroupId == group)
          l.entry.exercise.name,
    ];
  }
}

class _SessionDetailPageState extends State<SessionDetailPage> {
  late WorkoutSession _currentSession;
  bool _enableRpeTracking = false;

  final _scroll = ScrollController();

  /// The session's name sits big at the top of the page; the bar takes it
  /// over once that has scrolled away.
  final _nameInBar = ValueNotifier<bool>(false);

  _SessionReport? _report;
  _SessionReport get _read {
    final r = _report;
    if (r != null &&
        identical(r.session, _currentSession) &&
        r.stamp == widget.service.lastWorkoutsChangedAt) {
      return r;
    }
    return _report = _SessionReport(_currentSession, widget.service);
  }

  @override
  void initState() {
    super.initState();
    _currentSession = widget.session;
    _scroll.addListener(() => _nameInBar.value = _scroll.offset > 72);
    _loadRpeSetting();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _nameInBar.dispose();
    super.dispose();
  }

  void _loadRpeSetting() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _enableRpeTracking = prefs.getBool('enable_rpe_tracking') ?? false;
      });
    }
  }

  void _share(_SessionReport report, int minutes) {
    final session = _currentSession;
    showWorkoutShareSheet(
      context,
      WorkoutShareData.fromSession(
        session,
        duration: Duration(minutes: minutes),
        prCount: report.bests.length,
        isPr: (id, set) => WorkoutService.beatsPreviousBest(
          set,
          widget.service.bestSetBefore(id, session.date),
        ),
      ),
    );
  }

  // Delete with Undo, no confirmation: the page closes, the workout leaves
  // history (and the cloud), and Undo saves this exact session again.
  Future<void> _deleteSession() async {
    final session = _currentSession;
    final svc = widget.service;
    final toaster = KToaster.of(context);
    KHaptics.commit();
    Navigator.of(context).pop();
    await svc.deleteSession(session.id);
    toaster.show(
      'Workout deleted',
      actionLabel: 'Undo',
      onAction: () => svc.saveSession(session).ignore(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final report = _read;
    final minutes = _currentSession.durationMinutes;
    final bottom = MediaQuery.paddingOf(context).bottom + 40;
    const gap = SizedBox(height: KSpacing.xxxl);

    return KPage(
      tone: KTone.train,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        title: ValueListenableBuilder<bool>(
          valueListenable: _nameInBar,
          builder: (context, on, name) => ExcludeSemantics(
            child: AnimatedOpacity(
              opacity: on ? 1 : 0,
              duration: KMotion.of(context, KMotion.quick),
              curve: KMotion.easeOut,
              child: name,
            ),
          ),
          child: Text(
            _currentSession.splitDayName,
            maxLines: 2,
            style: KText.h3.copyWith(fontSize: 16),
          ),
        ),
        leading: BackButton(color: KColor.textSecondary),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            icon: Icon(Icons.edit_outlined, color: KColor.textPrimary, size: 18),
            label: Text(
              'Edit',
              style: KText.bodyMedium.copyWith(
                color: KColor.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            onPressed: _openEditSessionScreen,
          ),
          // The share cards print how long it took, so a session saved
          // without a time has nothing true to put there.
          if (minutes != null && report.lifts.isNotEmpty)
            IconButton(
              tooltip: 'Share workout',
              icon: Icon(Icons.ios_share_rounded, color: KColor.textPrimary, size: 20),
              onPressed: () => _share(report, minutes),
            ),
          IconButton(
            tooltip: 'Delete workout',
            icon: Icon(Icons.delete_outline_rounded, color: KColor.textSecondary, size: 20),
            onPressed: _deleteSession,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(
          KSpacing.xl,
          KSpacing.sm,
          KSpacing.xl,
          bottom,
        ),
        children: [
          // Fade only: the page itself slides in, and a rise on top of that
          // read as diagonal motion (and moved the hero's landing spot).
          KReveal(index: 0, rise: 0, child: _SessionHeadline(report: report)),
          if (report.bests.isNotEmpty) ...[
            gap,
            KReveal(
              index: 1,
              rise: 0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _SectionHeader(report.bests.length == 1 ? 'New best' : 'New bests'),
                  for (final (i, b) in report.bests.indexed) ...[
                    if (i > 0) const KHairline(),
                    _BestRow(best: b),
                  ],
                ],
              ),
            ),
          ],
          if (report.muscles.isNotEmpty) ...[
            gap,
            KReveal(
              index: 2,
              rise: 0,
              child: _MusclesWorked(muscles: report.muscles),
            ),
          ],
          gap,
          if (report.lifts.isNotEmpty || report.changes.isNotEmpty)
            const _SectionHeader('Exercises'),
          if (report.changes.isNotEmpty) ...[
            for (final c in report.changes) _PlanChangeLine(change: c),
            const SizedBox(height: KSpacing.md),
          ],
          for (final l in report.lifts)
            _KeepAlive(
              child: Padding(
                padding: const EdgeInsets.only(bottom: KSpacing.md),
                child: SessionExerciseCard(
                  entry: l.entry,
                  history: l.history,
                  best: report.bestFor(l.entry.exercise.id),
                  supersetWith: report.partnersOf(l.entry),
                  showEffort: _enableRpeTracking,
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _openEditSessionScreen() async {
    final toaster = KToaster.of(context);
    // The editor saves (once) and returns the saved session; a null result
    // is a discard.
    final updated = await Navigator.of(context).push<WorkoutSession>(
      kRiseRoute<WorkoutSession>(
        builder: (_) => _EditSessionScreen(session: _currentSession),
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _currentSession = updated);
    KHaptics.success();
    toaster.show('Changes saved.', kind: KToastKind.success);
  }
}

/// The top of a session's page: the day, what it was, and what it moved,
/// big; then what changed since last time in one sentence, and how long,
/// how many sets and how many new bests.
class _SessionHeadline extends StatelessWidget {
  const _SessionHeadline({required this.report});
  final _SessionReport report;

  @override
  Widget build(BuildContext context) {
    final session = report.session;
    final head = headlineOf(session);
    final name = session.splitDayName.trim();
    final minutes = session.durationMinutes;
    final bests = report.bests.length;
    final before = report.previous;
    final notes = session.notes?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Where the history row's date (or Train's last workout chip) lands.
        // One flex-free Text so it can fly, and still wraps at large text.
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SessionHero(
            sessionId: session.id,
            child: Text(
              longDate(session.date),
              style: KText.bodyMedium.copyWith(color: KColor.textSecondary),
            ),
          ),
        ),
        const SizedBox(height: 2),
        Wrap(
          spacing: KSpacing.md,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              container: true,
              header: true,
              child: Text(
                name.isEmpty ? 'Workout' : name,
                style: KText.display.copyWith(fontSize: 34),
              ),
            ),
            if (session.status != WorkoutStatus.completed)
              _StatusBadge(session.status),
          ],
        ),
        const SizedBox(height: KSpacing.xl),
        Semantics(
          container: true,
          label: '${thousands(head.value)} ${head.unit == 'kg' ? 'kilograms moved' : head.unit}',
          excludeSemantics: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // Rolls to its new value when an edit changes it.
              Flexible(
                child: KRollingNumber.int(
                  head.value,
                  style: KText.display.copyWith(fontSize: 72, height: 1, letterSpacing: -3),
                  alignment: AlignmentDirectional.centerStart,
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Text(
                head.unit,
                style: KText.display.copyWith(fontSize: 22, color: KColor.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        Text(
          before == null
              ? 'The first ${name.isEmpty ? 'one' : name} in your log.'
              : unbroken(comparedWith(session, before)),
          style: KText.body.copyWith(fontSize: 15, height: 1.45, color: KColor.textSecondary),
        ),
        const SizedBox(height: KSpacing.xl),
        const KHairline(),
        const SizedBox(height: KSpacing.lg),
        KEqualHeightRow(
          gap: KSpacing.xxl,
          ruleColor: KColor.divider,
          children: [
            if (minutes != null) _HeadlineCell(minutes, 'min'),
            // Skipped when the big number already is the set count.
            if (!head.unit.startsWith('set'))
              _HeadlineCell(session.totalSets, session.totalSets == 1 ? 'set' : 'sets'),
            if (bests > 0)
              _HeadlineCell(bests, bests == 1 ? 'new best' : 'new bests')
            else
              _HeadlineCell(
                report.lifts.length,
                report.lifts.length == 1 ? 'exercise' : 'exercises',
              ),
          ],
        ),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: KSpacing.lg),
          const KHairline(),
          const SizedBox(height: KSpacing.md),
          Text(notes, style: KText.body.copyWith(fontSize: 15)),
        ],
      ],
    );
  }
}

/// One figure under the headline, over its unit.
class _HeadlineCell extends StatelessWidget {
  const _HeadlineCell(this.value, this.unit);
  final int value;
  final String unit;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: '${thousands(value)} $unit',
    excludeSemantics: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KRollingNumber.int(
          value,
          style: KText.numMedium.copyWith(fontSize: 30, fontWeight: FontWeight.w700),
          alignment: AlignmentDirectional.centerStart,
        ),
        const SizedBox(height: 2),
        Text(unit, style: KText.caption.copyWith(fontSize: 13)),
      ],
    ),
  );
}

/// A new best, set the way the finish screen sets it: an ember tick, the
/// lift, that day's set large and the set it beat.
class _BestRow extends StatelessWidget {
  const _BestRow({required this.best});
  final SessionBest best;

  @override
  Widget build(BuildContext context) {
    final set = KText.numMedium.copyWith(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.5, wordSpacing: 1);
    final name = Text(
      best.name,
      style: KText.bodyMedium.copyWith(fontSize: 15, height: 1.3, fontWeight: FontWeight.w600),
    );
    Widget figures({required bool stacked}) => Column(
      crossAxisAlignment: stacked ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        Text(liftText(best.set), style: set),
        const SizedBox(height: 3),
        Text(
          'beat ${liftText(best.previous)}',
          style: KText.caption.copyWith(fontSize: 12.5, fontFeatures: _kTabular),
        ),
      ],
    );
    return Semantics(
      container: true,
      label: '${best.name}, ${liftText(best.set)}, beat ${liftText(best.previous)}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: LayoutBuilder(
          builder: (context, box) {
            // Side by side while there is room; the figures drop under the
            // name at large text or on a narrow phone.
            final stacked = !SessionExerciseCard.fitsBeside(
              context,
              width: box.maxWidth - 28,
              figure: liftText(best.set),
              style: set,
            );
            return Row(
              children: [
                Container(
                  width: 4,
                  height: 40,
                  decoration: BoxDecoration(borderRadius: KRadius.pill, color: KColor.ember),
                ),
                const SizedBox(width: KSpacing.md),
                Expanded(
                  child: stacked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [name, const SizedBox(height: 4), figures(stacked: true)],
                        )
                      : name,
                ),
                if (!stacked) ...[
                  const SizedBox(width: KSpacing.md),
                  figures(stacked: false),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The body front and back, each muscle as bright as its share of the work,
/// and the working sets behind it.
class _MusclesWorked extends StatelessWidget {
  const _MusclesWorked({required this.muscles});
  final List<({String muscle, int sets})> muscles;

  @override
  Widget build(BuildContext context) {
    final most = muscles.first.sets;
    final heat = {
      for (final m in muscles)
        if (MuscleThumb.canShow(m.muscle)) m.muscle: max(0.15, m.sets / most),
    };
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, m) in muscles.indexed) ...[
          if (i > 0) const SizedBox(height: KSpacing.md),
          Semantics(
            container: true,
            label: '${m.muscle}, ${plural(m.sets, 'working set')}',
            excludeSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(m.muscle, style: KText.bodyMedium.copyWith(height: 1.3)),
                    ),
                    const SizedBox(width: KSpacing.sm),
                    Text('${m.sets}', style: _num(14)),
                  ],
                ),
                const SizedBox(height: 5),
                LoadBar(share: m.sets / most, color: KColor.ink),
              ],
            ),
          ),
        ],
      ],
    );
    // The list beside it says the same in words.
    final map = ExcludeSemantics(
      child: MuscleBodyMap(
        view: BodyView.sideBySide,
        muscleHeatmap: heat,
        height: 168,
      ),
    );
    // Large text: the list needs the whole width, so the body sits over it.
    final stacked = MediaQuery.textScalerOf(context).scale(10) > 13;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader('Muscles worked', caption: 'Working sets'),
        const SizedBox(height: KSpacing.xs),
        if (heat.isEmpty)
          list
        else if (stacked) ...[
          Center(child: SizedBox(width: 220, child: map)),
          const SizedBox(height: KSpacing.lg),
          list,
        ] else
          Row(
            children: [
              SizedBox(width: 196, child: map),
              const SizedBox(width: KSpacing.xl),
              Expanded(child: list),
            ],
          ),
      ],
    );
  }
}

/// One thing that went differently from the plan, in a sentence.
class _PlanChangeLine extends StatelessWidget {
  const _PlanChangeLine({required this.change});
  final PlanChange change;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Set on the first line, and as tall as it at any text size.
        ExcludeSemantics(
          child: SizedBox(
            height: MediaQuery.textScalerOf(context).scale(14) * 1.45,
            child: Icon(
              switch (change.kind) {
                PlanChangeKind.skipped => Icons.redo_rounded,
                PlanChangeKind.missed => Icons.remove_rounded,
                PlanChangeKind.swapped => Icons.swap_horiz_rounded,
                PlanChangeKind.added => Icons.add_rounded,
              },
              size: 17,
              color: KColor.textMuted,
            ),
          ),
        ),
        const SizedBox(width: KSpacing.sm),
        Expanded(
          child: Text(
            change.text,
            style: KText.body.copyWith(height: 1.45, color: KColor.textSecondary),
          ),
        ),
      ],
    ),
  );
}

// ─── Edit Workout Session Screen ──────────────────────────────────────────────

class _EditSessionScreen extends StatefulWidget {
  final WorkoutSession session;
  const _EditSessionScreen({required this.session});

  @override
  State<_EditSessionScreen> createState() => _EditSessionScreenState();
}

/// One exercise card in the editor. Its [id] never changes while the editor
/// is open, so its fields stay with it when a card above it goes. [original]
/// keeps what the editor doesn't show (skips, substitutions, notes, the
/// exact set grouping) so saving never drops it.
class _EditExerciseRow {
  _EditExerciseRow(this.id, this.original, this.originalSets, this.sets);
  final int id;
  final ExerciseEntry original;
  final List<SetEntry> originalSets;
  final List<_EditSetRow> sets;
  bool leaving = false;

  Exercise get exercise => original.exercise;
  Iterable<_EditSetRow> get liveSets => sets.where((s) => !s.leaving);
}

/// One set row: a stable [id] for its fields' keys and the set it edits.
/// [leaving] while it animates out; it is no longer part of the session.
class _EditSetRow {
  _EditSetRow(this.id, this.value, {this.entering = false});
  final int id;
  SetEntry value;
  final bool entering;
  bool leaving = false;

  /// The number its row shows; frozen while it folds away.
  int number = 0;
}

/// "62.5", "60": a number for a field, without a trailing ".0".
String _fieldNum(num v) =>
    v == v.truncateToDouble() ? v.toStringAsFixed(0) : v.toString();

class _EditSessionScreenState extends State<_EditSessionScreen> {
  late final TextEditingController _durationCtrl;
  late final TextEditingController _notesCtrl;
  late final List<_EditExerciseRow> _rows;
  late DateTime _date;
  int _nextId = 0;
  bool _enableRpeTracking = false;
  bool _saving = false;

  int _newId() => _nextId++;

  @override
  void initState() {
    super.initState();
    // No duration logged stays none: an empty field with a hint, never a
    // made-up number that would then be saved as if it were true.
    _durationCtrl = TextEditingController(
      text: widget.session.durationMinutes?.toString() ?? '',
    );
    _notesCtrl = TextEditingController(text: widget.session.notes ?? '');
    _date = widget.session.date;
    _loadRpeSetting();

    _rows = [
      for (final e in widget.session.entries)
        () {
          final sets = e.sets;
          return _EditExerciseRow(
            _newId(),
            e,
            sets,
            [for (final s in sets) _EditSetRow(_newId(), s)],
          );
        }(),
    ];
  }

  void _loadRpeSetting() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _enableRpeTracking = prefs.getBool('enable_rpe_tracking') ?? false;
      });
    }
  }

  @override
  void dispose() {
    _durationCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  /// The session as the rows show it. An exercise whose sets weren't touched
  /// keeps its exact grouping (drop sets stay under their set); a skipped
  /// one stays skipped only while it still has no sets.
  List<ExerciseEntry> _buildEntries() {
    final out = <ExerciseEntry>[];
    for (final r in _rows) {
      if (r.leaving) continue;
      final sets = [for (final s in r.liveSets) s.value];
      final o = r.original;
      final untouched = sets.length == r.originalSets.length &&
          Iterable<int>.generate(sets.length)
              .every((i) => identical(sets[i], r.originalSets[i]));
      final skipped = o.isSkipped && sets.isEmpty;
      out.add(ExerciseEntry(
        exercise: o.exercise,
        logicalSets: untouched ? o.logicalSets : null,
        sets: untouched ? null : sets,
        notes: o.notes,
        isSkipped: skipped,
        skipReason: skipped ? o.skipReason : null,
        isSubstitution: o.isSubstitution,
        substitutedForExerciseId: o.substitutedForExerciseId,
        substitutedForExerciseName: o.substitutedForExerciseName,
        isTemporaryAddition: o.isTemporaryAddition,
      ));
    }
    return out;
  }

  // Each edit keeps everything the row doesn't show: a timed hold's seconds,
  // a cardio set's metres, a bodyweight set's belt load.
  static SetEntry _edited(
    SetEntry s, {
    double? weight,
    double? externalLoadKg,
    int? reps,
    double? Function()? rpe,
    SetType? setType,
  }) =>
      SetEntry(
        weight: weight ?? s.weight,
        reps: reps ?? s.reps,
        rpe: rpe != null ? rpe() : s.rpe,
        setType: setType ?? s.setType,
        durationSeconds: s.durationSeconds,
        distanceMeters: s.distanceMeters,
        externalLoadKg: externalLoadKg ?? s.externalLoadKg,
      );

  void _removeSet(_EditExerciseRow row, _EditSetRow set) {
    KHaptics.select();
    // Reduced motion: gone at once. Otherwise it leaves the session now and
    // its row folds away (see _SizeFade), then drops out of the list.
    if (KMotion.reduced(context)) {
      setState(() => row.sets.remove(set));
    } else {
      setState(() => set.leaving = true);
    }
  }

  void _removeExercise(_EditExerciseRow row) {
    KHaptics.select();
    if (KMotion.reduced(context)) {
      setState(() => _rows.remove(row));
    } else {
      setState(() => row.leaving = true);
    }
  }

  void _addSet(_EditExerciseRow row) {
    KHaptics.select();
    setState(() {
      final live = row.liveSets.toList();
      final last = live.isNotEmpty ? live.last.value : const SetEntry(weight: 20, reps: 10);
      row.sets.add(_EditSetRow(
        _newId(),
        SetEntry(
          weight: last.weight,
          reps: last.reps,
          setType: SetType.normal,
          durationSeconds: last.durationSeconds,
          distanceMeters: last.distanceMeters,
          externalLoadKg: last.externalLoadKg,
        ),
        entering: true,
      ));
    });
  }

  InputDecoration _fieldDecoration({String? hint, String? suffix}) =>
      InputDecoration(
        filled: true,
        fillColor: KColor.isDark
            ? KColor.bg.withValues(alpha: 0.7)
            : KColor.cardHigh.withValues(alpha: 0.6),
        hintText: hint,
        hintStyle: KText.body.copyWith(fontSize: 13.5, color: KColor.textMuted),
        suffixText: suffix,
        suffixStyle: KText.caption.copyWith(
          fontSize: 12,
          color: KColor.textMuted,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: KSpacing.md,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: KRadius.sm,
          borderSide: BorderSide(color: _hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: KRadius.sm,
          borderSide: BorderSide(color: _hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: KRadius.sm,
          borderSide: BorderSide(color: KColor.ink, width: 1.4),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return KPage(
      tone: KTone.train,
      intensity: 0.7,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        title: Text('Edit session', style: KText.h3.copyWith(fontSize: 16)),
        leading: IconButton(
          tooltip: 'Discard changes',
          icon: Icon(Icons.close, color: KColor.textSecondary),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: 'Save',
            icon: Icon(Icons.check, color: KColor.textPrimary),
            onPressed: _saving
                ? null
                : () {
                    KHaptics.commit();
                    _saveChanges();
                  },
          ),
        ],
      ),
      bottomNavigationBar: Container(
        padding: EdgeInsets.fromLTRB(
          KSpacing.lg,
          KSpacing.md,
          KSpacing.lg,
          bottomInset + KSpacing.md,
        ),
        decoration: BoxDecoration(
          color: KColor.surface.withValues(alpha: 0.92),
          border: Border(top: BorderSide(color: KColor.divider)),
        ),
        child: KButton(
          label: 'Save changes',
          icon: Icons.check_rounded,
          loading: _saving,
          onTap: _saving ? null : _saveChanges,
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          KSpacing.lg,
          KSpacing.sm,
          KSpacing.lg,
          KSpacing.xxl,
        ),
        children: [
          // Basic fields
          const _SectionHeader('Session details'),
          KCard(
            padding: const EdgeInsets.all(KSpacing.lg),
            borderRadius: KRadius.lg,
            boxShadow: const [],
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Workout date', style: _formLabel),
                const SizedBox(height: 6),
                Pressable(
                  semanticLabel:
                      'Workout date ${longDate(_date)}. Change date',
                  borderRadius: KRadius.sm,
                  scale: 0.98,
                  onTap: _selectDate,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: KSpacing.md,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: KColor.isDark
                          ? KColor.bg.withValues(alpha: 0.7)
                          : KColor.cardHigh.withValues(alpha: 0.6),
                      borderRadius: KRadius.sm,
                      border: Border.all(color: _hairline),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.calendar_month,
                          color: KColor.textSecondary,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            longDate(_date),
                            style: _num(14),
                          ),
                        ),
                        Text(
                          'Change',
                          style: KText.caption.copyWith(
                            fontSize: 13,
                            color: KColor.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: KSpacing.lg),
                Text('How long it took', style: _formLabel),
                const SizedBox(height: 6),
                TextField(
                  controller: _durationCtrl,
                  keyboardType: TextInputType.number,
                  style: _num(14),
                  cursorColor: KColor.ink,
                  decoration: _fieldDecoration(hint: 'Not logged', suffix: 'min'),
                ),
                const SizedBox(height: KSpacing.lg),
                Text('Session notes', style: _formLabel),
                const SizedBox(height: 6),
                TextField(
                  controller: _notesCtrl,
                  minLines: 2,
                  maxLines: 4,
                  style: KText.body.copyWith(fontSize: 14),
                  cursorColor: KColor.ink,
                  decoration: _fieldDecoration(
                    hint: 'How did it feel? Anything to remember…',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: KSpacing.xxl),

          // Exercise Sets editor. Cards and set rows are keyed by ids that
          // never change while the editor is open, so a field always edits
          // the set it shows, whatever is removed around it.
          const _SectionHeader('Sets'),
          for (final row in _rows)
            _SizeFade(
              key: ValueKey('exercise-${row.id}'),
              visible: !row.leaving,
              onGone: () => setState(() => _rows.remove(row)),
              child: Padding(
                padding: const EdgeInsets.only(bottom: KSpacing.md),
                child: _exerciseCard(row),
              ),
            ),
        ],
      ),
    );
  }

  Widget _exerciseCard(_EditExerciseRow row) {
    var number = 0;
    return IgnorePointer(
      ignoring: row.leaving,
      child: ExcludeSemantics(
        excluding: row.leaving,
        child: KCard(
          padding: const EdgeInsets.fromLTRB(14, 6, 6, KSpacing.md),
          borderRadius: KRadius.lg,
          boxShadow: const [],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      row.exercise.name,
                      style: KText.h3.copyWith(fontSize: 14),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove ${row.exercise.name}',
                    icon: Icon(
                      Icons.delete_outline,
                      color: KColor.textSecondary,
                      size: 18,
                    ),
                    onPressed: () => _removeExercise(row),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              for (final set in row.sets)
                _SizeFade(
                  key: ValueKey('set-${set.id}'),
                  visible: !set.leaving,
                  animateIn: set.entering,
                  onGone: () => setState(() => row.sets.remove(set)),
                  child: _setRow(row, set, set.leaving ? set.number : ++number),
                ),
              const SizedBox(height: 4),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: KColor.textPrimary,
                  shape: const RoundedRectangleBorder(
                    borderRadius: KRadius.pill,
                  ),
                  side: BorderSide(
                    color: KColor.fg.withValues(
                      alpha: KColor.isDark ? 0.18 : 0.2,
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  minimumSize: const Size(0, 48),
                ),
                icon: Icon(
                  Icons.add,
                  size: 16,
                  color: KColor.textPrimary,
                ),
                label: Text(
                  'Add set',
                  style: KText.caption.copyWith(
                    fontSize: 13,
                    color: KColor.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onPressed: () => _addSet(row),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _setRow(_EditExerciseRow row, _EditSetRow set, int number) {
    set.number = number;
    final s = set.value;
    // A bodyweight set's kilos are its belt load (the plain weight is 0
    // there and counts for nothing), so that is what its field edits.
    final belt = s.externalLoadKg != null;
    return IgnorePointer(
      ignoring: set.leaving,
      child: ExcludeSemantics(
        excluding: set.leaving,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 6.0, right: 4),
          child: Row(
            children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: KColor.fg.withValues(
                    alpha: KColor.isDark ? 0.07 : 0.06,
                  ),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '$number',
                  style: _num(11, color: KColor.textSecondary),
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Expanded(
                child: _EditTextField(
                  key: ValueKey('set-${set.id}-weight'),
                  label: 'kg',
                  initialValue: _fieldNum(belt ? s.externalLoadKg! : s.weight),
                  onChanged: (val) {
                    final kg = double.tryParse(val) ?? 0.0;
                    set.value = belt
                        ? _edited(set.value, externalLoadKg: kg)
                        : _edited(set.value, weight: kg);
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _EditTextField(
                  key: ValueKey('set-${set.id}-reps'),
                  label: 'reps',
                  decimal: false,
                  initialValue: '${s.reps}',
                  onChanged: (val) =>
                      set.value = _edited(set.value, reps: int.tryParse(val) ?? 0),
                ),
              ),
              if (_enableRpeTracking) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: _EditTextField(
                    key: ValueKey('set-${set.id}-rpe'),
                    label: 'RPE',
                    initialValue: s.rpe == null ? '' : _fieldNum(s.rpe!),
                    onChanged: (val) {
                      // Cleared means no RPE, not the old one.
                      final rpe = double.tryParse(val);
                      set.value = _edited(set.value, rpe: () => rpe);
                    },
                  ),
                ),
              ],
              const SizedBox(width: 4),
              DropdownButton<SetType>(
                value: s.setType,
                dropdownColor: KColor.surface,
                isDense: true,
                borderRadius: KRadius.sm,
                underline: const SizedBox.shrink(),
                iconSize: 18,
                iconEnabledColor: KColor.textMuted,
                style: KText.caption.copyWith(
                  color: KColor.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
                // The row only has room for a letter; the menu says the word.
                menuWidth: 148,
                selectedItemBuilder: (context) => [
                  for (final t in SetType.values)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(t.shortLabel, semanticsLabel: '${t.label} set'),
                    ),
                ],
                items: [
                  for (final t in SetType.values)
                    DropdownMenuItem(
                      value: t,
                      child: Text('${t.label} set', style: KText.bodyMedium),
                    ),
                ],
                onChanged: (newType) {
                  if (newType == null) return;
                  KHaptics.select();
                  setState(() => set.value = _edited(set.value, setType: newType));
                },
              ),
              IconButton(
                tooltip: 'Remove set $number',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
                padding: EdgeInsets.zero,
                icon: Icon(
                  Icons.remove_circle_outline,
                  color: KColor.textMuted,
                  size: 17,
                ),
                onPressed: () => _removeSet(row, set),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      builder: (context, child) {
        return Theme(
          // Follows the active palette; the selected day is an ink pill.
          data: Theme.of(context).copyWith(
            colorScheme: KColor.isDark
                ? ColorScheme.dark(
                    primary: KColor.ink,
                    onPrimary: KColor.onInk,
                    surface: KColor.surface,
                    onSurface: KColor.textPrimary,
                  )
                : ColorScheme.light(
                    primary: KColor.ink,
                    onPrimary: KColor.onInk,
                    surface: KColor.surface,
                    onSurface: KColor.textPrimary,
                  ),
          ),
          child: child!,
        );
      },
    );
    if (d != null && mounted) {
      setState(() => _date = d);
    }
  }

  /// The one save. A failure keeps the editor open with every edit in place,
  /// says so once and offers to try again; the button never stays spinning.
  /// The detail page only adopts the saved session, it doesn't save again.
  Future<void> _saveChanges() async {
    if (_saving) return;
    final minutes = int.tryParse(_durationCtrl.text.trim());
    final updated = WorkoutSession(
      id: widget.session.id,
      date: _date,
      splitDayName: widget.session.splitDayName,
      splitDayWeekday: widget.session.splitDayWeekday,
      wasManuallySelected: widget.session.wasManuallySelected,
      entries: _buildEntries(),
      notes: _notesCtrl.text.trim().isNotEmpty ? _notesCtrl.text.trim() : null,
      durationMinutes: minutes != null && minutes > 0 ? minutes : null,
      status: widget.session.status,
      plannedExercises: widget.session.plannedExercises,
      lastExerciseIndex: widget.session.lastExerciseIndex,
    );
    final toaster = KToaster.of(context);
    final navigator = Navigator.of(context);
    setState(() => _saving = true);
    try {
      await WorkoutService.instance.saveSession(updated);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      KHaptics.reject();
      toaster.show(
        "Couldn't save your changes.",
        kind: KToastKind.error,
        actionLabel: 'Try again',
        onAction: _saveChanges,
      );
      return;
    }
    if (!mounted) return;
    // The detail page pushed this route typed <WorkoutSession>, so the
    // result must be the session (popping `true` would be a type error).
    navigator.pop(updated);
  }
}

/// Folds a row in (size and fade) when it mounts with [animateIn], and out
/// when [visible] turns false, then calls [onGone] so the owner drops it.
/// Height and opacity only, eased out on the way in and accelerating out.
/// Under reduced motion the owner removes rows directly, so nothing folds.
class _SizeFade extends StatefulWidget {
  const _SizeFade({
    super.key,
    required this.visible,
    required this.child,
    this.onGone,
    this.animateIn = false,
  });

  final bool visible;
  final bool animateIn;
  final VoidCallback? onGone;
  final Widget child;

  @override
  State<_SizeFade> createState() => _SizeFadeState();
}

class _SizeFadeState extends State<_SizeFade> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    value: widget.animateIn ? 0 : 1,
  );
  late final Animation<double> _t = CurvedAnimation(
    parent: _ctrl,
    curve: KMotion.easeOut,
    reverseCurve: KMotion.accelerate,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.animateIn && widget.visible) _show();
  }

  @override
  void didUpdateWidget(covariant _SizeFade old) {
    super.didUpdateWidget(old);
    if (old.visible == widget.visible) return;
    widget.visible ? _show() : _hide();
  }

  void _show() {
    final d = KMotion.of(context, KMotion.standard);
    if (d == Duration.zero) {
      _ctrl.value = 1;
      return;
    }
    _ctrl.animateTo(1, duration: d);
  }

  void _hide() {
    final d = KMotion.of(context, KMotion.quick);
    void gone() {
      if (mounted) widget.onGone?.call();
    }

    if (d == Duration.zero) {
      _ctrl.value = 0;
      // Not during this build: the owner's setState comes next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => gone());
      return;
    }
    _ctrl.animateBack(0, duration: d).whenCompleteOrCancel(gone);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizeTransition(
      sizeFactor: _t,
      axisAlignment: -1,
      child: FadeTransition(opacity: _t, child: widget.child),
    );
  }
}

class _EditTextField extends StatefulWidget {
  final String label;
  final String initialValue;
  final ValueChanged<String> onChanged;

  /// Kilos and RPE take a decimal point; reps don't.
  final bool decimal;

  const _EditTextField({
    super.key,
    required this.label,
    required this.initialValue,
    required this.onChanged,
    this.decimal = true,
  });

  @override
  State<_EditTextField> createState() => _EditTextFieldState();
}

class _EditTextFieldState extends State<_EditTextField> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
      style: _num(14),
      cursorColor: KColor.ink,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: KColor.isDark
            ? KColor.bg.withValues(alpha: 0.7)
            : KColor.cardHigh.withValues(alpha: 0.6),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: KSpacing.sm,
          vertical: 11,
        ),
        suffixText: widget.label,
        suffixStyle: KText.caption.copyWith(
          fontSize: 11,
          color: KColor.textMuted,
        ),
        border: OutlineInputBorder(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          borderSide: BorderSide(color: _hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          borderSide: BorderSide(color: _hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          borderSide: BorderSide(color: KColor.ink, width: 1.4),
        ),
      ),
    );
  }
}

// ─── Training habits ──────────────────────────────────────────────────────────

class _ConsistencyDashboardCard extends StatelessWidget {
  final WorkoutHistoryViewModel vm;
  const _ConsistencyDashboardCard({required this.vm});

  @override
  Widget build(BuildContext context) {
    final gap = vm.averageDaysBetweenWorkouts;
    final perWeek = amount(vm.workoutsPerWeek);
    return KCard(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.lg, KSpacing.lg, 6),
      borderRadius: KRadius.lg,
      boxShadow: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Lead metric: cadence, the number that drives everything else.
          Semantics(
            container: true,
            label: '$perWeek workouts a week',
            excludeSemantics: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(perWeek, style: KText.numDisplay.copyWith(fontSize: 40)),
                const SizedBox(width: KSpacing.sm),
                Expanded(
                  child: Text(
                    perWeek == '1' ? 'workout a week' : 'workouts a week',
                    style: KText.body.copyWith(color: KColor.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: KSpacing.md),
          const KHairline(),
          _HabitRow(
            'Usual gap between workouts',
            gap == 0 ? 'Not enough yet' : '${amount(gap)} ${amount(gap) == '1' ? 'day' : 'days'}',
          ),
          const KHairline(),
          _HabitRow(
            'Most common day',
            vm.mostCommonTrainingDay == 'N/A' ? 'None yet' : vm.mostCommonTrainingDay,
          ),
          const KHairline(),
          _HabitRow(
            'Planned days missed',
            '${vm.missedPlannedWorkouts}',
            note: vm.missedPlannedWorkouts == 0 ? null : 'Life happens. The next one counts.',
          ),
        ],
      ),
    );
  }
}

/// A habit and its value on one line.
class _HabitRow extends StatelessWidget {
  const _HabitRow(this.title, this.value, {this.note});
  final String title;
  final String value;
  final String? note;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: '$title: $value${note != null ? '. $note' : ''}',
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Text(title, style: KText.body.copyWith(height: 1.35)),
              ),
              const SizedBox(width: KSpacing.md),
              Expanded(
                flex: 2,
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: _num(14.5).copyWith(height: 1.3),
                ),
              ),
            ],
          ),
          if (note != null)
            Text(note!, style: KText.caption.copyWith(fontSize: 12.5)),
        ],
      ),
    ),
  );
}

// ─── Exercise rankings ────────────────────────────────────────────────────────

class _ExerciseRankingsCard extends StatelessWidget {
  final WorkoutHistoryViewModel vm;
  const _ExerciseRankingsCard({required this.vm});

  /// The lift that climbed most over its last few sessions, by estimated
  /// max; null when none climbed.
  ({ExerciseAnalyticInfo info, String change})? _climbing() {
    ExerciseAnalyticInfo? best;
    var most = 0.0;
    for (final info in vm.exerciseAnalytics) {
      final lift = _recentLift(vm, info.exercise.id);
      if (lift == null || lift.measure != LiftMeasure.estimatedMax) continue;
      final change = lift.changeOver(_kRecentSessions);
      if (change > most + 0.05) {
        most = change;
        best = info;
      }
    }
    return best == null ? null : (info: best, change: 'up ${amount(most)} kg');
  }

  @override
  Widget build(BuildContext context) {
    final climbing = _climbing();
    final rows = [
      if (vm.mostTrainedExercise case final e?)
        _RankingRow(
          title: 'Trained most',
          exercise: e.exercise,
          score: plural(e.totalSessions, 'session'),
        ),
      if (vm.highestVolumeExercise case final e? when e.lifetimeVolume > 0)
        _RankingRow(
          title: 'Most weight moved',
          exercise: e.exercise,
          score: '${thousands(e.lifetimeVolume)} kg',
        ),
      if (vm.strongestExercise case final e? when e.bestE1rm > 0)
        _RankingRow(
          title: 'Strongest, by estimated max',
          exercise: e.exercise,
          score: '${amount(e.bestE1rm)} kg',
        ),
      if (climbing != null)
        _RankingRow(
          title: 'Climbing fastest lately',
          exercise: climbing.info.exercise,
          score: climbing.change,
        ),
    ];

    return KCard(
      padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: 6),
      borderRadius: KRadius.lg,
      boxShadow: const [],
      child: rows.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
              child: Text(
                'Rankings show up after a few sessions with logged exercises.',
                style: KText.body.copyWith(color: KColor.textSecondary),
              ),
            )
          : Column(
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0) const KHairline(),
                  row,
                ],
              ],
            ),
    );
  }
}

class _RankingRow extends StatelessWidget {
  final String title;
  final Exercise exercise;
  final String score;

  const _RankingRow({
    required this.title,
    required this.exercise,
    required this.score,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: '$title: ${exercise.name}, $score',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
        child: Row(
          children: [
            SizedBox(
              width: 40,
              child: MuscleThumb.canShow(exercise.muscleGroup)
                  ? MuscleCrop(exercise.muscleGroup, size: 40)
                  : null,
            ),
            const SizedBox(width: KSpacing.md),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: KText.caption.copyWith(fontSize: 12.5)),
                  const SizedBox(height: 1),
                  Text(
                    exercise.name,
                    style: KText.h3.copyWith(fontSize: 14.5, height: 1.3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KSpacing.md),
            Expanded(
              flex: 2,
              child: Text(
                score,
                textAlign: TextAlign.end,
                style: _num(14.5).copyWith(height: 1.3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Premium Empty Placeholder ────────────────────────────────────────────────

class _EmptyHistoryPlaceholder extends StatelessWidget {
  final String title;
  final String subtitle;
  final String ctaText;

  const _EmptyHistoryPlaceholder({
    required this.title,
    required this.subtitle,
    required this.ctaText,
  });

  @override
  Widget build(BuildContext context) => KEmptyState(
    type: KEmptyStateType.workout,
    title: title,
    message: subtitle,
    actionLabel: ctaText,
    kyno: true,
    // The history screen is pushed from Train; going back is the honest way
    // to start a session from here.
    onAction: () => Navigator.maybePop(context),
  );
}
