import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';

// ─── FastDial ─────────────────────────────────────────────────────────────────
// A fast on a 24-hour clock: midnight at the top, noon at the bottom. The
// groove is the whole fast from when it started to when it ends, ink fills it
// as the hours pass, and the bright dot is now. You read when you can eat off
// the clock itself, not only how long is left.
//
// Before a fast starts the same groove shows where one would sit if it began
// now. A fast of a full day or more goes all the way round.

/// Where [t] sits on the dial, in turns from midnight (0 to 1).
double dialTurn(DateTime t) => (t.hour + t.minute / 60 + t.second / 3600) / 24;

class FastDial extends StatelessWidget {
  const FastDial({
    super.key,
    required this.start,
    required this.end,
    required this.now,
    required this.size,
    this.running = true,
    this.stroke = 10,
    this.child,
  });

  final DateTime start, end, now;
  final double size;

  /// False for a fast that has not begun: the groove alone, no fill, no dot.
  final bool running;
  final double stroke;

  /// What sits in the middle.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final whole = end.difference(start).inSeconds / Duration.secondsPerDay;
    final done = running ? (now.difference(start).inSeconds / Duration.secondsPerDay).clamp(0.0, math.max(whole, 0.0)) : 0.0;
    final numbers = size >= 150;
    return SizedBox.square(
      dimension: size,
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          // Sweeps out from the start once, then follows the clock.
          tween: Tween(begin: 0, end: 1),
          duration: KMotion.of(context, KMotion.slow),
          curve: KMotion.emphasizedCurve,
          builder: (context, t, child) => CustomPaint(
            painter: _DialPainter(
              from: dialTurn(start),
              whole: math.min(whole, 1) * t,
              done: math.min(done, 1) * t,
              running: running,
              stroke: stroke,
              ink: KColor.ink,
              track: KColor.track,
              tick: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.22),
              hour: KColor.fg.withValues(alpha: KColor.isDark ? 0.42 : 0.5),
              ground: KColor.card,
              label: numbers ? KText.caption.copyWith(fontSize: 11, color: KColor.textMuted) : null,
              scaler: MediaQuery.textScalerOf(context),
            ),
            child: child,
          ),
          child: child == null ? null : Center(child: child),
        ),
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  _DialPainter({
    required this.from,
    required this.whole,
    required this.done,
    required this.running,
    required this.stroke,
    required this.ink,
    required this.track,
    required this.tick,
    required this.hour,
    required this.ground,
    required this.label,
    required this.scaler,
  });

  /// Turns from midnight, and lengths in turns.
  final double from, whole, done;
  final bool running;
  final double stroke;
  final Color ink, track, tick, hour, ground;
  final TextStyle? label;
  final TextScaler scaler;

  static const _names = {0: '12 am', 6: '6 am', 12: '12 pm', 18: '6 pm'};

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outer = size.shortestSide / 2;
    // The fast rides the rim; the clock face sits inside it.
    final r = outer - stroke / 2 - 2;
    final big = label != null;
    double angle(double turn) => turn * 2 * math.pi - math.pi / 2;
    Offset on(double turn, double radius) => c + Offset.fromDirection(angle(turn), radius);

    final face = r - stroke / 2 - (big ? 7 : 3);
    final tickPaint = Paint()..strokeCap = StrokeCap.round;
    for (var h = 0; h < 24; h++) {
      final main = h % 6 == 0;
      if (!big && !main) continue;
      tickPaint
        ..color = main ? hour : tick
        ..strokeWidth = main ? 1.6 : 1;
      canvas.drawLine(on(h / 24, face), on(h / 24, face - (main ? (big ? 7 : 4) : 4)), tickPaint);
    }
    final style = label;
    if (style != null) {
      // Never past 1.3x: the face has no room to grow, and the times are
      // written out in the card.
      final s = TextScaler.linear(math.min(scaler.scale(100) / 100, 1.3));
      _names.forEach((h, name) {
        final tp = TextPainter(text: TextSpan(text: name, style: style), textDirection: TextDirection.ltr, textScaler: s)..layout();
        final at = on(h / 24, face - 9 - (h % 12 == 0 ? tp.height / 2 : tp.width / 2 + 2));
        tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
      });
    }

    final rect = Rect.fromCircle(center: c, radius: r);
    Paint arc(Color color, double w) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w
      ..color = color;
    // A faint full rim, then the fast as a groove in it.
    canvas.drawCircle(c, r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = tick);
    if (whole > 0) canvas.drawArc(rect, angle(from), whole * 2 * math.pi, false, arc(track, stroke));
    if (!running) {
      // The end it would have: a small open mark.
      final e = on(from + whole, r);
      canvas.drawCircle(e, stroke * 0.32, Paint()..color = hour);
      return;
    }
    if (done > 0) canvas.drawArc(rect, angle(from), done * 2 * math.pi, false, arc(ink, stroke));
    final tip = on(from + done, r);
    canvas.drawCircle(tip, stroke * 0.5 + 3, Paint()..color = ground);
    canvas.drawCircle(tip, stroke * 0.5 + 0.5, Paint()..color = ink);
  }

  @override
  bool shouldRepaint(_DialPainter o) =>
      o.from != from ||
      o.whole != whole ||
      o.done != done ||
      o.running != running ||
      o.stroke != stroke ||
      o.ink != ink ||
      o.track != track ||
      o.ground != ground ||
      o.scaler != scaler;
}
