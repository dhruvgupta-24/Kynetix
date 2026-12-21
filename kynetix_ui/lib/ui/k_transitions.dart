import 'dart:math' as math;
import 'package:animations/animations.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent, SwipeEdge;

import '../config/app_theme.dart';

// ─── Page transitions ─────────────────────────────────────────────────────────
// Signature navigation: a shared-axis X move. The new screen (with its own
// page colour) slides in 24 px from the trailing side while it fades up; the
// screen underneath drifts a little the other way and fades into its page
// colour. No zoom. 300 ms on KMotion.easeOut, so it answers the tap at once
// and lands softly. Applied globally through PageTransitionsTheme so every
// MaterialPageRoute gets it.
//
// Back runs its own curves, fixed for the whole run the way CurvedAnimation's
// reverseCurve is: the controllers run 1 -> 0, so each forward curve is
// flipped (KMotion.easeOut.flipped for the slides). The leaving screen is
// gone by halfway and the one underneath is back within 60%, so a pop moves
// from its first frame instead of sitting still and swapping at the end. A
// push interrupted by back keeps the curve it started with, so it reverses
// from where it is without a jump.
//
// Back gestures:
// * A finger dragged from the leading edge (28 dp strip) scrubs this same
//   transition 1:1 and commits past 35% or on a fling.
// * Android 14+ system back swipe (predictive back) shows Android's preview
//   instead: the page shrinks toward 90%, moves up to width / 20 - 8 with
//   the finger, rounds its corners to 28 and the page below shows fully
//   opaque. Releasing commits from wherever the finger let go (the page
//   keeps receding and fades out); cancelling eases it back. The engine
//   only forwards the gesture's progress when the manifest's <application>
//   sets android:enableOnBackInvokedCallback="true" and the activity
//   forwards it (MainActivity's PredictiveBackFlutterFragment does, since
//   FlutterFragment alone only reports the final back press). Without it,
//   back still pops, just without the preview.
//
// iOS and macOS keep the native Cupertino slide and its edge swipe-back.

const kPageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: KSharedAxisPageTransitionsBuilder(),
    TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    TargetPlatform.windows: KSharedAxisPageTransitionsBuilder(),
    TargetPlatform.linux: KSharedAxisPageTransitionsBuilder(),
    TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
  },
);

/// Reduced motion as the platform reports it, for the places that need a
/// duration before any BuildContext exists (route durations).
bool get _platformReducedMotion {
  final f = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
  return f.disableAnimations || f.reduceMotion;
}

/// Shared-axis X page transition with predictive back support.
class KSharedAxisPageTransitionsBuilder extends PageTransitionsBuilder {
  const KSharedAxisPageTransitionsBuilder();

  /// Travel of the incoming screen, in logical pixels.
  static const double shift = 24;

  @override
  Duration get transitionDuration =>
      _platformReducedMotion ? Duration.zero : KMotion.page;

  @override
  Duration get reverseTransitionDuration => _platformReducedMotion
      ? Duration.zero
      : KMotion.page - const Duration(milliseconds: 40);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (KMotion.reduced(context)) return child;
    return _KBackGestureDetector(
      route: route,
      child: KSharedAxisTransition(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        // While a finger drives the route, follow it linearly; curves would
        // make the screen lag, then jump, under the thumb.
        linear: route.popGestureInProgress,
        child: child,
      ),
    );
  }
}

