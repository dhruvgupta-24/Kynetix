import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';

// ─── Analytics charts ─────────────────────────────────────────────────────────
// The admin dashboard's figures, built to the data-viz rules within Graphite
// Ember's three colours:
//
// - One hue per chart. Ink carries the data; ember marks only the one thing
//   being pointed at (the day you tapped, an error count). There is no
//   categorical palette in this system, so parts are ranked bars with their
//   names written beside them, never colour-keyed slices.
// - Thin marks: columns at most 24 px with a 4 px rounded data end and a
//   2 px gap; hairline solid grid; a dashed 1.5 px reference line that ends in
//   its name and number.
// - Every chart can be read without colour or touch: a summary line, a
//   semantic label, and "See the numbers" (the table view).
// - Text wears text colours, never the data colour.

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// `22 Dec`.
String shortDate(DateTime d) => '${d.day} ${_months[d.month - 1]}';

/// `Tue 22 Dec`.
String dayDate(DateTime d) => '${_weekdays[d.weekday - 1]} ${shortDate(d)}';

/// A whole percentage, `0%` for a zero total.
String percent(num part, num whole) => whole <= 0 ? '0%' : '${(100 * part / whole).round()}%';

/// The smallest 1, 2 or 5 × 10^k at or above [v] (at least 1), so an axis
/// tops out at a clean number.
double niceCeil(num v) {
  if (v <= 1) return 1;
  final mag = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final m in [1, 2, 5, 10]) {
    if (m * mag >= v) return m * mag;
  }
  return 10 * mag;
}

String _compact(num v) {
  if (v >= 10000) return '${(v / 1000).toStringAsFixed(v >= 100000 ? 0 : 1)}K';
  return thousands(v.round());
}

// ── Section heading ─────────────────────────────────────────────────────────

class ASection extends StatelessWidget {
  const ASection(this.title, {super.key, this.caption, this.trailing});
  final String title;
  final String? caption;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 4, right: 4, top: KSpacing.xl, bottom: KSpacing.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(title, style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                  if (caption != null) ...[
                    const SizedBox(height: 2),
                    Text(caption!, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      );
}

// ── Change against the previous period ──────────────────────────────────────

/// `▲ 3 vs previous 30 days`. The arrow is ember when the move is bad and
/// ink when it is good; the words always say which way it went.
class ADelta extends StatelessWidget {
  const ADelta({super.key, required this.now, required this.before, required this.against, this.upIsGood = true, this.size = 12});
  final num now, before;
  final String against;
  final bool upIsGood;
  final double size;

  @override
  Widget build(BuildContext context) {
    final diff = now - before;
    final style = KText.caption.copyWith(fontSize: size, color: KColor.textSecondary);
    if (diff == 0) return Text('Same as $against', style: style);
    final up = diff > 0;
    final good = up == upIsGood;
    final shown = diff.abs() % 1 == 0 ? thousands(diff.abs()) : diff.abs().toStringAsFixed(1);
    return Semantics(
      label: '${up ? 'Up' : 'Down'} $shown on $against${good ? '' : ', worse'}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: size + 2, color: good ? KColor.ink : KColor.ember),
          const SizedBox(width: 2),
          Flexible(child: Text('$shown vs $against', maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
        ],
      ),
    );
  }
}

// ── Stat tile ───────────────────────────────────────────────────────────────

class AStatTile extends StatelessWidget {
  const AStatTile({super.key, required this.label, required this.value, this.caption, this.delta, this.onTap});
  final String label;
  final String value;
  final String? caption;
  final Widget? delta;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final card = KCard(
      padding: const EdgeInsets.fromLTRB(KSpacing.md, KSpacing.md, KSpacing.sm, KSpacing.md),
      borderRadius: KRadius.md,
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, maxLines: 2, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
            const SizedBox(height: 6),
            Text(value, maxLines: 1, style: KText.numMedium.copyWith(fontSize: 22)),
            if (caption != null) ...[
              const SizedBox(height: 2),
              Text(caption!, maxLines: 2, style: KText.caption.copyWith(fontSize: 11.5, color: KColor.textSecondary)),
            ],
            if (delta != null) ...[const SizedBox(height: 4), delta!],
          ],
        ),
      ),
    );
    if (onTap == null) return card;
    return Pressable(onTap: onTap, scale: 0.98, borderRadius: KRadius.md, child: card);
  }
}

