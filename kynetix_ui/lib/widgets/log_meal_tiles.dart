import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';

// ─── The three ways to log ────────────────────────────────────────────────────
// Snap, describe, scan: tiles that show what they do. As the sheet opens each
// plays its little demonstration once (brackets lock on to a thali, a meal
// types itself, a line sweeps a barcode) and then rests, so nothing moves
// while you choose. With animations off they are simply finished.

class LogMealTiles extends StatefulWidget {
  const LogMealTiles({super.key, required this.onSnap, required this.onDescribe, required this.onScan});
  final VoidCallback onSnap, onDescribe, onScan;

  @override
  State<LogMealTiles> createState() => _LogMealTilesState();
}

class _LogMealTilesState extends State<LogMealTiles> with SingleTickerProviderStateMixin {
  late final AnimationController _play = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (KMotion.reduced(context)) {
      _play.value = 1;
    } else {
      _play.forward();
    }
  }

  @override
  void dispose() {
    _play.dispose();
    super.dispose();
  }

  /// This part of the play, 0 to 1, eased out.
  Animation<double> _part(double from, double to) =>
      CurvedAnimation(parent: _play, curve: Interval(from, to, curve: KMotion.easeOut));

  @override
  Widget build(BuildContext context) {
    final large = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.3;
    final describe = _Tile(
      title: 'Describe it',
      line: "Type it like you'd say it.",
      onTap: widget.onDescribe,
      art: _TypedMeal(progress: CurvedAnimation(parent: _play, curve: const Interval(0.2, 0.85))),
    );
    final scan = _Tile(
      title: 'Scan a barcode',
      line: 'Logs the exact pack.',
      onTap: widget.onScan,
      art: RepaintBoundary(
        child: CustomPaint(
          size: const Size(double.infinity, 40),
          painter: _BarcodePainter(
            CurvedAnimation(parent: _play, curve: const Interval(0.35, 0.95, curve: Curves.easeInOut)),
            ink: KColor.ink,
            line: KColor.ember,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Tile(
          title: 'Snap a meal',
          line: 'Kyno names each food on the plate and sizes it.',
          onTap: widget.onSnap,
          side: SizedBox(
            width: 116,
            height: 116,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _ThaliPainter(
                  brackets: _part(0.08, 0.4),
                  foods: _part(0.32, 0.85),
                  ink: KColor.ink,
                  dal: KColor.carbs,
                  plate: KColor.cardHigh,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: KSpacing.md),
        if (large) ...[describe, const SizedBox(height: KSpacing.md), scan]
        else
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: describe),
                const SizedBox(width: KSpacing.md),
                Expanded(child: scan),
              ],
            ),
          ),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.title, required this.line, required this.onTap, this.art, this.side});
  final String title, line;
  final VoidCallback onTap;

  /// Above the words, or beside them.
  final Widget? art, side;

  @override
  Widget build(BuildContext context) {
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: KText.bodyMedium.copyWith(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(line, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary, height: 1.35)),
      ],
    );
    return Pressable(
      onTap: onTap,
      scale: 0.975,
      borderRadius: KRadius.lg,
      semanticLabel: '$title. $line',
      child: Container(
        padding: const EdgeInsets.all(KSpacing.lg),
        decoration: KShade.surface(KRadius.lg),
        child: side != null
            ? Row(children: [Expanded(child: words), const SizedBox(width: KSpacing.md), side!])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [art!, const SizedBox(height: KSpacing.md), words],
              ),
      ),
    );
  }
}

/// A thali seen from above. The brackets close in on it, then each food takes
/// its tone as it is recognised.
class _ThaliPainter extends CustomPainter {
  _ThaliPainter({required this.brackets, required this.foods, required this.ink, required this.dal, required this.plate})
      : super(repaint: Listenable.merge([brackets, foods]));
  final Animation<double> brackets, foods;
  final Color ink, dal, plate;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final R = size.shortestSide / 2 - 9;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = ink.withValues(alpha: 0.42);
    canvas.drawCircle(c, R * 0.9, Paint()..color = plate);
    canvas.drawCircle(c, R * 0.9, line);
    canvas.drawCircle(c, R * 0.81, line..color = ink.withValues(alpha: 0.16));

