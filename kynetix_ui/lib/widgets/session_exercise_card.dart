import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/workout_session.dart';
import 'muscle_body_map.dart';
import 'muscle_crop.dart';
import 'session_summary.dart';

// ─── One lift on a session's page ─────────────────────────────────────────────
// The lift and the muscle it works, its best set large, every set as a row
// whose bar shows the load against the day's heaviest, and where the lift
// stands: one plain line over its estimated max through past sessions.
//
// Ember marks a new best and nothing else: its figure's tick, its set's bar
// and its point on the line. The other sets are ink, set back; the day's top
// set is full ink.
class SessionExerciseCard extends StatelessWidget {
  const SessionExerciseCard({
    super.key,
    required this.entry,
    required this.history,
    this.best,
    this.supersetWith = const [],
    this.showEffort = false,
  });

  final ExerciseEntry entry;

  /// The lift up to and including this session; null with no sets logged.
  final LiftHistory? history;

  /// Set when this lift was a new best that day.
  final SessionBest? best;

  /// The lifts it was paired with, by name.
  final List<String> supersetWith;

  /// Show each set's logged effort (the RPE setting).
  final bool showEffort;

  /// The day's best set, large.
  static TextStyle get _figure =>
      KText.numMedium.copyWith(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.5, wordSpacing: 1);

  /// Whether a lift's name keeps a readable width with [figure] beside it in
  /// [width]; when it doesn't (large text, a narrow phone, a long load), the
  /// figure goes under the name.
  static bool fitsBeside(
    BuildContext context, {
    required double width,
    required String figure,
    required TextStyle style,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final tp = TextPainter(
      text: TextSpan(text: figure, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final left = width - tp.width;
    tp.dispose();
    return left >= scaler.scale(108);
  }

  @override
  Widget build(BuildContext context) {
    final muscle = entry.exercise.muscleGroup;
    final top = best?.set ?? history?.latest.set;
    final hasTile = MuscleThumb.canShow(muscle);
    final working = entry.logicalSets.where((g) => !g.isWarmUp).length;
    final note = entry.notes?.trim() ?? '';

    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          container: true,
          header: true,
          child: Text(entry.exercise.name, style: KText.h3.copyWith(fontSize: 16, height: 1.25)),
        ),
        const SizedBox(height: 3),
        Text(
          working == 0 ? '$muscle, warm-up only' : '$muscle, ${plural(working, 'set')}',
          style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
        ),
      ],
    );

    return KCard(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.lg, KSpacing.lg, 14),
      borderRadius: KRadius.lg,
      boxShadow: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final beside = top != null &&
                  fitsBeside(
                    context,
                    width: box.maxWidth - (hasTile ? 56 : 0) - KSpacing.md,
                    figure: liftText(top),
                    style: _figure,
                  );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasTile) ...[
                        MuscleCrop(muscle),
                        const SizedBox(width: KSpacing.md),
                      ],
                      Expanded(child: title),
                      if (beside) ...[
                        const SizedBox(width: KSpacing.md),
                        _TopSet(set: top, isBest: best != null, end: true),
                      ],
                    ],
                  ),
                  if (top != null && !beside) ...[
                    const SizedBox(height: KSpacing.md),
                    _TopSet(set: top, isBest: best != null, end: false),
                  ],
                ],
              );
            },
          ),
          if (supersetWith.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Superset with ${listText(supersetWith)}',
              style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
            ),
          ],
          if (entry.logicalSets.isNotEmpty) ...[
            const SizedBox(height: 14),
            _SetTable(entry: entry, top: top, best: best?.set, showEffort: showEffort),
          ],
          if (note.isNotEmpty) ...[
            const SizedBox(height: KSpacing.md),
            Text(note, style: KText.body.copyWith(fontSize: 13.5, height: 1.45, color: KColor.textSecondary)),
          ],
          if (history case final h?) ...[
            const SizedBox(height: 14),
            const KHairline(),
            LiftTrend(history: h),
          ],
        ],
      ),
    );
  }
}

/// The day's best set, large. A new best wears the finish screen's ember
/// tick and says so in words.
class _TopSet extends StatelessWidget {
  const _TopSet({required this.set, required this.isBest, required this.end});
  final SetEntry set;
  final bool isBest;

  /// Set against the card's far edge (beside the name), or under it.
  final bool end;

  @override
  Widget build(BuildContext context) {
    final words = Column(
      crossAxisAlignment: end ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Text(liftText(set), style: SessionExerciseCard._figure),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isBest) ...[
              KDot(color: KColor.ember, size: 6),
              const SizedBox(width: 5),
            ],
            Text(
              isBest ? 'New best' : 'Top set',
              style: KText.caption.copyWith(
                fontSize: 12.5,
                color: isBest ? KColor.textPrimary : KColor.textSecondary,
                fontWeight: isBest ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ],
    );
    return Semantics(
      container: true,
      label: '${isBest ? 'New best' : 'Top set'}, ${liftText(set)}',
      excludeSemantics: true,
      child: words,
    );
  }
}