/// Tiles two to a row, the rows equal height.
class AStatGrid extends StatelessWidget {
  const AStatGrid({super.key, required this.tiles, this.columns = 2});
  final List<Widget> tiles;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += columns) {
      if (i > 0) rows.add(const SizedBox(height: KSpacing.md));
      rows.add(IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var c = 0; c < columns; c++) ...[
              if (c > 0) const SizedBox(width: KSpacing.md),
              Expanded(child: i + c < tiles.length ? tiles[i + c] : const SizedBox.shrink()),
            ],
          ],
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }
}

// ── Hero figure ─────────────────────────────────────────────────────────────

class AHero extends StatelessWidget {
  const AHero({super.key, required this.value, required this.label, this.caption, this.delta});
  final String value;
  final String label;
  final String? caption;
  final Widget? delta;

  @override
  Widget build(BuildContext context) => KCard(
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.lg, KSpacing.lg, KSpacing.lg),
        child: MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary)),
              const SizedBox(height: 4),
              Text(value, style: KText.numDisplay.copyWith(fontSize: 52, height: 1.05)),
              if (caption != null) ...[
                const SizedBox(height: 4),
                Text(caption!, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted)),
              ],
              if (delta != null) ...[const SizedBox(height: 8), delta!],
            ],
          ),
        ),
      );
}

// ── Daily columns ───────────────────────────────────────────────────────────

/// One column a day on a clean axis. Tap or drag across to read a day; the
/// read day turns ember. "See the numbers" opens every day as a list.
class ADailyBars extends StatefulWidget {
  const ADailyBars({
    super.key,
    required this.title,
    required this.days,
    required this.values,
    required this.unit,
    this.unitPlural,
    this.readout,
    this.average = false,
    this.perDay = false,
    this.accent = false,
    this.height = 104,
  });

  /// What one column counts, for the summary and the numbers sheet.
  final String title;
  final List<DateTime> days;
  final List<num> values;

  /// Noun for one count (`meal`) and for several (`meals` by default).
  final String unit;
  final String? unitPlural;

  /// The line shown for a read day. Defaults to `<value> <unit>s`.
  final String Function(int index)? readout;

  /// Draw the period average as a dashed reference line.
  final bool average;

  /// Lead the summary with the daily average instead of the sum. For counts
  /// of people, where adding days up would count the same person again.
  final bool perDay;

  /// Columns in ember: the whole chart is the thing that needs attention.
  final bool accent;
  final double height;

  @override
  State<ADailyBars> createState() => _ADailyBarsState();
}

class _ADailyBarsState extends State<ADailyBars> {
  int? _sel;

  String _count(num v) => '${_compact(v)} ${v == 1 ? widget.unit : (widget.unitPlural ?? '${widget.unit}s')}';

  void _pick(double dx, double width) {
    final n = widget.values.length;
    if (n == 0 || width <= 0) return;
    final i = (dx / width * n).floor().clamp(0, n - 1);
    if (i != _sel) {
      KHaptics.select();
      setState(() => _sel = i);
    }
  }

  @override
  void didUpdateWidget(ADailyBars old) {
    super.didUpdateWidget(old);
    if (_sel != null && _sel! >= widget.values.length) _sel = null;
  }

