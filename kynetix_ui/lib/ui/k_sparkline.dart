import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';

// ─── Smooth lines ─────────────────────────────────────────────────────────────
// One curve for every line in the app. It is a monotone cubic
// (Fritsch-Carlson tangents): smooth, passes through every reading, and never
// rises above or dips below the readings either side of it, so a line can't
// suggest a value nobody logged.

/// A smooth path through [pts], whose x must rise from one to the next.
Path kSmoothPath(List<Offset> pts) {
  final path = Path();
  if (pts.isEmpty) return path;
  path.moveTo(pts.first.dx, pts.first.dy);
  final n = pts.length;
  if (n == 1) return path;
  if (n == 2) return path..lineTo(pts.last.dx, pts.last.dy);

  final dx = List<double>.filled(n - 1, 0);
  final slope = List<double>.filled(n - 1, 0);
  for (var i = 0; i < n - 1; i++) {
    dx[i] = math.max(1e-6, pts[i + 1].dx - pts[i].dx);
    slope[i] = (pts[i + 1].dy - pts[i].dy) / dx[i];
  }
  final m = List<double>.filled(n, 0);
  m[0] = slope[0];
  m[n - 1] = slope[n - 2];
  for (var i = 1; i < n - 1; i++) {
    // Flat at a turning point; otherwise the harmonic mean of the slopes.
    if (slope[i - 1] * slope[i] <= 0) continue;
    final w1 = 2 * dx[i] + dx[i - 1];
    final w2 = dx[i] + 2 * dx[i - 1];
    m[i] = (w1 + w2) / (w1 / slope[i - 1] + w2 / slope[i]);
  }
  for (var i = 0; i < n - 1; i++) {
    final h = dx[i] / 3;
    path.cubicTo(
      pts[i].dx + h, pts[i].dy + m[i] * h,
      pts[i + 1].dx - h, pts[i + 1].dy - m[i + 1] * h,
      pts[i + 1].dx, pts[i + 1].dy,
    );
  }
  return path;
}

/// A small line that draws itself once, its end dot riding the tip.
///
/// [marks] are indexes worth pointing at (a best, a record): each lands as an
/// ember dot when the line reaches it. Everything else is ink, over a faint
/// wash. A decoration beside figures that say the same in words, unless
/// [semanticLabel] is given.
class KSparkline extends StatelessWidget {
  const KSparkline({
    super.key,
    required this.values,
    this.height = 44,
    this.color,
    this.strokeWidth = 2,
    this.wash = true,
    this.marks = const {},
    this.semanticLabel,
    this.duration = KMotion.slow,
  });

  final List<double> values;
  final double height;
  final Color? color;
  final double strokeWidth;
  final bool wash;
  final Set<int> marks;
  final String? semanticLabel;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? KColor.ink;
    final chart = SizedBox(
      height: height,
      width: double.infinity,
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: KMotion.of(context, duration),
          curve: KMotion.emphasizedCurve,
          builder: (context, t, _) => CustomPaint(
            painter: KSparklinePainter(
              values: values,
              t: t,
              ink: ink,
              mark: KColor.ember,
              surface: KColor.card,
              strokeWidth: strokeWidth,
              wash: wash,
              marks: marks,
            ),
          ),
        ),
      ),
    );
    return semanticLabel == null
        ? ExcludeSemantics(child: chart)
        : Semantics(label: semanticLabel, excludeSemantics: true, child: chart);
  }
}

class KSparklinePainter extends CustomPainter {
  KSparklinePainter({
    required this.values,
    required this.t,
    required this.ink,
    required this.mark,
    required this.surface,
    this.strokeWidth = 2,
    this.wash = true,
    this.marks = const {},
  });

  final List<double> values;

  /// How much of the line is drawn, 0 to 1.
  final double t;
  final Color ink, mark, surface;
  final double strokeWidth;
  final bool wash;
  final Set<int> marks;

  static const _dot = 4.0;
  static const _ring = 2.0;

  /// Where each value sits. Room is left on every side for the end dot and
  /// its ring; a flat run sits on the middle line.
  static List<Offset> layout(List<double> values, Size size) {
    if (values.isEmpty) return const [];
    const pad = _dot + _ring;
    final lo = values.reduce(math.min);
    final hi = values.reduce(math.max);
    final w = size.width - 2 * pad;
    final h = size.height - 2 * pad;
    return [
      for (var i = 0; i < values.length; i++)
        Offset(
          pad + (values.length == 1 ? w : w * i / (values.length - 1)),
          pad + (hi - lo < 1e-9 ? h / 2 : h * (1 - (values[i] - lo) / (hi - lo))),
        ),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pts = layout(values, size);
    if (pts.isEmpty || t <= 0) return;
    if (pts.length == 1) {
      canvas.drawCircle(pts.first, _dot * t, Paint()..color = ink);
      return;
    }
    final metric = kSmoothPath(pts).computeMetrics().first;
    final drawn = metric.extractPath(0, metric.length * t);
    final tip = metric.getTangentForOffset(metric.length * t)?.position ?? pts.last;

    if (wash) {
      final area = Path.from(drawn)
        ..lineTo(tip.dx, size.height)
        ..lineTo(pts.first.dx, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [ink.withValues(alpha: 0.14), ink.withValues(alpha: 0)],
          ).createShader(Offset.zero & size),
      );
    }
    canvas.drawPath(
      drawn,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ink,
    );
    final ring = Paint()..color = surface;
    for (final i in marks) {
      if (i < 0 || i >= pts.length || pts[i].dx > tip.dx + 0.5) continue;
      canvas.drawCircle(pts[i], _dot + _ring, ring);
      canvas.drawCircle(pts[i], _dot, Paint()..color = mark);
    }
    if (t < 1 || !marks.contains(pts.length - 1)) {
      canvas.drawCircle(tip, _dot + _ring, ring);
      canvas.drawCircle(tip, _dot, Paint()..color = ink);
    }
  }

  @override
  bool shouldRepaint(KSparklinePainter old) =>
      old.t != t || old.values != values || old.ink != ink || old.mark != mark || old.surface != surface || old.marks != marks;
}