// ─── The sets ─────────────────────────────────────────────────────────────────

/// Every set as a row: load, a bar as long as that load is of the day's
/// heaviest, reps. Loads line up with loads and reps with reps, so reading
/// down a column compares them. Only a set that isn't an ordinary working
/// set carries a word (warm-up, drop).
class _SetTable extends StatelessWidget {
  const _SetTable({required this.entry, required this.top, required this.best, required this.showEffort});
  final ExerciseEntry entry;
  final SetEntry? top;
  final SetEntry? best;
  final bool showEffort;

  /// What the bar measures: the load, or for moves without one the reps,
  /// the seconds or the metres.
  static double Function(SetEntry) _measure(Iterable<SetEntry> sets) {
    double load(SetEntry s) => s.isTimeOrDistance ? 0 : math.max(0, s.externalLoadKg ?? s.weight);
    double metres(SetEntry s) => s.distanceMeters ?? 0;
    double seconds(SetEntry s) => (s.durationSeconds ?? 0).toDouble();
    double reps(SetEntry s) => s.isTimeOrDistance ? 0 : s.reps.toDouble();
    for (final m in [load, metres, seconds]) {
      if (sets.any((s) => m(s) > 0)) return m;
    }
    return reps;
  }

  @override
  Widget build(BuildContext context) {
    final sets = entry.sets;
    final measure = _measure(sets);
    final heaviest = sets.map(measure).fold(0.0, math.max);

    var number = 0;
    final rows = <TableRow>[];
    for (final group in entry.logicalSets) {
      final main = group.mainSet;
      final tag = switch (main.setType) {
        SetType.normal => '${++number}',
        _ => main.setType.label,
      };
      rows.add(_row(main, tag: tag, share: _share(measure(main), heaviest)));
      for (var d = 0; d < group.subSets.length; d++) {
        final drop = group.subSets[d];
        rows.add(_row(
          drop,
          tag: group.subSets.length > 1 ? 'Drop ${d + 1}' : 'Drop',
          share: _share(measure(drop), heaviest),
        ));
      }
    }
    return Table(
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      columnWidths: const {
        0: IntrinsicColumnWidth(),
        1: IntrinsicColumnWidth(),
        2: FlexColumnWidth(),
        3: IntrinsicColumnWidth(),
      },
      children: rows,
    );
  }

  static double _share(double v, double most) => most <= 0 ? 0 : (v / most).clamp(0.0, 1.0);

  TableRow _row(SetEntry s, {required String tag, required double share}) {
    final ordinary = s.setType == SetType.normal;
    final isBest = best != null && identical(s, best);
    final isTop = top != null && identical(s, top);
    final strong = KText.numSmall.copyWith(
      fontSize: 14,
      height: 1.25,
      fontWeight: ordinary ? FontWeight.w600 : FontWeight.w500,
      color: ordinary ? KColor.textPrimary : KColor.textSecondary,
    );
    final quiet = KText.numSmall.copyWith(fontSize: 12, height: 1.25, fontWeight: FontWeight.w500, color: KColor.textMuted);
    final effort = showEffort && s.rpe != null ? 'RPE ${amount(s.rpe!)}' : null;
    final reps = repsText(s);
    final spoken = [
      ordinary ? 'Set $tag' : tag,
      loadText(s),
      if (reps.isNotEmpty) reps,
      ?effort,
      if (isBest) 'new best',
    ].join(', ');
    const pad = EdgeInsets.symmetric(vertical: 6);

    return TableRow(
      children: [
        // The row is one sentence to a screen reader; the cells are for eyes.
        Semantics(
          container: true,
          label: spoken,
          excludeSemantics: true,
          child: Padding(
            padding: pad.copyWith(right: KSpacing.md),
            child: Text(tag, style: ordinary ? quiet : KText.caption.copyWith(height: 1.25)),
          ),
        ),
        ExcludeSemantics(
          child: Padding(padding: pad, child: Text(loadText(s), textAlign: TextAlign.end, style: strong)),
        ),
        ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KSpacing.md),
            child: LoadBar(
              share: share,
              color: isBest
                  ? KColor.ember
                  : KColor.ink.withValues(alpha: isTop ? 1 : ordinary ? 0.42 : 0.24),
            ),
          ),
        ),
        ExcludeSemantics(
          child: Padding(
            padding: pad,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (reps.isNotEmpty) Text(reps, textAlign: TextAlign.end, style: strong),
                if (effort != null) Text(effort, textAlign: TextAlign.end, style: quiet),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A thin bar on a hairline: how heavy this set was against the heaviest.
/// It grows once from the left (slow); at its end state under reduced motion.
class LoadBar extends StatelessWidget {
  const LoadBar({super.key, required this.share, required this.color});
  final double share;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 6,
        width: double.infinity,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: share),
          duration: KMotion.of(context, KMotion.slow),
          curve: KMotion.emphasizedCurve,
          builder: (context, v, _) => CustomPaint(
            painter: _BarOnHairlinePainter(share: v, color: color, track: KColor.fg.withValues(alpha: 0.12)),
          ),
        ),
      );
}

