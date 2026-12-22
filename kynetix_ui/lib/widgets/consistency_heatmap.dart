import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/day_log.dart';
import '../models/day_status.dart';
import '../screens/day_detail_screen.dart';
import '../services/persistence_service.dart';
import 'analytics_charts.dart' show dayDate;

// ─── Consistency heatmap ──────────────────────────────────────────────────────
// The last sixteen weeks as a grid: one column per week (Monday on top), one
// square per day. Empty days sit on the track, logged days are a soft brass,
// days that met the calorie target are full brass, today wears an ink ring.
// The whole grid is one CustomPainter; a finger resolves by position through
// the same geometry the painter used.
//
// Tap a square, or slide along the grid, and the line above reads that day
// out ("Tue 14 Oct", "2,140 kcal, 118 g protein. Target met"), with the way
// into it beside. The squares are far smaller than a fingertip, so reading
// comes before opening and a near miss costs nothing.
//
// Moment declaration: the wave
//   trigger: the first time in a session that the grid is on screen
//   change:  the empty grid is there from the start; logged days press in
//            along the diagonal, oldest first, and today's ring closes it
//   duration role: slow (nothing waits on it)
//   haptic:  none
//   reduced motion: every square is already in place

const _kMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// One immutable snapshot of the grid: which day sits in each cell and how
/// it went. Built from the logs, never mutated; the painter just reads it.
@immutable
class ConsistencyScene {
  const ConsistencyScene._({
    required this.start,
    required this.today,
    required this.marks,
    required this.loggedDays,
    required this.streak,
  });

  static const weeks = 16;

  /// Monday of the first (leftmost) column.
  final DateTime start;
  final DateTime today;

  /// Column-major, `weeks * 7` long. Null for days after today.
  final List<DayMark?> marks;
  final int loggedDays;
  final int streak;

  /// The grid ending in the week of [today], read through [markOf].
  factory ConsistencyScene.build(DateTime today, DayMark Function(DateTime day) markOf) {
    final t = DateUtils.dateOnly(today);
    final thisMonday = DateTime(t.year, t.month, t.day - (t.weekday - 1));
    final start = DateTime(thisMonday.year, thisMonday.month, thisMonday.day - (weeks - 1) * 7);
    final marks = List<DayMark?>.filled(weeks * 7, null);
    var logged = 0;
    for (var i = 0; i < weeks * 7; i++) {
      final day = DateTime(start.year, start.month, start.day + i);
      if (day.isAfter(t)) continue;
      final m = markOf(day);
      marks[i] = m;
      if (m != DayMark.none) logged++;
    }
    // Streak: consecutive logged days ending today, or yesterday while today
    // is still open. Counted inside the grid's window.
    var i = _daysBetween(start, t);
    if (i >= 0 && marks[i] == DayMark.none) i--;
    var streak = 0;
    while (i >= 0 && marks[i] != null && marks[i] != DayMark.none) {
      streak++;
      i--;
    }
    return ConsistencyScene._(start: start, today: t, marks: marks, loggedDays: logged, streak: streak);
  }

  DateTime dayAt(int col, int row) => DateTime(start.year, start.month, start.day + col * 7 + row);

  DayMark? markAt(int col, int row) => marks[col * 7 + row];

  /// Whole calendar days from [a] to [b], immune to DST (a local
  /// difference across a clock change is an hour short of whole days).
  static int _daysBetween(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

  int get todayCol => _daysBetween(start, today) ~/ 7;
  int get todayRow => today.weekday - 1;

  String get _days => loggedDays == 1 ? '1 day logged' : '$loggedDays days logged';

  /// "5 days in a row", or the count when no run is going.
  String get headline => streak > 1 ? '$streak days in a row' : _days;

  /// The line under [headline].
  String get window => streak > 1 ? '$_days in the last $weeks weeks' : 'In the last $weeks weeks';

  /// "23 days logged in the last 16 weeks · 5 day streak".
  String get summary {
    final base = '$_days in the last $weeks weeks';
    return streak > 0 ? '$base · $streak day streak' : base;
  }
}

/// Cell layout shared by the painter and the hit test, so a tap always lands
/// on the square that was drawn there.
@immutable
class ConsistencyGeometry {
  const ConsistencyGeometry({required this.origin, required this.cell, this.gap = 3});

  /// Top left of cell (0, 0).
  final Offset origin;
  final double cell;
  final double gap;

  double get pitch => cell + gap;

  Rect rectFor(int col, int row) =>
      Rect.fromLTWH(origin.dx + col * pitch, origin.dy + row * pitch, cell, cell);

  Size get gridSize => Size(
        ConsistencyScene.weeks * pitch - gap,
        7 * pitch - gap,
      );

