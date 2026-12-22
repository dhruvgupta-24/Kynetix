import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

// ─── KWhenSeen ────────────────────────────────────────────────────────────────

/// Builds with `seen: false` until the widget has scrolled into view on a
/// page that is showing, then with `seen: true` for good. A chart further
/// down draws itself when you reach it, not while nobody is looking; a tab
/// built hidden waits until it is opened.
///
/// Outside a scroll view it counts as in view at once.
class KWhenSeen extends StatefulWidget {
  const KWhenSeen({super.key, required this.builder, this.fraction = 0.82});

  final Widget Function(BuildContext context, bool seen) builder;

  /// Seen once the top edge is above this share of the viewport's height.
  final double fraction;

  @override
  State<KWhenSeen> createState() => _KWhenSeenState();
}

class _KWhenSeenState extends State<KWhenSeen> {
  bool _seen = false;
  bool _showing = true;
  ScrollPosition? _position;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seen) return;
    _showing = TickerMode.valuesOf(context).enabled;
    final p = Scrollable.maybeOf(context)?.position;
    if (p != _position) {
      _position?.removeListener(_check);
      _position = p?..addListener(_check);
    }
    if (_showing) WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (_seen || !_showing || !mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final p = _position;
    if (p != null && p.hasPixels && p.hasViewportDimension) {
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport != null) {
        final top = viewport.getOffsetToReveal(box, 0).offset - p.pixels;
        if (top > p.viewportDimension * widget.fraction) return;
      }
    }
    _position?.removeListener(_check);
    _position = null;
    setState(() => _seen = true);
  }

  @override
  void dispose() {
    _position?.removeListener(_check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _seen);
}