/// The shared-axis X move on its own, for custom routes.
///
/// [animation] brings this screen in: it slides from +[shift] px and fades
/// up together with its page colour, so the screen underneath shows through
/// until it lands. [secondaryAnimation] moves it out of the way when another
/// screen covers it: the content drifts to -[shift]/2 px and fades into the
/// page colour, which stays opaque behind it, so whatever is below this
/// screen never shows through mid-transition.
///
/// Each animation gets a forward curve and a back curve, chosen once per run
/// (see [CurvedAnimation.reverseCurve]); [linear] follows the controller
/// as-is, for a finger scrubbing the route.
class KSharedAxisTransition extends StatefulWidget {
  const KSharedAxisTransition({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
    this.linear = false,
    this.shift = KSharedAxisPageTransitionsBuilder.shift,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;
  final bool linear;
  final double shift;

  // Incoming: most of the fade in the first 60%, so the new screen reads
  // almost at once; the slide uses the whole duration.
  static const _inFade = Interval(0, 0.6, curve: KMotion.easeOut);
  // Outgoing: gone by halfway, so two screens never read as a double
  // exposure.
  static const _outFade = Interval(0, 0.5, curve: KMotion.easeOut);

  // Back (both controllers run 1 -> 0): the same jobs in the other
  // direction. The slides land softly, the leaving screen is gone by halfway
  // and the screen underneath is back within 60%.
  static const _slideBack = FlippedCurve(KMotion.easeOut);
  static const _inFadeBack = FlippedCurve(_outFade);
  static const _outFadeBack = FlippedCurve(_inFade);

  @override
  State<KSharedAxisTransition> createState() => _KSharedAxisTransitionState();
}

class _KSharedAxisTransitionState extends State<KSharedAxisTransition> {
  // Created once per pair of animations, never per build: routes rebuild
  // their transitions every frame, and each CurvedAnimation holds a status
  // listener to remember which way its run started.
  late CurvedAnimation _inSlide;
  late CurvedAnimation _inOpacity;
  late CurvedAnimation _outSlide;
  late CurvedAnimation _outOpacity;
  late Animation<double> _outOpacityInverse;
  late Animation<double> _secondaryInverse;

  @override
  void initState() {
    super.initState();
    _bind();
    _backPreview.addListener(_onPreview);
  }

  void _onPreview() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant KSharedAxisTransition old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation || old.secondaryAnimation != widget.secondaryAnimation) {
      _unbind();
      _bind();
    }
  }

  @override
  void dispose() {
    _backPreview.removeListener(_onPreview);
    _unbind();
    super.dispose();
  }

  void _bind() {
    final a = widget.animation;
    final s = widget.secondaryAnimation;
    _inSlide = CurvedAnimation(parent: a, curve: KMotion.easeOut, reverseCurve: KSharedAxisTransition._slideBack);
    _inOpacity = CurvedAnimation(
      parent: a,
      curve: KSharedAxisTransition._inFade,
      reverseCurve: KSharedAxisTransition._inFadeBack,
    );
    _outSlide = CurvedAnimation(parent: s, curve: KMotion.easeOut, reverseCurve: KSharedAxisTransition._slideBack);
    _outOpacity = CurvedAnimation(
      parent: s,
      curve: KSharedAxisTransition._outFade,
      reverseCurve: KSharedAxisTransition._outFadeBack,
    );
    _outOpacityInverse = ReverseAnimation(_outOpacity);
    _secondaryInverse = ReverseAnimation(s);
  }

