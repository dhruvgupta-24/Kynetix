import 'package:flutter/material.dart';

import '../config/app_theme.dart';

/// The scan window: a dark camera scrim (in both themes, like any camera UI)
/// with a barcode-shaped hole cut in it, warm-white corner brackets, and an
/// ember sweep line while it is looking.
///
/// The sweep is decoration only. It runs when [scanning] and ambient motion is
/// allowed (off under reduced motion and in tests), and stops otherwise; the
/// frame reads the same without it.
///
/// Moment declaration: lock-on
///   trigger: a code is found (or typed), so [scanning] turns false
///   change:  the brackets close 4 px around the code and the sweep brakes to
///            a stop where it is; both open again when scanning resumes
///   duration role: quick (160 ms), easeOut
///   haptic:  none here; the scanner fires one selection tick on detection
///   reduced motion: the brackets jump to closed, no sweep at all
///
/// Three layers, each behind its own RepaintBoundary: the scrim never
/// repaints, the brackets only while they move, the sweep only while it
/// runs. Paths, paints and the sweep's gradient are built once per size.
class BarcodeViewfinder extends StatefulWidget {
  const BarcodeViewfinder({
    super.key,
    required this.window,
    required this.scanning,
  });

  /// The hole, in this widget's coordinates.
  final Rect window;
  final bool scanning;

  /// Shape of the window for a given screen: barcode-wide, a bit above
  /// centre so the thumb-side controls stay clear.
  static Rect windowFor(Size size) {
    final w = (size.width - 64).clamp(200.0, 340.0);
    final h = w * 0.62;
    final top = (size.height * 0.40 - h / 2).clamp(120.0, double.infinity);
    return Rect.fromLTWH((size.width - w) / 2, top, w, h);
  }

  /// How far each bracket moves in when the code is found.
  static const double lockInset = 4;

  @override
  State<BarcodeViewfinder> createState() => _BarcodeViewfinderState();
}

class _BarcodeViewfinderState extends State<BarcodeViewfinder>
    with TickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late final CurvedAnimation _sweepCurve =
      CurvedAnimation(parent: _sweep, curve: Curves.easeInOut);

  /// 0 open (looking), 1 closed on a code.
  late final AnimationController _lock = AnimationController(
    vsync: this,
    value: widget.scanning ? 0.0 : 1.0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSweep();
  }

  @override
  void didUpdateWidget(covariant BarcodeViewfinder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scanning == widget.scanning) return;
    _syncSweep();
    final d = KMotion.of(context, KMotion.quick);
    final target = widget.scanning ? 0.0 : 1.0;
    if (d == Duration.zero) {
      _lock.value = target;
    } else {
      _lock.animateTo(target, duration: d, curve: KMotion.easeOut);
    }
  }

  /// True while the line brakes to a stop after a lock-on.
  bool _braking = false;

  void _syncSweep() {
    final ambient = KMotion.ambientAllowed(context);
    if (widget.scanning && ambient) {
      // Picks up from wherever the line stopped (or is stopping).
      if (!_sweep.isAnimating || _braking) {
        _braking = false;
        _sweep.repeat(reverse: true);
      }
      return;
    }
    if (!_sweep.isAnimating || _braking) return;
    if (!ambient) {
      _sweep.stop();
      return;
    }
    // Locked on: the line brakes to a stop a touch further along, in the
    // direction it was going, instead of freezing mid-stride.
    _braking = true;
    final dir = _sweep.status == AnimationStatus.reverse ? -1.0 : 1.0;
    _sweep
        .animateTo(
          (_sweep.value + dir * 0.03).clamp(0.0, 1.0),
          duration: KMotion.quick,
          curve: KMotion.easeOut,
        )
        .whenCompleteOrCancel(() => _braking = false);
  }

  @override
  void dispose() {
    _sweepCurve.dispose();
    _sweep.dispose();
    _lock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = KPalette.dark;
    final window = widget.window;
    return ExcludeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: _ScrimPainter(
                window: window,
                scrim: p.bg.withValues(alpha: 0.66),
                hairline: p.fg.withValues(alpha: 0.22),
              ),
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              painter: _BracketsPainter(window: window, color: p.ink, lock: _lock),
            ),
          ),
          // The sweep is the only layer that moves for long, so it alone
          // repaints while looking.
          if (KMotion.ambientAllowed(context))
            RepaintBoundary(
              child: CustomPaint(
                painter: _SweepPainter(window: window, color: p.ember, t: _sweepCurve),
              ),
            ),
        ],
      ),
    );
  }
}

