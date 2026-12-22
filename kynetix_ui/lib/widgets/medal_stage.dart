import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../config/app_theme.dart';
import 'k_badge_medal.dart';

// ─── A medal in the hand ──────────────────────────────────────────────────────
// An earned medal, large, that answers a finger.
//
//   touch    it dips where it is pressed, the same frame
//   drag     it tilts about both axes, 1:1 at its surface, and the light
//            slides across the metal; dragged past edge-on it shows its back
//   flick    one full turn, starting at the finger's speed
//   tap      it turns over
//   let go   a spring settles it on the nearer side
//
// Moment declaration: landing
//   trigger: a flicked or turned-over medal coming to rest
//   haptic:  KHaptics.commit(), once, when the spring finishes (never while
//            it runs, never when a finger catches it first)
//   reduced motion: it lies still; a tap crossfades to the other side

/// Springs and thresholds, kept apart from the widget so they can be tested.
abstract final class MedalMotion {
  /// Settling after a tilt: quick, with a breath of give.
  static final rest = SpringDescription.withDampingRatio(mass: 1, stiffness: 150, ratio: 0.78);

  /// Carrying a full turn: soft, so the flick's own speed shows.
  static final spin = SpringDescription.withDampingRatio(mass: 1, stiffness: 30, ratio: 0.86);

  /// Turning over on a tap.
  static final flip = SpringDescription.withDampingRatio(mass: 1, stiffness: 70, ratio: 0.86);

  /// Close enough to call it still (radians, and radians a second).
  static const still = Tolerance(distance: 0.006, velocity: 0.06);

  /// The same for a full turn or a turn over: the last degree is invisible,
  /// and the buzz should land with what the eye sees.
  static const landed = Tolerance(distance: 0.015, velocity: 0.2);

  /// A release at least this fast (radians a second) is a flick.
  static const flick = 5.0;

  /// The fastest a flick may start, so a hard one can't fling past its turn.
  static const topSpeed = 22.0;

  /// How far it tips up or down under a finger before it resists.
  static const tipReach = 0.95;

  /// Which side is up: 0 the front, 1 the back.
  static int sideOf(double turn) => (turn / math.pi).round().isOdd ? 1 : 0;

  /// Tipping gives way less and less, so it never folds flat.
  static double softTip(double raw) => tipReach * _tanh(raw / tipReach);
  static double _tanh(double x) => (math.exp(2 * x) - 1) / (math.exp(2 * x) + 1);
}

class MedalStage extends StatefulWidget {
  const MedalStage({
    super.key,
    required this.id,
    required this.back,
    required this.semanticLabel,
    this.size = 232,
    this.greet,
    this.onTouched,
  });

  final String id;

  /// Engraved on the reverse.
  final MedalBack back;

  /// The medal in words; the side showing is added to it.
  final String semanticLabel;
  final double size;

  /// When this finishes (the page's own entrance), the medal rocks once, so
  /// it is clear it can be moved.
  final Animation<double>? greet;

  /// Called the first time it is touched.
  final VoidCallback? onTouched;

  @override
  State<MedalStage> createState() => MedalStageState();
}

class MedalStageState extends State<MedalStage> with TickerProviderStateMixin {
  // Radians. Turn: right is positive, and every half turn is a side. Tip:
  // down is positive, and 0 is upright. Made in initState, not on first use:
  // under reduced motion that first use would be dispose.
  late final AnimationController _turn, _tip;
  late MedalDie _die = MedalDie(widget.id, widget.size / 2 * 0.985);

  /// Where the medal was when the finger took hold.
  double _heldTurn = 0, _heldTip = 0;
  Offset _travel = Offset.zero;
  DateTime? _downAt;
  bool _moved = false;
  int _side = 0;
  bool _touched = false;
  bool _greeted = false;

  @visibleForTesting
  double get turn => _turn.value;
  @visibleForTesting
  double get tip => _tip.value;

  /// True while the back is up.
  bool get showsBack => _side == 1;

  double get _r => widget.size / 2;