  void _unbind() {
    _inSlide.dispose();
    _inOpacity.dispose();
    _outSlide.dispose();
    _outOpacity.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final dir = rtl ? -1.0 : 1.0;
    final linear = w.linear;
    // A system back swipe is previewing: the page it drives draws Android's
    // preview instead of its slide and fade, and every page below it stays
    // fully opaque and still.
    final preview = _backPreview.value;
    final previewing = preview != null;
    final top = previewing && identical(preview.route.animation, w.animation);

    // Inner: this screen's content as the one being covered (it fades into
    // its own page colour). Outer: the whole screen, colour included, as the
    // one coming in. The tree shape never changes (curved, linear or
    // preview), so the page is never remounted; only opacity and
    // translation change per frame over the page's cached layer (routes
    // wrap pages in a RepaintBoundary).
    return _ShiftX(
      t: top ? kAlwaysCompleteAnimation : (linear ? w.animation : _inSlide),
      from: w.shift * dir,
      to: 0,
      child: FadeTransition(
        opacity: top ? kAlwaysCompleteAnimation : (linear ? w.animation : _inOpacity),
        child: _BackPreviewBox(
          animation: w.animation,
          preview: top ? preview : null,
          child: ColoredBox(
            color: KColor.bg,
            child: _ShiftX(
              t: previewing ? kAlwaysDismissedAnimation : (linear ? w.secondaryAnimation : _outSlide),
              from: 0,
              to: -w.shift / 2 * dir,
              child: FadeTransition(
                opacity: previewing
                    ? kAlwaysCompleteAnimation
                    : (linear ? _secondaryInverse : _outOpacityInverse),
                child: w.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Translates [child] horizontally from [from] to [to] logical pixels as [t]
/// runs 0 to 1, without rebuilding it: only this tiny widget rebuilds per
/// frame.
class _ShiftX extends AnimatedWidget {
  const _ShiftX({required Animation<double> t, required this.from, required this.to, required this.child})
    : super(listenable: t);

  final double from;
  final double to;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final v = (listenable as Animation<double>).value;
    return Transform.translate(offset: Offset(from + (to - from) * v, 0), child: child);
  }
}

/// A system back swipe (Android predictive back) previewing [route]: which
/// way the finger travels ([direction] +1 from the left edge, -1 from the
/// right) and, once released, the route's animation value at the commit.
@immutable
class _BackPreview {
  const _BackPreview(this.route, this.direction, {this.committedAt});
  final PageRoute<dynamic> route;
  final double direction;
  final double? committedAt;

  _BackPreview commit(double at) => _BackPreview(route, direction, committedAt: at);
}

/// The live preview, if any. One navigator gesture runs at a time.
final ValueNotifier<_BackPreview?> _backPreview = ValueNotifier<_BackPreview?>(null);

/// Android's predictive back preview for the page a system back swipe
/// drives (motion spec: developer.android.com/design/ui/mobile/guides/
/// patterns/predictive-back): it shrinks toward 90%, moves up to
/// width / 20 - 8 with the finger and rounds its corners to 28 (KRadius.xl)
/// as the gesture grows. After a commit it keeps receding from where the
/// finger let go and fades out. With no [preview] it is a plain pass-through
/// (identity transform, no clip, no opacity layer).
class _BackPreviewBox extends AnimatedWidget {
  const _BackPreviewBox({required Animation<double> animation, required this.preview, required this.child})
    : super(listenable: animation);

  final _BackPreview? preview;
  final Widget child;

  static const double minScale = 0.90;

  /// Corners reach their full radius over the first third of the gesture,
  /// so the page reads as a lifted card almost at once.
  static const double cornerRamp = 0.35;

  @override
  Widget build(BuildContext context) {
    final pv = preview;
    var scale = 1.0;
    var dx = 0.0;
    var radius = 0.0;
    var opacity = 1.0;
    if (pv != null) {
      final value = (listenable as Animation<double>).value.clamp(0.0, 1.0);
      final p = 1 - value;
      scale = 1 - (1 - minScale) * p;
      dx = pv.direction * (MediaQuery.sizeOf(context).width / 20 - 8) * p;
      radius = KRadius.xl.topLeft.x * (p / cornerRamp).clamp(0.0, 1.0);
      final at = pv.committedAt;
      if (at != null && at > 0) {
        opacity = 1 - KMotion.easeOut.transform((1 - value / at).clamp(0.0, 1.0));
      }
    }
    return Opacity(
      opacity: opacity,
      child: Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(scale, scale, 1)..setTranslationRaw(dx, 0, 0),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          clipBehavior: radius > 0 ? Clip.antiAlias : Clip.none,
          child: child,
        ),
      ),
    );
  }
}

/// Detects edge swipe back gestures and feeds them into [route] so that dragging
/// follows the user's thumb 1:1, scrubs the page transition smoothly, and either
/// commits or cancels on release. Also handles Android predictive back system events.
class _KBackGestureDetector extends StatefulWidget {
  const _KBackGestureDetector({required this.route, required this.child});

  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_KBackGestureDetector> createState() => _KBackGestureDetectorState();
}

class _KBackGestureDetectorState extends State<_KBackGestureDetector>
    with WidgetsBindingObserver {
  bool _systemActive = false;
  bool _touchActive = false;
  double _dragStartDx = 0.0;
  double _dragFraction = 0.0;
  VoidCallback? _pendingCommitCleanup;
  late HorizontalDragGestureRecognizer _recognizer;

  /// Waits for a system gesture's settle (commit or cancel) to finish, then
  /// ends the preview.
  AnimationStatusListener? _previewSettle;

  static const double _kBackGestureWidth = 28.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recognizer = HorizontalDragGestureRecognizer(debugOwner: this)
      ..onStart = _handleDragStart
      ..onUpdate = _handleDragUpdate
      ..onEnd = _handleDragEnd
      ..onCancel = _handleDragCancel;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _recognizer.dispose();
    if (_touchActive || _systemActive) {
      _touchActive = false;
      _systemActive = false;
      final nav = widget.route.navigator;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (nav != null && nav.mounted && nav.userGestureInProgress) {
          nav.didStopUserGesture();
        }
      });
    }
    final cleanup = _pendingCommitCleanup;
    if (cleanup != null) {
      _pendingCommitCleanup = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => cleanup());
    }
    _stopWatchingSettle();
    // The tree is locked during dispose; end this route's preview after it.
    if (identical(_backPreview.value?.route, widget.route)) {
      final route = widget.route;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(_backPreview.value?.route, route)) _backPreview.value = null;
      });
    }
    super.dispose();
  }

  void _stopWatchingSettle() {
    final listener = _previewSettle;
    if (listener == null) return;
    _previewSettle = null;
    widget.route.animation?.removeStatusListener(listener);
  }

  /// Ends the preview once the route has settled (back open after a
  /// cancel, or gone after a commit).
  void _endPreviewWhenSettled() {
    _stopWatchingSettle();
    final route = widget.route;
    final anim = route.animation;
    void end() {
      if (identical(_backPreview.value?.route, route)) _backPreview.value = null;
    }

    if (anim == null || !anim.isAnimating) {
      end();
      return;
    }
    late final AnimationStatusListener listener;
    listener = (AnimationStatus status) {
      if (status.isAnimating) return;
      anim.removeStatusListener(listener);
      if (identical(_previewSettle, listener)) _previewSettle = null;
      end();
    };
    _previewSettle = listener;
    anim.addStatusListener(listener);
  }

  // Touch drag gesture handlers (in-app edge swipe)

  void _handlePointerDown(PointerDownEvent event) {
    if (_systemActive || _touchActive || _pendingCommitCleanup != null || _previewSettle != null) return;
    if (widget.route.isCurrent && widget.route.popGestureEnabled) {
      _recognizer.addPointer(event);
    }
  }

  void _handleDragStart(DragStartDetails details) {
    if (_systemActive || _touchActive || _pendingCommitCleanup != null) return;
    if (!widget.route.isCurrent || !widget.route.popGestureEnabled) return;
    _touchActive = true;
    _dragStartDx = details.globalPosition.dx;
    _dragFraction = 0.0;
    // handleStartBackGesture sets progress to 1.0 and notifies Navigator once.
    widget.route.handleStartBackGesture(progress: 1.0);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!_touchActive) return;
    final width = context.size?.width ?? 360.0;
    if (width <= 0) return;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final currentDx = details.globalPosition.dx;
    final deltaX = isRtl ? (_dragStartDx - currentDx) : (currentDx - _dragStartDx);
    _dragFraction = (deltaX / width).clamp(0.0, 1.0);
    final progress = (1.0 - _dragFraction).clamp(0.0, 1.0);
    widget.route.handleUpdateBackGestureProgress(progress: progress);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (!_touchActive) return;
    _touchActive = false;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final velocityDx = details.velocity.pixelsPerSecond.dx * (isRtl ? -1.0 : 1.0);

    // If flung with positive velocity or pulled past 35% without opposite fling:
    final bool commit =
        velocityDx > 300 || (_dragFraction > 0.35 && velocityDx > -150);

    if (!commit) {
      // TransitionRoute.handleCancelBackGesture animates forward to 1.0 and
      // calls didStopUserGesture once settled.
      widget.route.handleCancelBackGesture();
      return;
    }

    _commitTouchBackGesture();
  }

  void _commitTouchBackGesture() {
    final route = widget.route;
    final nav = route.navigator;
    if (nav == null || !nav.mounted) return;

    // Pop directly instead of TransitionRoute.handleCommitBackGesture(), which
    // resets the route controller back to 1.0 and causes a snap-back flash.
    if (route.isCurrent) {
      nav.pop();
    }

    final anim = route.animation;
    if (anim != null && anim.isAnimating) {
      late final AnimationStatusListener statusListener;
      statusListener = (AnimationStatus status) {
        if (status == AnimationStatus.dismissed ||
            status == AnimationStatus.completed) {
          anim.removeStatusListener(statusListener);
          _pendingCommitCleanup = null;
          if (nav.mounted && nav.userGestureInProgress) {
            nav.didStopUserGesture();
          }
        }
      };
      _pendingCommitCleanup = () {
        anim.removeStatusListener(statusListener);
        if (nav.mounted && nav.userGestureInProgress) {
          nav.didStopUserGesture();
        }
      };
      anim.addStatusListener(statusListener);
    } else if (nav.userGestureInProgress) {
      nav.didStopUserGesture();
    }
  }

  void _handleDragCancel() {
    if (!_touchActive) return;
    _touchActive = false;
    widget.route.handleCancelBackGesture();
  }

  // System predictive back handlers (Android 14+ platform events)

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (_touchActive) return false;
    final route = widget.route;
    if (backEvent.isButtonEvent ||
        !route.isCurrent ||
        !route.popGestureEnabled) {
      return false;
    }
    _systemActive = true;
    _stopWatchingSettle();
    _backPreview.value = _BackPreview(route, backEvent.swipeEdge == SwipeEdge.right ? -1.0 : 1.0);
    route.handleStartBackGesture(progress: 1 - backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_systemActive) return;
    widget.route.handleUpdateBackGestureProgress(
      progress: 1 - backEvent.progress,
    );
  }

  @override
  void handleCancelBackGesture() {
    if (!_systemActive) return;
    _systemActive = false;
    // Eases back open (and ends the user gesture once there).
    widget.route.handleCancelBackGesture();
    _endPreviewWhenSettled();
  }

  @override
  void handleCommitBackGesture() {
    if (!_systemActive) return;
    _systemActive = false;
    // Not route.handleCommitBackGesture(): in Flutter 3.41 it restarts the
    // reverse from the upper bound (routes.dart, _handleDragEnd), which
    // snaps the page back to fully shown and replays the whole pop. Pop
    // from wherever the finger let go instead, as the edge swipe does.
    final at = widget.route.animation?.value ?? 1.0;
    final preview = _backPreview.value;
    if (preview != null && identical(preview.route, widget.route)) {
      _backPreview.value = preview.commit(at);
    }
    _commitTouchBackGesture();
    _endPreviewWhenSettled();
  }

  @override
  Widget build(BuildContext context) {
    assert(debugCheckHasDirectionality(context));
    final double dragAreaWidth = switch (Directionality.of(context)) {
      TextDirection.rtl => MediaQuery.paddingOf(context).right,
      TextDirection.ltr => MediaQuery.paddingOf(context).left,
    };
    final double edgeStripWidth = math.max(dragAreaWidth, _kBackGestureWidth);

    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (!widget.route.isFirst)
          PositionedDirectional(
            start: 0.0,
            width: edgeStripWidth,
            top: 0.0,
            bottom: 0.0,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handlePointerDown,
            ),
          ),
      ],
    );
  }
}