  @override
  Widget build(BuildContext context) {
    final values = widget.values;
    final days = widget.days;
    final muted = KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted);
    if (values.isEmpty) {
      return SizedBox(height: widget.height, child: Center(child: Text('No days yet.', style: muted)));
    }
    final total = values.fold<num>(0, (s, v) => s + v);
    final peak = values.reduce(math.max);
    final avg = total / values.length;
    final top = niceCeil(peak);
    final sel = _sel;
    final plural = widget.unitPlural ?? '${widget.unit}s';
    final avgText = avg >= 10 ? avg.round().toString() : avg.toStringAsFixed(1);
    final line = sel != null
        ? '${dayDate(days[sel])} · ${widget.readout?.call(sel) ?? _count(values[sel])}'
        : widget.perDay
            ? '$avgText $plural a day on average · peak ${_compact(peak)}'
            : '${_count(total)} in ${values.length} ${values.length == 1 ? 'day' : 'days'} · peak ${_compact(peak)}';
    final today = DateUtils.dateOnly(DateTime.now());
    final lastIsToday = DateUtils.isSameDay(days.last, today);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 18,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: KText.caption.copyWith(
                fontSize: 12.5,
                color: sel == null ? KColor.textSecondary : KColor.textPrimary,
                fontWeight: sel == null ? FontWeight.w500 : FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        Semantics(
          container: true,
          label: '${widget.title}: ${widget.perDay ? '$avgText a day on average' : '${_count(total)} in ${values.length} days'}, peak ${_compact(peak)}, '
              '${lastIsToday ? 'today' : 'last day'} ${_compact(values.last)}.',
          excludeSemantics: true,
          child: LayoutBuilder(
            builder: (context, c) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                final n = values.length;
                final i = (d.localPosition.dx / c.maxWidth * n).floor().clamp(0, n - 1);
                if (i == _sel) {
                  setState(() => _sel = null);
                } else {
                  _pick(d.localPosition.dx, c.maxWidth);
                }
              },
              onHorizontalDragStart: (d) => _pick(d.localPosition.dx, c.maxWidth),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, c.maxWidth),
              child: CustomPaint(
                size: Size(c.maxWidth, widget.height),
                painter: _BarsPainter(
                  values: values,
                  top: top,
                  selected: sel,
                  bar: widget.accent ? KColor.ember : KColor.ink.withValues(alpha: 0.86),
                  pick: widget.accent ? KColor.ink : KColor.ember,
                  track: KColor.track,
                  grid: KColor.hairline,
                  labelBg: KColor.card,
                  refColor: KColor.textSecondary,
                  labelStyle: muted,
                  reference: widget.average && avg > 0 ? avg : null,
                  topLabel: _compact(top),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(shortDate(days.first), style: muted),
            const Spacer(),
            Text(lastIsToday ? 'Today' : shortDate(days.last), style: muted),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: KTextAction(
            'See the numbers',
            haptic: false,
            onTap: () => showNumbersSheet(
              context,
              title: widget.title,
              rows: [
                for (var i = values.length - 1; i >= 0; i--)
                  (DateUtils.isSameDay(days[i], today) ? 'Today' : dayDate(days[i]), widget.readout?.call(i) ?? _count(values[i])),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.top,
    required this.selected,
    required this.bar,
    required this.pick,
    required this.track,
    required this.grid,
    required this.labelBg,
    required this.refColor,
    required this.labelStyle,
    required this.reference,
    required this.topLabel,
  });

  final List<num> values;
  final double top;
  final int? selected;
  final Color bar, pick, track, grid, labelBg, refColor;
  final TextStyle labelStyle;
  final double? reference;
  final String topLabel;

  static const _labelBand = 14.0;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n == 0) return;
    final base = size.height;
    final plotTop = _labelBand;
    final plotH = base - plotTop;
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, plotTop + 0.5), Offset(size.width, plotTop + 0.5), gridPaint);
    canvas.drawLine(Offset(0, base - 0.5), Offset(size.width, base - 0.5), gridPaint);
    final tick = TextPainter(text: TextSpan(text: topLabel, style: labelStyle), textDirection: TextDirection.ltr)..layout();
    tick.paint(canvas, Offset(0, plotTop - tick.height - 1));

    final slot = size.width / n;
    final gap = math.max(2.0, slot * 0.3);
    final w = (slot - gap).clamp(1.0, 24.0);
    final r = math.min(4.0, w / 2);
    for (var i = 0; i < n; i++) {
      final x = slot * i + (slot - w) / 2;
      final v = values[i];
      if (v <= 0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x, base - 2, w, 2), Radius.circular(math.min(1.0, w / 2))),
          Paint()..color = i == selected ? pick : track,
        );
        continue;
      }
      final h = math.max(2.0, plotH * v / top);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(x, base - h, w, h),
          topLeft: Radius.circular(r),
          topRight: Radius.circular(r),
        ),
        Paint()..color = i == selected ? pick : bar,
      );
    }

    final ref = reference;
    if (ref != null) {
      final y = base - plotH * ref / top;
      final dash = Paint()
        ..color = refColor
        ..strokeWidth = 1.5;
      for (double x = 0; x < size.width; x += 10) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 6, size.width), y), dash);
      }
      final shown = ref >= 10 ? ref.round().toString() : ref.toStringAsFixed(1);
      final label = TextPainter(
        text: TextSpan(text: 'avg $shown', style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      // Above the line at the right end; below it when the line is too
      // close to the top label band.
      final ly = y - label.height - 2 < _labelBand ? y + 3 : y - label.height - 2;
      // Knocked out of the columns behind it so it stays readable.
      final lx = size.width - label.width;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(lx - 4, ly - 1, label.width + 6, label.height + 2), const Radius.circular(3)),
        Paint()..color = labelBg,
      );
      label.paint(canvas, Offset(lx, ly));
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.values != values ||
      old.top != top ||
      old.selected != selected ||
      old.bar != bar ||
      old.pick != pick ||
      old.track != track ||
      old.grid != grid ||
      old.reference != reference;
}