class _BarOnHairlinePainter extends CustomPainter {
  _BarOnHairlinePainter({required this.share, required this.color, required this.track});
  final double share;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final w = share <= 0 ? 0.0 : math.max(size.height, size.width * share);
    // From the bar's end on, so the hairline never shows through the bar.
    if (w < size.width) canvas.drawLine(Offset(w, y), Offset(size.width, y), Paint()..color = track);
    if (w <= 0) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, w, size.height), Radius.circular(size.height / 2)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_BarOnHairlinePainter old) => old.share != share || old.color != color || old.track != track;
}

// ─── The trend ────────────────────────────────────────────────────────────────

/// Where a lift stands, in one line, over its last sessions as a line whose
/// end is ember when this one was a new best. Touch or drag sideways to read a session: the
/// line of text (above the finger) becomes that session's date, value and
/// set. A vertical swipe still scrolls the page.
class LiftTrend extends StatefulWidget {
  const LiftTrend({super.key, required this.history});
  final LiftHistory history;

  /// Sessions on the line. More would crowd the points on a phone.
  static const int window = 10;

  @override
  State<LiftTrend> createState() => _LiftTrendState();
}

class _LiftTrendState extends State<LiftTrend> {
  static const double _height = 60;

  int? _picked;
  bool _dragging = false;

  void _read(LiftHistory h, double dx, double width) {
    final pts = KSparklinePainter.layout([for (final p in h.points) p.value], Size(width, _height));
    var nearest = 0;
    for (var i = 1; i < pts.length; i++) {
      if ((pts[i].dx - dx).abs() < (pts[nearest].dx - dx).abs()) nearest = i;
    }
    if (nearest == _picked) return;
    KHaptics.select();
    setState(() => _picked = nearest);
  }

  void _release() {
    _dragging = false;
    if (_picked != null && mounted) setState(() => _picked = null);
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.history.last(LiftTrend.window);
    final picked = _picked;
    final p = picked == null || picked >= h.points.length ? null : h.points[picked];
    final style = KText.caption.copyWith(fontSize: 13, height: 1.35, color: KColor.textSecondary, fontFeatures: const [FontFeature.tabularFigures()]);

    final line = Padding(
      padding: const EdgeInsets.only(top: KSpacing.md),
      child: Text(
        unbroken(p == null
            ? widget.history.summary()
            : '${dayMonth(p.date)}: ${_lower(h.valueText(p))}, ${liftText(p.set)}'),
        style: p == null ? style : style.copyWith(color: KColor.textPrimary),
      ),
    );
    final values = [for (final p in h.points) p.value];
    // A flat run draws a level line that says nothing "steady since 9 Nov"
    // hasn't said already.
    if (h.points.length < 2 || values.reduce(math.max) - values.reduce(math.min) < 0.05) return line;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        line,
        const SizedBox(height: KSpacing.xs),
        LayoutBuilder(
          builder: (context, box) => Listener(
            onPointerUp: (_) => _release(),
            onPointerCancel: (_) => _release(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapDown: (d) => _read(h, d.localPosition.dx, box.maxWidth),
              onTapCancel: () => scheduleMicrotask(() {
                // A drag that just won keeps the readout.
                if (!_dragging) _release();
              }),
              onHorizontalDragStart: (d) {
                _dragging = true;
                _read(h, d.localPosition.dx, box.maxWidth);
              },
              onHorizontalDragUpdate: (d) => _read(h, d.localPosition.dx, box.maxWidth),
              onHorizontalDragEnd: (_) => _release(),
              onHorizontalDragCancel: _release,
              child: CustomPaint(
                foregroundPainter: _CursorPainter(
                  at: p == null ? null : KSparklinePainter.layout(values, Size(box.maxWidth, _height))[picked!],
                  color: KColor.fg.withValues(alpha: 0.32),
                  dot: KColor.ink,
                  ring: KColor.card,
                ),
                // Ember for the point this session set; on a lift that keeps
                // improving, a mark on every point would mark nothing.
                child: KSparkline(values: values, marks: h.records.where((i) => i == values.length - 1).toSet(), height: _height),
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String _lower(String s) => s[0].toLowerCase() + s.substring(1);
}

/// The session under the finger: a hairline and its point, drawn larger.
class _CursorPainter extends CustomPainter {
  _CursorPainter({required this.at, required this.color, required this.dot, required this.ring});
  final Offset? at;
  final Color color, dot, ring;

  @override
  void paint(Canvas canvas, Size size) {
    final p = at;
    if (p == null) return;
    canvas
      ..drawLine(Offset(p.dx, 0), Offset(p.dx, size.height), Paint()..color = color)
      ..drawCircle(p, 8, Paint()..color = ring)
      ..drawCircle(p, 6, Paint()..color = dot);
  }

  @override
  bool shouldRepaint(_CursorPainter old) => old.at != at || old.color != color || old.dot != dot || old.ring != ring;
}
