import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../config/app_theme.dart';

// ─── KThemeReveal ─────────────────────────────────────────────────────────────
// Theme switch as the logo's cut (the Shear: the wordmark cut through, top
// half set forward). When KThemeController is about to flip light / dark,
// the current frame is snapshotted, the new palette is applied underneath,
// and the snapshot is laid on top, split at the height of the last touch:
// the top half slides out to the left, the bottom half to the right
// (KMotion.emphasized, easeOut), uncovering the new theme along the cut.
// Then the snapshot is dropped.
//
// No flicker: the snapshot is in place in the same frame the new palette
// first paints. Cost: the same single snapshot as before, drawn twice
// (once per half, each clipped to a rectangle) while it moves; nothing runs
// when idle. Reduced motion, or a failed snapshot, switches instantly.

class KThemeReveal extends StatefulWidget {
  const KThemeReveal({super.key, required this.child});
  final Widget child;

  @override
  State<KThemeReveal> createState() => _KThemeRevealState();
}

class _KThemeRevealState extends State<KThemeReveal>
    with SingleTickerProviderStateMixin {
  static const _duration = KMotion.emphasized;

  final _boundary = GlobalKey();
  late final AnimationController _ctrl;
  late final CurvedAnimation _t;

  /// Last pointer-down, in global (= this widget's) coordinates.
  Offset? _tap;
  ui.Image? _image;

  /// Where the snapshot is cut: the height of the last touch.
  double _cutY = 0;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: _duration)
      ..addStatusListener(_onStatus);
    _t = CurvedAnimation(parent: _ctrl, curve: KMotion.easeOut);
    KThemeController.instance.beforeFlip = _capture;
  }

  @override
  void dispose() {
    if (KThemeController.instance.beforeFlip == _capture) {
      KThemeController.instance.beforeFlip = null;
    }
    _t.dispose();
    _ctrl.dispose();
    _image?.dispose();
    super.dispose();
  }

  void _onStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed) _drop();
  }

  void _drop() {
    final img = _image;
    if (img == null) return;
    if (mounted) setState(() => _image = null);
    img.dispose();
  }

  /// Snapshots the current frame and covers the screen with it, so the new
  /// palette can paint underneath. Returns once the cover is in place (the
  /// caller then applies the theme in the same frame).
  Future<void> _capture() async {
    if (!mounted || KMotion.reduced(context)) return;
    // A flip during a reveal: settle the old one first.
    _ctrl.stop();
    _drop();
    try {
      // Wait for a painted frame so the boundary is clean to read.
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
      final ro = _boundary.currentContext?.findRenderObject();
      if (ro is! RenderRepaintBoundary || !ro.hasSize) return;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final img = await ro.toImage(pixelRatio: dpr);
      if (!mounted) {
        img.dispose();
        return;
      }
      final size = ro.size;
      _cutY = (_tap ?? size.center(Offset.zero)).dy.clamp(0.0, size.height);
      setState(() => _image = img);
      _ctrl.forward(from: 0);
    } catch (_) {
      // No snapshot: the theme just switches.
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _tap = e.position,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(key: _boundary, child: widget.child),
          if (img != null)
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _ShearPainter(image: img, cutY: _cutY, t: _t),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The old frame cut at [cutY]: the top half slides out to the left, the
/// bottom half to the right, as [t] runs 0 to 1.
@visibleForTesting
CustomPainter debugShearPainter({required ui.Image image, required double cutY, required Animation<double> t}) =>
    _ShearPainter(image: image, cutY: cutY, t: t);

class _ShearPainter extends CustomPainter {
  _ShearPainter({required this.image, required this.cutY, required this.t})
      : super(repaint: t);

  final ui.Image image;
  final double cutY;
  final Animation<double> t;

  final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    final dx = size.width * t.value;
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final frame = Offset.zero & size;
    final cut = cutY.clamp(0.0, size.height);
    // Top half, out to the left.
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, cut));
    canvas.drawImageRect(image, src, frame.shift(Offset(-dx, 0)), _paint);
    canvas.restore();
    // Bottom half, out to the right.
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, cut, size.width, size.height - cut));
    canvas.drawImageRect(image, src, frame.shift(Offset(dx, 0)), _paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ShearPainter o) =>
      !identical(o.image, image) || o.cutY != cutY || o.t != t;
}