const double _radius = 22.0;
const double _arm = 30.0;
const double _stroke = 4.0;

/// The scrim with the window cut out, and the window's hairline. Static.
class _ScrimPainter extends CustomPainter {
  _ScrimPainter({required this.window, required this.scrim, required this.hairline})
      : _scrimPaint = Paint()..color = scrim,
        _linePaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = hairline;

  final Rect window;
  final Color scrim;
  final Color hairline;
  final Paint _scrimPaint;
  final Paint _linePaint;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(window, const Radius.circular(_radius));
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRRect(rrect),
      _scrimPaint,
    );
    canvas.drawRRect(rrect, _linePaint);
  }

  @override
  bool shouldRepaint(_ScrimPainter old) =>
      old.window != window || old.scrim != scrim || old.hairline != hairline;
}

/// The four corner brackets, [BarcodeViewfinder.lockInset] further in when
/// locked. Repaints only while [lock] moves.
class _BracketsPainter extends CustomPainter {
  _BracketsPainter({required this.window, required this.color, required this.lock})
      : _paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _stroke
          ..strokeCap = StrokeCap.round
          ..color = color,
        super(repaint: lock);

  final Rect window;
  final Color color;
  final Animation<double> lock;
  final Paint _paint;

  // The corners at rest, built once; locking only shifts them.
  late final List<Path> _corners = _build(window);

  static List<Path> _build(Rect w) {
    final l = w.left, t = w.top, r = w.right, b = w.bottom;
    Path corner(Offset a, Offset ctrl, Offset c) => Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, c.dx, c.dy);
    return [
      corner(Offset(l, t + _arm), Offset(l, t), Offset(l + _arm, t)),
      corner(Offset(r - _arm, t), Offset(r, t), Offset(r, t + _arm)),
      corner(Offset(r, b - _arm), Offset(r, b), Offset(r - _arm, b)),
      corner(Offset(l + _arm, b), Offset(l, b), Offset(l, b - _arm)),
    ];
  }

  // Which way each corner moves to close in: toward the window's middle.
  static const List<Offset> _inward = [
    Offset(1, 1),
    Offset(-1, 1),
    Offset(-1, -1),
    Offset(1, -1),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final d = BarcodeViewfinder.lockInset * lock.value;
    for (var i = 0; i < 4; i++) {
      if (d == 0) {
        canvas.drawPath(_corners[i], _paint);
        continue;
      }
      canvas.save();
      canvas.translate(_inward[i].dx * d, _inward[i].dy * d);
      canvas.drawPath(_corners[i], _paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_BracketsPainter old) =>
      old.window != window || old.color != color || old.lock != lock;
}

/// The sweep line. Its gradient runs across the window, so one shader serves
/// every height the line passes.
class _SweepPainter extends CustomPainter {
  _SweepPainter({required this.window, required this.color, required this.t})
      : _inset = window.deflate(14),
        super(repaint: t) {
    _paint.shader = LinearGradient(
      colors: [
        color.withValues(alpha: 0),
        color.withValues(alpha: 0.95),
        color.withValues(alpha: 0),
      ],
    ).createShader(_inset);
  }

  final Rect window;
  final Color color;
  final Animation<double> t;
  final Rect _inset;
  final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final y = _inset.top + _inset.height * t.value;
    canvas.drawRect(Rect.fromLTWH(_inset.left, y - 1, _inset.width, 2), _paint);
  }

  @override
  bool shouldRepaint(_SweepPainter old) =>
      old.window != window || old.color != color || old.t != t;
}