/// The table view behind a chart: every row, newest first.
Future<void> showNumbersSheet(BuildContext context, {required String title, required List<(String, String)> rows}) {
  return showKSheet<void>(
    context: context,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      builder: (context, controller) => Column(
        children: [
          const KDragHandle(),
          KSheetHeader(title),
          Expanded(
            child: ListView.separated(
              controller: controller,
              padding: EdgeInsets.fromLTRB(KSpacing.p, 0, KSpacing.p, KSpacing.xl + MediaQuery.paddingOf(context).bottom),
              itemCount: rows.length,
              separatorBuilder: (_, _) => const KHairline(),
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(child: Text(rows[i].$1, style: KText.body.copyWith(fontSize: 14))),
                      const SizedBox(width: KSpacing.sm),
                      Flexible(
                        child: Text(
                          rows[i].$2,
                          textAlign: TextAlign.end,
                          style: KText.bodyMedium.copyWith(fontSize: 14, fontFeatures: const [FontFeature.tabularFigures()]),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

// ── Meter rows ──────────────────────────────────────────────────────────────

/// A name, a thin bar and a figure. The bar is [value] out of [of]; the
/// figure says the same in words, so the bar is never the only signal.
class AMeterRow extends StatelessWidget {
  const AMeterRow({super.key, required this.label, required this.value, required this.of, this.figure, this.emphasis = false, this.tag});
  final String label;
  final num value, of;

  /// Defaults to `3 of 6`.
  final String? figure;

  /// Ember bar: the row the section is about.
  final bool emphasis;

  /// A short word after the label, such as `Latest`.
  final String? tag;

  @override
  Widget build(BuildContext context) {
    final share = of <= 0 ? 0.0 : (value / of).clamp(0.0, 1.0).toDouble();
    final zero = value <= 0;
    final text = figure ?? '${thousands(value)} of ${thousands(of)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                        text: label,
                        style: KText.bodyMedium.copyWith(fontSize: 14, color: zero ? KColor.textMuted : KColor.textPrimary),
                      ),
                      if (tag != null)
                        TextSpan(
                          text: '  $tag',
                          style: KText.caption.copyWith(fontSize: 11.5, fontWeight: FontWeight.w600, color: KColor.textSecondary),
                        ),
                    ]),
                  ),
                ),
                const SizedBox(width: KSpacing.sm),
                Text(
                  text,
                  style: KText.caption.copyWith(
                    fontSize: 12.5,
                    color: zero ? KColor.textMuted : KColor.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ExcludeSemantics(
              child: LayoutBuilder(
                builder: (context, c) => Stack(
                  children: [
                    Container(
                      height: 6,
                      decoration: BoxDecoration(color: KColor.track, borderRadius: BorderRadius.circular(3)),
                    ),
                    if (share > 0)
                      Container(
                        height: 6,
                        width: math.max(6, c.maxWidth * share),
                        decoration: BoxDecoration(
                          color: emphasis ? KColor.ember : KColor.ink.withValues(alpha: 0.86),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Parts of a whole as ranked meter rows, largest first, each with its
/// count and share. Zero parts sink to the bottom.
class ARankBars extends StatelessWidget {
  const ARankBars({super.key, required this.entries, this.emphasize});
  final List<(String, int)> entries;

  /// The label to draw in ember.
  final String? emphasize;

  @override
  Widget build(BuildContext context) {
    final total = entries.fold<int>(0, (s, e) => s + e.$2);
    final sorted = [...entries]..sort((a, b) => b.$2.compareTo(a.$2));
    final top = sorted.isEmpty ? 0 : sorted.first.$2;
    return Column(
      children: [
        for (final e in sorted)
          AMeterRow(
            label: e.$1,
            value: e.$2,
            of: top,
            figure: '${thousands(e.$2)} · ${percent(e.$2, total)}',
            emphasis: e.$1 == emphasize,
          ),
      ],
    );
  }
}

// ── Retention grid ──────────────────────────────────────────────────────────

/// One signup week per row, weeks after joining across. A cell is the share
/// of that week's people who used the app in that week of theirs, in one
/// ink ramp (more is stronger). A week that has not begun stays blank.
class ARetentionGrid extends StatefulWidget {
  const ARetentionGrid({super.key, required this.rows, this.weeks = 6});

  /// (signup week, people, cells by week k: (retained, eligible) or null).
  final List<(DateTime, int, List<(int, int)?>)> rows;
  final int weeks;

  @override
  State<ARetentionGrid> createState() => _ARetentionGridState();
}

class _ARetentionGridState extends State<ARetentionGrid> {
  (int, int)? _sel;

  Color _fill(double share) => KColor.ink.withValues(alpha: 0.08 + 0.80 * share);

  String _say(DateTime week, int k, (int, int) cell) =>
      'Joined week of ${shortDate(week)}, week $k: ${cell.$1} of ${cell.$2} came back (${percent(cell.$1, cell.$2)})';

  @override
  Widget build(BuildContext context) {
    final muted = KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted);
    final weeks = widget.weeks;
    final sel = _sel;
    String line = 'Tap a cell to read it.';
    if (sel != null && sel.$1 < widget.rows.length) {
      final row = widget.rows[sel.$1];
      final cell = sel.$2 - 1 < row.$3.length ? row.$3[sel.$2 - 1] : null;
      if (cell != null) line = _say(row.$1, sel.$2, cell);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          line,
          maxLines: 2,
          style: KText.caption.copyWith(
            fontSize: 12.5,
            color: sel == null ? KColor.textMuted : KColor.textPrimary,
            fontWeight: sel == null ? FontWeight.w400 : FontWeight.w600,
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        Row(
          children: [
            SizedBox(width: 72, child: Text('Joined', style: muted)),
            for (var k = 1; k <= weeks; k++) Expanded(child: Text('W$k', textAlign: TextAlign.center, style: muted)),
          ],
        ),
        const SizedBox(height: 4),
        for (var r = 0; r < widget.rows.length; r++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                SizedBox(
                  width: 72,
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: shortDate(widget.rows[r].$1), style: KText.body.copyWith(fontSize: 13)),
                      TextSpan(text: '  ${widget.rows[r].$2}', style: muted),
                    ]),
                    maxLines: 1,
                  ),
                ),
                for (var k = 1; k <= weeks; k++)
                  Expanded(child: _cell(r, k, k - 1 < widget.rows[r].$3.length ? widget.rows[r].$3[k - 1] : null)),
              ],
            ),
          ),
        const SizedBox(height: KSpacing.sm),
        Row(
          children: [
            Text('0%', style: muted),
            const SizedBox(width: 6),
            for (final s in const [0.0, 0.25, 0.5, 0.75, 1.0])
              Container(
                width: 18,
                height: 10,
                margin: const EdgeInsets.only(right: 2),
                decoration: BoxDecoration(color: _fill(s), borderRadius: BorderRadius.circular(2)),
              ),
            const SizedBox(width: 4),
            Flexible(child: Text('100% came back', style: muted)),
          ],
        ),
      ],
    );
  }

  Widget _cell(int r, int k, (int, int)? cell) {
    if (cell == null || cell.$2 == 0) return const SizedBox(height: 30);
    final share = cell.$1 / cell.$2;
    final selected = _sel == (r, k);
    final strong = share > 0.55;
    return Semantics(
      button: true,
      label: _say(widget.rows[r].$1, k, cell),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () {
          KHaptics.select();
          setState(() => _sel = selected ? null : (r, k));
        },
        child: Container(
          height: 30,
          margin: const EdgeInsets.all(1),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _fill(share),
            borderRadius: BorderRadius.circular(4),
            border: selected ? Border.all(color: KColor.ember, width: 2) : null,
          ),
          child: Text(
            percent(cell.$1, cell.$2),
            maxLines: 1,
            style: KText.caption.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: strong ? KColor.onInk : KColor.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Activity strip ──────────────────────────────────────────────────────────

/// Fourteen small cells, oldest first: how much someone used the app each
/// day, in one ink ramp. Decorative beside a row that says it in words.
class AActivityStrip extends StatelessWidget {
  const AActivityStrip({super.key, required this.counts, this.cell = 6});
  final List<int> counts;
  final double cell;

  @override
  Widget build(BuildContext context) {
    final peak = counts.isEmpty ? 0 : counts.reduce(math.max);
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final c in counts)
            Container(
              width: cell,
              height: cell + 4,
              margin: const EdgeInsets.only(left: 1.5),
              decoration: BoxDecoration(
                color: c <= 0 ? KColor.track : KColor.ink.withValues(alpha: 0.3 + 0.62 * (peak == 0 ? 0 : math.min(1, c / peak))),
                borderRadius: BorderRadius.circular(1.5),
              ),
            ),
        ],
      ),
    );
  }
}