    // Three katoris along the top, then rice, then roti in front.
    final items = <(Offset, double, Color)>[
      (c + Offset(-R * 0.45, -R * 0.24), R * 0.2, dal),
      (c + Offset(0, -R * 0.5), R * 0.2, ink.withValues(alpha: 0.5)),
      (c + Offset(R * 0.45, -R * 0.24), R * 0.2, ink.withValues(alpha: 0.82)),
      (c + Offset(R * 0.3, R * 0.3), R * 0.25, ink.withValues(alpha: 0.94)),
      (c + Offset(-R * 0.24, R * 0.3), R * 0.34, ink.withValues(alpha: 0.66)),
    ];
    for (var i = 0; i < items.length; i++) {
      final (at, r, color) = items[i];
      final t = ((foods.value - i * 0.14) / 0.44).clamp(0.0, 1.0);
      if (t > 0) canvas.drawCircle(at, r * (0.7 + 0.3 * t), Paint()..color = color.withValues(alpha: color.a * t));
      canvas.drawCircle(at, r, line..color = ink.withValues(alpha: 0.42));
      if (i == 4 && t > 0) {
        // The roti's char.
        final spot = Paint()..color = plate.withValues(alpha: 0.55 * t);
        for (final (dx, dy, k) in const [(-0.35, -0.3, 0.15), (0.3, -0.42, 0.1), (0.38, 0.22, 0.17), (-0.18, 0.42, 0.12), (0.02, -0.02, 0.09)]) {
          canvas.drawCircle(at + Offset(dx * r, dy * r), r * k, spot);
        }
      }
    }

    // Viewfinder corners, from a loose frame to a tight one.
    final b = brackets.value;
    final half = (R + 4) * (1.0 + 0.12 * (1 - b));
    final arm = R * 0.3;
    const curve = 7.0;
    final corner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..color = ink.withValues(alpha: 0.25 + 0.75 * b);
    for (final (sx, sy) in const [(-1, -1), (1, -1), (1, 1), (-1, 1)]) {
      final p = c + Offset(half * sx, half * sy);
      canvas.drawPath(
        Path()
          ..moveTo(p.dx - arm * sx, p.dy)
          ..lineTo(p.dx - curve * sx, p.dy)
          ..quadraticBezierTo(p.dx, p.dy, p.dx, p.dy - curve * sy)
          ..lineTo(p.dx, p.dy - arm * sy),
        corner,
      );
    }
  }

  @override
  bool shouldRepaint(_ThaliPainter o) => o.ink != ink || o.dal != dal || o.plate != plate;
}

/// "2 roti, dal" arriving letter by letter, the caret at its end.
class _TypedMeal extends StatelessWidget {
  const _TypedMeal({required this.progress});
  final Animation<double> progress;
  static const _meal = '2 roti, dal';

  @override
  Widget build(BuildContext context) {
    final style = KText.bodyMedium.copyWith(fontSize: 15);
    return Container(
      height: 40 * math.max(1, MediaQuery.textScalerOf(context).scale(10) / 10),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        gradient: KShade.sunken(KColor.card),
        borderRadius: KRadius.sm,
        border: Border.all(color: KColor.hairline),
      ),
      child: AnimatedBuilder(
        animation: progress,
        builder: (context, _) => Text.rich(
          TextSpan(children: [
            TextSpan(text: _meal.substring(0, (_meal.length * progress.value).round())),
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(width: 1.6, height: 17, margin: const EdgeInsets.only(left: 1.5), color: KColor.ember),
            ),
          ]),
          style: style,
          maxLines: 1,
        ),
      ),
    );
  }
}

/// Bars read left to right by one sweep of the scanner.
class _BarcodePainter extends CustomPainter {
  _BarcodePainter(this.sweep, {required this.ink, required this.line}) : super(repaint: sweep);
  final Animation<double> sweep;
  final Color ink, line;
  static const _bars = [2, 1, 1, 3, 1, 2, 1, 1, 2, 3, 1, 1, 3, 1, 2, 1, 1, 2, 2, 1, 3, 1];

  @override
  void paint(Canvas canvas, Size size) {
    // Each number is a bar's width in units, with a gap of about one between.
    final units = _bars.fold<int>(0, (s, b) => s + b) + (_bars.length - 1) * 1.25;
    final u = size.width / units;
    final at = size.width * sweep.value;
    var x = 0.0;
    final paint = Paint();
    for (final b in _bars) {
      paint.color = ink.withValues(alpha: x + b * u <= at ? 0.92 : 0.28);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, 3, math.max(1, b * u), size.height - 6), const Radius.circular(0.8)),
        paint,
      );
      x += (b + 1.25) * u;
    }
    final v = sweep.value;
    if (v > 0 && v < 1) {
      final fade = math.min(1.0, math.min(v, 1 - v) / 0.08);
      canvas.drawLine(Offset(at, 0), Offset(at, size.height), Paint()
        ..color = line.withValues(alpha: fade)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(_BarcodePainter o) => o.ink != ink || o.line != line;
}