/// Route for screens that behave like a raised layer (composer, editors,
/// full-screen pickers): rises from the bottom with a soft fade.
PageRoute<T> kRiseRoute<T>({
  required WidgetBuilder builder,
  bool fullscreenDialog = false,
}) {
  final reduced = _platformReducedMotion;
  return PageRouteBuilder<T>(
    fullscreenDialog: fullscreenDialog,
    opaque: true,
    pageBuilder: (ctx, anim, sec) => builder(ctx),
    transitionDuration: reduced ? Duration.zero : KMotion.sheetDuration,
    reverseTransitionDuration: reduced
        ? Duration.zero
        : KMotion.page - const Duration(milliseconds: 40),
    transitionsBuilder: (ctx, anim, sec, child) {
      if (KMotion.reduced(ctx)) return child;
      return _RiseTransition(animation: anim, child: child);
    },
  );
}

/// [kRiseRoute]'s move: rises 8% on the sheet spring while it fades up; on
/// the way back it drops away (KMotion.accelerate run backwards lands
/// softly) and is gone by halfway. The curves are chosen once per run, so a
/// push interrupted by back reverses from where it is instead of jumping to
/// the other curve.
class _RiseTransition extends StatefulWidget {
  const _RiseTransition({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  static const _fade = Interval(0, 0.5, curve: KMotion.easeOut);

  @override
  State<_RiseTransition> createState() => _RiseTransitionState();
}

class _RiseTransitionState extends State<_RiseTransition> {
  late CurvedAnimation _rise;
  late CurvedAnimation _fade;
  late Animation<Offset> _offset;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(covariant _RiseTransition old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation) {
      _unbind();
      _bind();
    }
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  void _bind() {
    _rise = CurvedAnimation(parent: widget.animation, curve: KMotion.sheetCurve, reverseCurve: KMotion.accelerate);
    _fade = CurvedAnimation(
      parent: widget.animation,
      curve: _RiseTransition._fade,
      reverseCurve: const FlippedCurve(_RiseTransition._fade),
    );
    _offset = _rise.drive(Tween(begin: const Offset(0, 0.08), end: Offset.zero));
  }

  void _unbind() {
    _rise.dispose();
    _fade.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _fade, child: SlideTransition(position: _offset, child: widget.child));
}

/// Route that fades through (no spatial relationship): auth to app, etc.
PageRoute<T> kFadeThroughRoute<T>({required WidgetBuilder builder}) {
  final reduced = _platformReducedMotion;
  return PageRouteBuilder<T>(
    pageBuilder: (ctx, anim, sec) => builder(ctx),
    transitionDuration: reduced
        ? Duration.zero
        : KMotion.page + const Duration(milliseconds: 60),
    reverseTransitionDuration: reduced
        ? Duration.zero
        : KMotion.page - const Duration(milliseconds: 40),
    transitionsBuilder: (ctx, anim, sec, child) {
      if (KMotion.reduced(ctx)) return child;
      return FadeThroughTransition(
        animation: anim,
        secondaryAnimation: sec,
        fillColor: KColor.bg,
        child: child,
      );
    },
  );
}