  /// The cell under [p], with the gap counted as part of the cell before it
  /// so there are no dead strips between squares. Null outside the grid.
  (int, int)? cellAt(Offset p) {
    final x = p.dx - origin.dx + gap / 2;
    final y = p.dy - origin.dy + gap / 2;
    if (x < 0 || y < 0) return null;
    final col = (x / pitch).floor();
    final row = (y / pitch).floor();
    if (col >= ConsistencyScene.weeks || row >= 7) return null;
    return (col, row);
  }
}

class ConsistencyHeatmap extends StatefulWidget {
  const ConsistencyHeatmap({super.key, required this.avgTarget});

  /// Average daily calorie target; a day at 88% or more counts as met.
  final double avgTarget;

  @override
  State<ConsistencyHeatmap> createState() => _ConsistencyHeatmapState();
}

class _ConsistencyHeatmapState extends State<ConsistencyHeatmap> with SingleTickerProviderStateMixin {
  /// The wave plays once per app session, the first time the grid shows.
  static bool _played = false;

  late final AnimationController _fill = AnimationController(
    vsync: this,
    duration: KMotion.slow,
    value: _played ? 1 : 0,
  );

  final GlobalKey _gridKey = GlobalKey();
  ScrollPosition? _scroll;

  /// The day being read, as (column, row). Null reads out the whole grid.
  (int, int)? _picked;

  ConsistencyScene? _scene;
  Object? _sceneKey;
  ConsistencyLabels? _labels;
  Object? _labelsKey;

