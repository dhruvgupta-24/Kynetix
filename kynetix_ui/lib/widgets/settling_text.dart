import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../ui/k_motion.dart';

// ─── SettlingText ─────────────────────────────────────────────────────────────
// Text that is still being written: the words that just arrived come up from
// clear to full ink instead of blinking into place, so an answer reads as being
// said rather than pasted in chunks.
//
// Moment declaration
//   trigger: the text under this grew since the last layout
//   change:  only the new letters fade up; nothing moves and nothing is laid
//            out differently, so the finished reply can replace it unseen
//   duration role: standard, eased out
//   haptic:  none
//   reduced motion: the words are simply there
//
// It reads the laid-out text itself, so it works over anything that ends in
// RenderParagraphs (markdown included) and never changes what a screen reader
// gets. Between arrivals no ticker runs and no layer is used.
class SettlingText extends StatefulWidget {
  const SettlingText({super.key, required this.child});
  final Widget child;

  @override
  State<SettlingText> createState() => _SettlingTextState();
}

class _SettlingTextState extends State<SettlingText> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _clock = _Clock();
  Duration _base = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) => _clock.now = _base + elapsed);
    _clock.onBusy = () {
      if (!mounted || _ticker.isActive) return;
      _base = _clock.now;
      _ticker.start();
    };
    _clock.onIdle = () {
      if (_ticker.isActive) _ticker.stop();
    };
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Settle(
        clock: _clock,
        fade: KMotion.of(context, KMotion.standard),
        child: widget.child,
      );
}

class _Clock extends ChangeNotifier {
  Duration _now = Duration.zero;
  Duration get now => _now;
  set now(Duration v) {
    _now = v;
    notifyListeners();
  }

  VoidCallback? onBusy;
  VoidCallback? onIdle;
}

class _Settle extends SingleChildRenderObjectWidget {
  const _Settle({required this.clock, required this.fade, required super.child});
  final _Clock clock;
  final Duration fade;

  @override
  _RenderSettle createRenderObject(BuildContext context) => _RenderSettle(clock, fade);

  @override
  void updateRenderObject(BuildContext context, _RenderSettle renderObject) => renderObject.fade = fade;
}

/// Letters [from, to) of the text, which arrived at [born].
class _Arrival {
  _Arrival(this.from, this.to, this.born);
  int from, to;
  final Duration born;
}

class _RenderSettle extends RenderProxyBox {
  _RenderSettle(this._clock, this.fade);

  final _Clock _clock;
  Duration fade;

  final List<_Arrival> _arrivals = [];
  final List<RenderParagraph> _paragraphs = [];
  int _known = 0;

  static final Paint _veil = Paint()..blendMode = BlendMode.dstOut;
  static final Paint _plain = Paint();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _clock.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _clock.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    _paragraphs.clear();
    var total = 0;
    void visit(RenderObject o) {
      if (o is RenderParagraph) {
        _paragraphs.add(o);
        total += _length(o);
      } else {
        o.visitChildren(visit);
      }
    }

    visitChildren(visit);
    if (total == _known) return;
    if (total < _known) {
      // A finished paragraph was handed over, or a mark like ** closed: what
      // is still settling keeps its distance from the end.
      final by = total - _known;
      for (final a in _arrivals) {
        a.from = math.max(0, a.from + by);
        a.to = math.max(0, a.to + by);
      }
      _arrivals.removeWhere((a) => a.to <= a.from);
    } else if (fade > Duration.zero) {
      _arrivals.add(_Arrival(_known, total, _clock.now));
      SchedulerBinding.instance.addPostFrameCallback((_) => _clock.onBusy?.call());
    }
    _known = total;
  }

  static int _length(RenderParagraph p) => p.text.toPlainText(includeSemanticsLabels: false).length;

  double _clear(_Arrival a) {
    if (fade == Duration.zero) return 0;
    final t = ((_clock.now - a.born).inMicroseconds / fade.inMicroseconds).clamp(0.0, 1.0);
    return 1 - Curves.easeOut.transform(t);
  }

  /// How far the newest letters have come up, 0 to 1 (for tests).
  @visibleForTesting
  double get debugNewest => _arrivals.isEmpty ? 1 : 1 - _clear(_arrivals.last);

  @override
  void paint(PaintingContext context, Offset offset) {
    _arrivals.removeWhere((a) => _clear(a) <= 0);
    final child = this.child;
    // A child with layers of its own can't be drawn into one of ours.
    if (_arrivals.isEmpty || child == null || child.needsCompositing) {
      if (_arrivals.isEmpty) SchedulerBinding.instance.addPostFrameCallback((_) => _rest());
      super.paint(context, offset);
      return;
    }
    context.canvas.saveLayer((offset & size).inflate(4), _plain);
    super.paint(context, offset);
    for (final a in _arrivals) {
      _veil.color = Color.fromRGBO(0, 0, 0, _clear(a));
      var start = 0;
      for (final p in _paragraphs) {
        final n = _length(p);
        final from = math.max(a.from - start, 0);
        final to = math.min(a.to - start, n);
        start += n;
        if (from >= to) continue;
        final at = offset + MatrixUtils.transformPoint(p.getTransformTo(this), Offset.zero);
        for (final box in p.getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to))) {
          context.canvas.drawRect(box.toRect().shift(at), _veil);
        }
      }
    }
    context.canvas.restore();
  }

  void _rest() {
    if (_arrivals.isEmpty) _clock.onIdle?.call();
  }
}