  @override
  void initState() {
    super.initState();
    _turn = AnimationController.unbounded(vsync: this);
    _tip = AnimationController.unbounded(vsync: this);
    widget.greet?.addStatusListener(_onGreet);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.greet?.isCompleted ?? false) _onGreet(AnimationStatus.completed);
  }

  @override
  void didUpdateWidget(covariant MedalStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.size != widget.size) _die = MedalDie(widget.id, widget.size / 2 * 0.985);
    if (oldWidget.greet != widget.greet) {
      oldWidget.greet?.removeStatusListener(_onGreet);
      widget.greet?.addStatusListener(_onGreet);
    }
  }

  @override
  void dispose() {
    widget.greet?.removeStatusListener(_onGreet);
    _turn.dispose();
    _tip.dispose();
    super.dispose();
  }

  void _onGreet(AnimationStatus s) {
    if (s != AnimationStatus.completed || _greeted || _touched || !mounted || KMotion.reduced(context)) return;
    _greeted = true;
    _settle(_turn, 0, 6, MedalMotion.rest);
    _settle(_tip, 0, 2.2, MedalMotion.rest);
  }

  TickerFuture _settle(AnimationController c, double to, double speed, SpringDescription spring) => c.animateWith(
        SpringSimulation(spring, c.value, to, speed,
            tolerance: spring == MedalMotion.rest ? MedalMotion.still : MedalMotion.landed, snapToEnd: true),
      );

  // ── Finger

  void _down(DragDownDetails d) {
    if (!_touched) {
      _touched = true;
      widget.onTouched?.call();
    }
    _travel = Offset.zero;
    _moved = false;
    _downAt = DateTime.now();
    // Caught mid-turn: hold it exactly where it is.
    final caught = _turn.isAnimating || _tip.isAnimating;
    _turn.stop();
    _tip.stop();
    _heldTurn = _turn.value;
    _heldTip = _tip.value;
    if (caught) return;
    // It dips under the finger, away from the reader on the side pressed.
    final at = (d.localPosition - Offset(_r, _r)) / _r;
    _settle(_turn, _heldTurn + at.dx.clamp(-1.0, 1.0) * 0.16, 0, MedalMotion.rest);
    _settle(_tip, _heldTip + at.dy.clamp(-1.0, 1.0) * 0.16, 0, MedalMotion.rest);
  }

  void _drag(DragUpdateDetails d) {
    if (!_moved) {
      _moved = (_travel + d.delta).distance > 4;
      if (!_moved) {
        _travel += d.delta;
        return;
      }
      // Take over from the dip without a jump.
      _travel = Offset.zero;
      _turn.stop();
      _tip.stop();
      _heldTurn = _turn.value;
      _heldTip = _tip.value;
    }
    _travel += d.delta;
    _turn.value = _heldTurn + _travel.dx / _r;
    _tip.value = MedalMotion.softTip(_heldTip + _travel.dy / _r);
  }

  void _release(DragEndDetails d) {
    final held = _downAt == null ? Duration.zero : DateTime.now().difference(_downAt!);
    if (!_moved) {
      // A tap turns it over; a longer press just lets it back up.
      held < kLongPressTimeout ? turnOver() : _rest();
      return;
    }
    final v = d.velocity.pixelsPerSecond / _r;
    final across = v.dx.abs() >= v.dy.abs();
    final speed = (across ? v.dx : v.dy).clamp(-MedalMotion.topSpeed, MedalMotion.topSpeed);
    if (speed.abs() < MedalMotion.flick) return _rest(turnSpeed: v.dx, tipSpeed: v.dy);

    // One full turn from the side it was on, the way it was thrown.
    final home = _side * math.pi + (_heldTurn / (2 * math.pi)).round() * 2 * math.pi;
    if (across) {
      _settle(_tip, 0, 0, MedalMotion.rest);
      _land(_settle(_turn, home + speed.sign * 2 * math.pi, speed, MedalMotion.spin), _side);
    } else {
      _settle(_turn, home, 0, MedalMotion.rest);
      _land(_settle(_tip, speed.sign * 2 * math.pi, speed, MedalMotion.spin), _side);
    }
  }

  /// Settle on whichever side is nearer, carrying on a little the way it
  /// was moving.
  void _rest({double turnSpeed = 0, double tipSpeed = 0}) {
    final half = ((_turn.value + turnSpeed * 0.06) / math.pi).round();
    final side = half.isOdd ? 1 : 0;
    final over = side != _side;
    _settle(_tip, 0, tipSpeed, MedalMotion.rest);
    final done = _settle(_turn, half * math.pi, turnSpeed, MedalMotion.rest);
    if (over) {
      _land(done, side);
    }
  }

  /// Turn it over, as a tap does.
  void turnOver() {
    final to = 1 - _side;
    if (KMotion.reduced(context)) {
      setState(() => _side = to);
      return;
    }
    final half = (_turn.value / math.pi).round();
    _settle(_tip, 0, 0, MedalMotion.rest);
    final target = half.isOdd == (to == 1) ? half : half + 1;
    _land(_settle(_turn, target * math.pi, 0, MedalMotion.flip), to);
  }

  /// [run] ends with [side] up: say so now, buzz when it lands.
  void _land(TickerFuture run, int side) {
    if (side != _side) setState(() => _side = side);
    run.then((_) {
      if (!mounted) return;
      KHaptics.commit();
      // Same pose, smallest numbers.
      if (!_tip.isAnimating) _tip.value = 0;
      _turn.value = _side * math.pi;
    });
  }

  @override
  Widget build(BuildContext context) {
    final reduced = KMotion.reduced(context);
    final dark = KColor.isDark;
    final Widget medal;
    if (reduced) {
      medal = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: turnOver,
        child: AnimatedSwitcher(
          // Opacity only, so it is allowed under reduced motion.
          duration: KMotion.quick,
          child: CustomPaint(
            key: ValueKey(_side),
            size: Size.square(widget.size),
            painter: MedalPainter(id: widget.id, dark: dark, back: widget.back, forceBack: showsBack, die: _die),
          ),
        ),
      );
    } else {
      medal = RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _HoldRecognizer: GestureRecognizerFactoryWithHandlers<_HoldRecognizer>(
            () => _HoldRecognizer(debugOwner: this),
            (g) => g
              ..onDown = _down
              ..onUpdate = _drag
              ..onEnd = _release
              ..onCancel = _rest,
          ),
        },
        child: CustomPaint(
          size: Size.square(widget.size),
          willChange: true,
          painter: MedalPainter(id: widget.id, dark: dark, turn: _turn, tip: _tip, back: widget.back, die: _die),
        ),
      );
    }
    return Semantics(
      container: true,
      image: true,
      button: true,
      label: widget.semanticLabel,
      value: showsBack ? 'Back, engraved ${widget.back.spoken}' : 'Front',
      onTap: turnOver,
      onTapHint: 'turn it over',
      child: ExcludeSemantics(
        child: RepaintBoundary(child: SizedBox.square(dimension: widget.size, child: medal)),
      ),
    );
  }
}

/// Takes the medal the moment it is touched: a finger on it moves the medal,
/// never the page behind it. The rest of the page scrolls as usual.
class _HoldRecognizer extends PanGestureRecognizer {
  _HoldRecognizer({super.debugOwner}) {
    dragStartBehavior = DragStartBehavior.down;
    // A flick on something this small is short.
    minFlingDistance = 14;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }

  @override
  String get debugDescription => 'medal hold';
}