  @override
  void initState() {
    super.initState();
    PersistenceService.dayLogNotifier.addListener(_onLogs);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_played || _fill.value == 1) return;
    if (KMotion.reduced(context)) {
      _played = true;
      _fill.value = 1;
      return;
    }
    // Wait until the grid is really on screen: the shell keeps this tab
    // alive with its tickers muted, and the grid starts below the fold.
    if (!TickerMode.valuesOf(context).enabled) return;
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_playIfSeen);
      _scroll = scroll?..addListener(_playIfSeen);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _playIfSeen());
  }

  /// Starts the wave once more than half of the grid is above the dock.
  void _playIfSeen() {
    if (!mounted || _played || !TickerMode.valuesOf(context).enabled) return;
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    if (top + box.size.height * 0.55 > MediaQuery.sizeOf(context).height - 96) return;
    _played = true;
    _scroll?.removeListener(_playIfSeen);
    _scroll = null;
    _fill.forward();
  }

  @override
  void dispose() {
    PersistenceService.dayLogNotifier.removeListener(_onLogs);
    _scroll?.removeListener(_playIfSeen);
    _labels?.dispose();
    _fill.dispose();
    super.dispose();
  }

  void _onLogs() {
    if (mounted) setState(() => _sceneKey = null);
  }

  ConsistencyScene _currentScene() {
    final today = DateUtils.dateOnly(DateTime.now());
    final key = (PersistenceService.dayLogNotifier.value, widget.avgTarget, today);
    if (_scene == null || _sceneKey != key) {
      final marks = DayMarks(widget.avgTarget);
      // The grid moved on a week: a picked square is another day now.
      if (_scene != null && _scene!.today != today) _picked = null;
      _scene = ConsistencyScene.build(today, (d) => marks.of(dateKey(d)));
      _sceneKey = key;
    }
    return _scene!;
  }

  ConsistencyLabels _currentLabels(ConsistencyScene scene, TextStyle style, TextScaler scaler) {
    final key = (scene, style, scaler);
    if (_labels == null || _labelsKey != key) {
      _labels?.dispose();
      _labels = ConsistencyLabels(scene, style, scaler);
      _labelsKey = key;
    }
    return _labels!;
  }

  void _pick(ConsistencyScene scene, (int, int)? cell) {
    if (cell == null || cell == _picked) return;
    if (scene.markAt(cell.$1, cell.$2) == null) return; // a day still to come
    KHaptics.select();
    setState(() => _picked = cell);
  }

  /// One day back or forward from the picked one (today when none is).
  (int, int)? _step(ConsistencyScene scene, int by) {
    final from = _picked == null ? scene.todayCol * 7 + scene.todayRow + (by > 0 ? 0 : 1) : _picked!.$1 * 7 + _picked!.$2;
    final to = from + by;
    if (to < 0 || to >= ConsistencyScene.weeks * 7 || scene.marks[to] == null) return null;
    return (to ~/ 7, to % 7);
  }

  void _open(DateTime day) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => DayDetailScreen(date: day)));

  /// What a day came to, in words.
  String _dayText(ConsistencyScene scene, (int, int) cell) {
    final mark = scene.markAt(cell.$1, cell.$2);
    final log = dayLogStore[dateKey(scene.dayAt(cell.$1, cell.$2))];
    if (log == null || mark == null || mark == DayMark.none) return 'Nothing logged';
    final eaten = '${thousands(log.totalCaloriesMid)} kcal, ${log.totalProteinMid.round()} g protein';
    return mark == DayMark.completed ? '$eaten. Target met' : eaten;
  }

  String _spoken(ConsistencyScene scene, (int, int)? cell) =>
      cell == null ? 'No day picked' : '${dayDate(scene.dayAt(cell.$1, cell.$2))}, ${_dayText(scene, cell)}';

  @override
  Widget build(BuildContext context) {
    final scene = _currentScene();
    final labels = _currentLabels(
      scene,
      KText.caption.copyWith(fontSize: 10, height: 1.0, color: KColor.textMuted),
      MediaQuery.textScalerOf(context),
    );
    final picked = _picked;
    final day = picked == null ? null : scene.dayAt(picked.$1, picked.$2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Readout(
          title: day == null ? scene.headline : dayDate(day),
          detail: picked == null ? scene.window : _dayText(scene, picked),
          onOpen: day == null ? null : () => _open(day),
        ),
        const SizedBox(height: KSpacing.sm),
        LayoutBuilder(
          builder: (context, box) {
            final left = labels.weekdayWidth + 6;
            final top = labels.monthHeight + 5;
            const gap = 3.0;
            final cell = ((box.maxWidth - left - (ConsistencyScene.weeks - 1) * gap) / ConsistencyScene.weeks)
                .clamp(7.0, 18.0);
            final geo = ConsistencyGeometry(origin: Offset(left, top), cell: cell, gap: gap);
            final size = Size(left + geo.gridSize.width, top + geo.gridSize.height);
            final back = _step(scene, -1), forward = _step(scene, 1);
            return Semantics(
              label: 'Consistency, ${scene.summary.replaceAll(' · ', ', ')}',
              value: _spoken(scene, picked),
              decreasedValue: _spoken(scene, back ?? picked),
              increasedValue: _spoken(scene, forward ?? picked),
              onDecrease: () => _pick(scene, back),
              onIncrease: () => _pick(scene, forward),
              child: ExcludeSemantics(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => _pick(scene, geo.cellAt(d.localPosition)),
                  // Sideways only, so the page still scrolls under a thumb.
                  onHorizontalDragStart: (d) => _pick(scene, geo.cellAt(d.localPosition)),
                  onHorizontalDragUpdate: (d) => _pick(scene, geo.cellAt(d.localPosition)),
                  child: RepaintBoundary(
                    child: CustomPaint(
                      key: _gridKey,
                      size: size,
                      painter: ConsistencyPainter(
                        scene: scene,
                        geometry: geo,
                        labels: labels,
                        progress: _fill,
                        track: KColor.track,
                        fill: KColor.goal,
                        ring: KColor.ink,
                        picked: picked,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: KSpacing.md),
        const _Key(),
      ],
    );
  }
}

/// The two lines above the grid: the whole run, or the day under the
/// finger. Its height is the same either way, so nothing below it moves.
class _Readout extends StatelessWidget {
  const _Readout({required this.title, required this.detail, required this.onOpen});
  final String title, detail;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          children: [
            Expanded(
              // Spoken by the grid itself.
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: KText.h3),
                    const SizedBox(height: 1),
                    Text(
                      detail,
                      style: KText.caption.copyWith(
                        fontSize: 12.5, color: KColor.textSecondary, fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedOpacity(
              opacity: onOpen == null ? 0 : 1,
              duration: KMotion.of(context, KMotion.quick),
              child: IgnorePointer(
                ignoring: onOpen == null,
                child: ExcludeSemantics(
                  excluding: onOpen == null,
                  child: KTextAction('Open', semanticLabel: 'Open $title', haptic: false, onTap: onOpen ?? () {}),
                ),
              ),
            ),
          ],
        ),
      );
}

/// What the three kinds of square mean.
class _Key extends StatelessWidget {
  const _Key();

  @override
  Widget build(BuildContext context) {
    Widget item(Color c, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: c, borderRadius: const BorderRadius.all(Radius.circular(2.5))),
            ),
            const SizedBox(width: 6),
            Flexible(child: Text(label, style: KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted))),
          ],
        );
    return ExcludeSemantics(
      child: Wrap(
        spacing: KSpacing.lg,
        runSpacing: 4,
        children: [
          item(KColor.track, 'Nothing logged'),
          item(ConsistencyPainter.softOf(KColor.goal), 'Logged'),
          item(KColor.goal, 'Target met'),
        ],
      ),
    );
  }
}

/// Month and weekday labels, laid out once per scene and theme.
class ConsistencyLabels {
  ConsistencyLabels(ConsistencyScene scene, TextStyle style, TextScaler scaler) {
    TextPainter tp(String s) =>
        TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, textScaler: scaler)
          ..layout();
    for (final (row, s) in const [(0, 'M'), (2, 'W'), (4, 'F')]) {
      weekdays.add((row, tp(s)));
    }
    // A month label sits over the first column whose Monday falls in a new
    // month. The first column only gets one if the next label is far enough
    // away not to collide.
    final cols = <(int, int)>[];
    for (var c = 0; c < ConsistencyScene.weeks; c++) {
      final m = scene.dayAt(c, 0).month;
      if (c == 0 || m != scene.dayAt(c - 1, 0).month) cols.add((c, m));
    }
    if (cols.length > 1 && cols[1].$1 < 3) cols.removeAt(0);
    for (final (c, m) in cols) {
      months.add((c, tp(_kMonths[m - 1])));
    }
    weekdayWidth = weekdays.fold(0.0, (w, e) => math.max(w, e.$2.width));
    monthHeight = months.isEmpty ? 0 : months.first.$2.height;
  }

  final List<(int, TextPainter)> weekdays = [];
  final List<(int, TextPainter)> months = [];
  late final double weekdayWidth;
  late final double monthHeight;

  void dispose() {
    for (final (_, tp) in [...weekdays, ...months]) {
      tp.dispose();
    }
  }
}

class ConsistencyPainter extends CustomPainter {
  ConsistencyPainter({
    required this.scene,
    required this.geometry,
    required this.progress,
    required this.track,
    required this.fill,
    required this.ring,
    this.labels,
    this.picked,
  }) : super(repaint: progress);

  final ConsistencyScene scene;
  final ConsistencyGeometry geometry;
  final Animation<double> progress;
  final Color track, fill, ring;
  final ConsistencyLabels? labels;

  /// The square being read, ringed in ink.
  final (int, int)? picked;

  /// A logged day short of the target: the same brass, set back.
  static Color softOf(Color fill) => fill.withValues(alpha: 0.38);

  final Paint _fill = Paint();
  final Paint _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;

  static const _span = (ConsistencyScene.weeks - 1) + 6;

  @override
  void paint(Canvas canvas, Size size) {
    final labels = this.labels;
    if (labels != null) {
      final pitch = geometry.pitch;
      for (final (c, tp) in labels.months) {
        tp.paint(canvas, Offset(geometry.origin.dx + c * pitch, 0));
      }
      for (final (r, tp) in labels.weekdays) {
        final y = geometry.origin.dy + r * pitch + (geometry.cell - tp.height) / 2;
        tp.paint(canvas, Offset(0, y));
      }
    }

    final p = progress.value;
    final radius = Radius.circular(math.min(3.0, geometry.cell / 4));
    final soft = softOf(fill);
    for (var c = 0; c < ConsistencyScene.weeks; c++) {
      for (var r = 0; r < 7; r++) {
        final mark = scene.markAt(c, r);
        if (mark == null) continue; // days still to come stay blank
        final rect = geometry.rectFor(c, r);
        // The empty grid is always there; the wave only presses days into it.
        final t = _arrived(p, c, r);
        if (mark == DayMark.none || t < 1) {
          _fill.color = track;
          canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), _fill);
        }
        if (mark != DayMark.none && t > 0) {
          final base = mark == DayMark.completed ? fill : soft;
          final scale = 0.35 + 0.65 * KMotion.easeOut.transform(t);
          final cell = scale == 1
              ? rect
              : Rect.fromCenter(center: rect.center, width: rect.width * scale, height: rect.height * scale);
          _fill.color = base;
          canvas.drawRRect(RRect.fromRectAndRadius(cell, radius), _fill);
        }
        if (c == scene.todayCol && r == scene.todayRow && picked != (c, r) && t > 0) {
          _stroke.color = t == 1 ? ring : ring.withValues(alpha: ring.a * t);
          canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(0.75), radius), _stroke);
        }
      }
    }
    final at = picked;
    if (at != null) {
      _stroke
        ..color = ring
        ..strokeWidth = 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(geometry.rectFor(at.$1, at.$2).inflate(1), radius + const Radius.circular(1)),
        _stroke,
      );
      _stroke.strokeWidth = 1.5;
    }
  }

  /// How far the square at ([c], [r]) has pressed in when the wave is at
  /// [p]: top left first, bottom right last, each over the final third of
  /// the time from its start.
  static double _arrived(double p, int c, int r) {
    if (p >= 1) return 1;
    final begin = (c + r) / _span * 0.67;
    return ((p - begin) / 0.33).clamp(0.0, 1.0);
  }

  @override
  bool shouldRepaint(ConsistencyPainter old) =>
      !identical(old.scene, scene) ||
      old.geometry.origin != geometry.origin ||
      old.geometry.cell != geometry.cell ||
      old.track != track ||
      old.fill != fill ||
      old.ring != ring ||
      old.picked != picked ||
      !identical(old.labels, labels);
}
