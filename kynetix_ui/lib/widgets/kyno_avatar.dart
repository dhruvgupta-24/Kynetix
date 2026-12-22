import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';

/// What Kyno is doing, which sets its face and body.
enum KynoMood {
  /// Breathing, blinking, glancing around now and then.
  idle,

  /// The user is typing: eyes down toward the composer, leaning in.
  listening,

  /// Waiting on the model: eyes up and to the side, antenna pulsing.
  thinking,

  /// Streaming an answer: the mouth moves.
  talking,

  /// Good news (targets hit, a lift went up).
  happy,

  /// Something needs attention (protein missed all week).
  concerned,

  /// A record or a streak: one arm up in a flex.
  celebrate,

  /// Hello: a hand up, waving. A greeting, not a celebration.
  wave,
}

/// Kyno's character: a small rounded robot with a visor, two light-up eyes,
/// an antenna and a stubby body. It is drawn, not an image, so it follows the
/// theme (ink body, base visor, ember eyes) and costs a single painter.
///
/// Motion layers:
/// • ambient — breathing, antenna drift, talking and waving. Only when
///   ambient motion is on, and only while Kyno is doing something (any mood
///   but idle) or drawn large (80 and up), where it breathes three times and
///   rests: idle breathing at chat size moves a fraction of a pixel, so it
///   isn't worth a repaint every frame;
/// • blink   — every few seconds at random (and a glance now and then), and
///   once as the mood changes, the way people blink when they look up;
/// • mood    — a 460 ms blend from the last pose to the new one;
/// • gaze    — [gaze] points the eyes at something on the screen, and they
///   follow it as it moves.
/// With reduced motion Kyno holds the mood's pose, still and readable.
class KynoAvatar extends StatefulWidget {
  const KynoAvatar({
    super.key,
    this.size = 56,
    this.mood = KynoMood.idle,
    this.showBody = true,
    this.ambient = true,
    this.gaze,
  });

  /// Height of the whole figure (head only when [showBody] is false).
  final double size;
  final KynoMood mood;
  final bool showBody;

  /// Breathing, blinking and glancing. Off for small repeated faces (chat
  /// bylines), so a long chat never runs a ticker per message.
  final bool ambient;

  /// Where Kyno is looking, when it is at something: -1 to 1 across (left to
  /// right) and down (up to down). Null leaves the eyes to the mood.
  final Offset? gaze;

  /// Lets a widget test run the ambient motion, which `flutter test` turns
  /// off (as [KynoMark.debugForceAlive] does for the mark).
  @visibleForTesting
  static bool debugForceAlive = false;

  @override
  State<KynoAvatar> createState() => _KynoAvatarState();
}

class _KynoAvatarState extends State<KynoAvatar> with TickerProviderStateMixin {
  late final AnimationController _ambient =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));
  late final AnimationController _blink =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 150));
  late final AnimationController _blend =
      AnimationController(vsync: this, duration: KMotion.emphasized, value: 1);

  late _Pose _from = _target();
  late _Pose _to = _from;
  Curve _ease = KMotion.emphasizedCurve;
  Timer? _blinkTimer;
  Timer? _glanceTimer;
  double _glance = 0;
  final _rng = math.Random();

  /// The loop now running has no end (a mood, not idle breathing).
  bool _endless = false;

  bool get _motion =>
      widget.ambient && (KynoAvatar.debugForceAlive ? !KMotion.reduced(context) : KMotion.ambientAllowed(context));

  /// The per-frame loop: only while Kyno is doing something, or big enough
  /// for breathing to show.
  bool get _loop => _motion && (widget.mood != KynoMood.idle || widget.size >= 80);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAmbient();
  }

  void _syncAmbient() {
    if (_loop) {
      // At rest: three breaths each time something stirs it, then still. A
      // screen nobody is touching should not redraw all evening for a pixel
      // of movement; blinks and glances keep it alive.
      final endless = widget.mood != KynoMood.idle;
      if (!_ambient.isAnimating || endless != _endless) {
        _endless = endless;
        _ambient.repeat(count: endless ? null : 3);
      }
    } else if (_ambient.isAnimating || _ambient.value != 0) {
      _ambient
        ..stop()
        ..value = 0;
    }
    if (_motion) {
      if (!(_blinkTimer?.isActive ?? false)) _scheduleBlink();
      if (!(_glanceTimer?.isActive ?? false)) _scheduleGlance();
    } else {
      _blinkTimer?.cancel();
      _glanceTimer?.cancel();
      _blink.value = 0;
      _glance = 0;
    }
  }

  void _scheduleBlink() {
    _blinkTimer?.cancel();
    _blinkTimer = Timer(Duration(milliseconds: 2200 + _rng.nextInt(3800)), () async {
      if (!mounted || !_motion) return;
      await _blink.forward(from: 0);
      if (!mounted) return;
      await _blink.reverse();
      // Now and then a double blink, like a person.
      if (mounted && _rng.nextDouble() < 0.18) {
        await _blink.forward(from: 0);
        if (mounted) await _blink.reverse();
      }
      if (mounted) _scheduleBlink();
    });
  }

  void _scheduleGlance() {
    _glanceTimer?.cancel();
    _glanceTimer = Timer(Duration(milliseconds: 4000 + _rng.nextInt(5000)), () {
      if (!mounted || !_motion) return;
      if (widget.mood == KynoMood.idle) {
        setState(() => _glance = _glance == 0 ? (_rng.nextBool() ? 0.7 : -0.7) : 0);
      }
      _scheduleGlance();
    });
  }

  @override
  void didUpdateWidget(covariant KynoAvatar old) {
    super.didUpdateWidget(old);
    if (old.ambient != widget.ambient || old.mood != widget.mood || old.size != widget.size) {
      _syncAmbient();
    }
    final mood = old.mood != widget.mood;
    if (mood || old.gaze != widget.gaze) {
      _from = _currentPose();
      _to = _target();
      if (widget.mood != KynoMood.idle || widget.gaze != null) _glance = 0;
      if (mood && _motion && !_blink.isAnimating) {
        _blink.forward(from: 0).then((_) {
          if (mounted) _blink.reverse();
        });
      }
      // Following something is an answer to a finger, so the eyes move
      // sooner than the body changes mood.
      _ease = mood ? KMotion.emphasizedCurve : KMotion.easeOut;
      final d = KMotion.of(context, mood ? KMotion.emphasized : KMotion.standard);
      if (d == Duration.zero) {
        _blend.value = 1;
      } else {
        _blend
          ..duration = d
          ..forward(from: 0);
      }
    }
  }

  _Pose _target() {
    final pose = _Pose.of(widget.mood);
    final gaze = widget.gaze;
    return gaze == null ? pose : pose.lookingAt(gaze);
  }

  _Pose _currentPose() => _Pose.lerp(_from, _to, _ease.transform(_blend.value));

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _glanceTimer?.cancel();
    _ambient.dispose();
    _blink.dispose();
    _blend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aspect = widget.showBody ? 0.92 : 1.0;
    return Semantics(
      label: 'Kyno, ${_moodWord(widget.mood)}',
      image: true,
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.size * aspect,
          height: widget.size,
          child: AnimatedBuilder(
            animation: Listenable.merge([_ambient, _blink, _blend]),
            builder: (context, _) => CustomPaint(
              painter: _KynoPainter(
                pose: _currentPose(),
                phase: _ambient.value,
                blink: _blink.value,
                glance: _glance,
                showBody: widget.showBody,
                talking: widget.mood == KynoMood.talking,
                thinking: widget.mood == KynoMood.thinking,
                body: KColor.ink,
                // An ink body with a base-coloured visor and mouth, and ember
                // for the eyes, chest light and antenna: Bone and Graphite on
                // the dark theme, Ink and Paper on the light one.
                visor: KColor.onInk,
                eye: KColor.ember,
                accent: KColor.ember,
                shade: KColor.isDark ? KColor.bg : KColor.onInk,
                mouth: KColor.onInk,
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _moodWord(KynoMood m) => switch (m) {
        KynoMood.idle => 'ready',
        KynoMood.listening => 'listening',
        KynoMood.thinking => 'thinking',
        KynoMood.talking => 'answering',
        KynoMood.happy => 'pleased',
        KynoMood.concerned => 'concerned',
        KynoMood.celebrate => 'celebrating',
        KynoMood.wave => 'waving',
      };
}

/// A face-and-body pose; moods blend between these.
class _Pose {
  const _Pose({
    this.eyeOpen = 1,
    this.happy = 0,
    this.lookX = 0,
    this.lookY = 0,
    this.tilt = 0,
    this.brow = 0,
    this.armUp = 0,
    this.lean = 0,
    this.bounce = 0,
    this.wave = 0,
  });

  final double eyeOpen; // 0 closed … 1 open
  final double happy; // 0 round eyes … 1 "^ ^"
  final double lookX; // -1 left … 1 right
  final double lookY; // -1 up … 1 down
  final double tilt; // head tilt, radians
  final double brow; // 0 none … 1 worried brows
  final double armUp; // 0 down … 1 flexed
  final double lean; // forward lean, 0..1
  final double bounce; // vertical bob amplitude, 0..1
  final double wave; // raised hand swinging side to side, 0..1

  static _Pose of(KynoMood m) => switch (m) {
        KynoMood.idle => const _Pose(),
        KynoMood.listening => const _Pose(lookY: 0.8, lean: 1, tilt: 0.05),
        KynoMood.thinking => const _Pose(lookX: 0.7, lookY: -0.8, tilt: -0.1, eyeOpen: 0.85),
        KynoMood.talking => const _Pose(bounce: 0.35),
        KynoMood.happy => const _Pose(happy: 1, bounce: 0.6, tilt: 0.06),
        KynoMood.concerned => const _Pose(brow: 1, eyeOpen: 0.8, tilt: -0.06, lookY: 0.2),
        KynoMood.celebrate => const _Pose(happy: 1, armUp: 1, bounce: 1, tilt: 0.08),
        KynoMood.wave => const _Pose(happy: 0.7, armUp: 1, wave: 1, tilt: 0.05),
      };

  /// The same pose with its eyes on [at], the head turned a touch that way.
  _Pose lookingAt(Offset at) => _Pose(
        eyeOpen: eyeOpen,
        happy: happy,
        lookX: at.dx.clamp(-1.0, 1.0),
        lookY: at.dy.clamp(-1.0, 1.0),
        tilt: tilt + at.dx.clamp(-1.0, 1.0) * 0.05,
        brow: brow,
        armUp: armUp,
        lean: lean,
        bounce: bounce,
        wave: wave,
      );

  static double _l(double a, double b, double t) => a + (b - a) * t;

  static _Pose lerp(_Pose a, _Pose b, double t) => _Pose(
        eyeOpen: _l(a.eyeOpen, b.eyeOpen, t),
        happy: _l(a.happy, b.happy, t),
        lookX: _l(a.lookX, b.lookX, t),
        lookY: _l(a.lookY, b.lookY, t),
        tilt: _l(a.tilt, b.tilt, t),
        brow: _l(a.brow, b.brow, t),
        armUp: _l(a.armUp, b.armUp, t),
        lean: _l(a.lean, b.lean, t),
        bounce: _l(a.bounce, b.bounce, t),
        wave: _l(a.wave, b.wave, t),
      );

  @override
  bool operator ==(Object other) =>
      other is _Pose &&
      other.eyeOpen == eyeOpen &&
      other.happy == happy &&
      other.lookX == lookX &&
      other.lookY == lookY &&
      other.tilt == tilt &&
      other.brow == brow &&
      other.armUp == armUp &&
      other.lean == lean &&
      other.bounce == bounce &&
      other.wave == wave;

  @override
  int get hashCode => Object.hash(eyeOpen, happy, lookX, lookY, tilt, brow, armUp, lean, bounce, wave);
}

class _KynoPainter extends CustomPainter {
  _KynoPainter({
    required this.pose,
    required this.phase,
    required this.blink,
    required this.glance,
    required this.showBody,
    required this.talking,
    required this.thinking,
    required this.body,
    required this.visor,
    required this.eye,
    required this.accent,
    required this.shade,
    required this.mouth,
  });

  final _Pose pose;
  final double phase; // 0..1 ambient loop
  final double blink; // 0 open … 1 shut
  final double glance;
  final bool showBody;
  final bool talking;
  final bool thinking;
  final Color body, visor, eye, accent, shade, mouth;

  // Shared by every Kyno and reused every frame: painting is sequential and
  // each draw call records the paint's values at that moment, so nothing is
  // allocated per frame.
  static final Paint _fill = Paint()..isAntiAlias = true;
  static final Paint _stroke = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  static final Path _path = Path();

  Paint _filled(Color c) => _fill..color = c;

  Paint _stroked(Color c, double width) => _stroke
    ..color = c
    ..strokeWidth = width;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final tau = math.pi * 2;
    final breath = math.sin(phase * tau);
    final bob = math.sin(phase * tau * 2) * pose.bounce * h * 0.025;

    // Proportions: head is ~62% of the height with a body.
    final headH = showBody ? h * 0.6 : h * 0.82;
    final headW = showBody ? w * 0.86 : w * 0.86;
    final headTop = (showBody ? h * 0.1 : h * 0.14) + bob - pose.lean * h * 0.01;
    final cx = w / 2 + pose.lean * w * 0.015;

    // ── Body ────────────────────────────────────────────────────────────────
    if (showBody) {
      final bodyTop = headTop + headH * 0.94;
      final bodyW = w * 0.56 * (1 + breath * 0.012);
      final bodyH = h - bodyTop - h * 0.02;
      final bodyRect = RRect.fromRectAndCorners(
        Rect.fromLTWH(cx - bodyW / 2, bodyTop, bodyW, bodyH),
        topLeft: Radius.circular(bodyW * 0.32),
        topRight: Radius.circular(bodyW * 0.32),
        bottomLeft: Radius.circular(bodyW * 0.22),
        bottomRight: Radius.circular(bodyW * 0.22),
      );
      canvas.drawRRect(bodyRect, _filled(body));
      // Chest light: a small pill.
      final chest = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(cx, bodyTop + bodyH * 0.42), width: bodyW * 0.26, height: bodyH * 0.14),
        Radius.circular(bodyH),
      );
      canvas.drawRRect(chest, _filled(accent.withValues(alpha: 0.85)));

      // Arms: stubs at the sides; the right one flexes or waves up.
      final arm = _stroked(body, w * 0.11);
      final shoulderY = bodyTop + bodyH * 0.22;
      final lx = cx - bodyW / 2 - w * 0.02;
      final rx = cx + bodyW / 2 + w * 0.02;
      canvas.drawLine(Offset(lx, shoulderY), Offset(lx - w * 0.05, shoulderY + bodyH * 0.42), arm);
      final up = pose.armUp;
      final wiggle = up > 0 ? math.sin(phase * tau * 3) * 0.08 * up * (1 - pose.wave) : 0.0;
      // A wave swings the raised hand side to side, about twice a second.
      final swing = math.sin(phase * tau * 8) * pose.wave * w * 0.07;
      final elbow = Offset(rx + w * 0.06 * (1 - up) + w * 0.09 * up, shoulderY + bodyH * 0.42 * (1 - up) - bodyH * 0.05 * up);
      final hand = Offset(
        elbow.dx - w * 0.02 * up + swing,
        elbow.dy - bodyH * (0.42 + wiggle) * up,
      );
      canvas.drawLine(Offset(rx, shoulderY), elbow, arm);
      if (up > 0.02) {
        canvas.drawLine(elbow, Offset.lerp(elbow, hand, up)!, arm);
      }
    }

    // ── Head ────────────────────────────────────────────────────────────────
    canvas.save();
    final pivot = Offset(cx, headTop + headH);
    canvas.translate(pivot.dx, pivot.dy);
    canvas.rotate(pose.tilt + (thinking ? math.sin(phase * tau) * 0.03 : 0));
    canvas.translate(-pivot.dx, -pivot.dy);

    // Antenna
    final antennaBase = Offset(cx, headTop + headH * 0.02);
    final sway = math.sin(phase * tau) * w * 0.02;
    final antennaTip = Offset(cx + sway + glance * w * 0.02, headTop - headH * 0.16);
    canvas.drawLine(antennaBase, antennaTip, _stroked(body, math.max(1.2, w * 0.035)));
    final pulse = thinking ? (0.5 + 0.5 * math.sin(phase * tau * 4)) : 0.0;
    if (pulse > 0) {
      canvas.drawCircle(antennaTip, w * (0.06 + 0.05 * pulse), _filled(accent.withValues(alpha: 0.18 * pulse)));
    }
    canvas.drawCircle(antennaTip, w * 0.05, _filled(accent));

    // Head shell: a soft squircle.
    final headRect = Rect.fromCenter(
      center: Offset(cx, headTop + headH / 2),
      width: headW,
      height: headH * (1 + breath * 0.008),
    );
    final head = RRect.fromRectAndRadius(headRect, Radius.circular(headW * 0.34));
    canvas.drawRRect(head, _filled(body));

    // Visor
    final visorRect = Rect.fromCenter(
      center: Offset(cx, headRect.top + headH * 0.5),
      width: headW * 0.8,
      height: headH * 0.52,
    );
    final visorR = RRect.fromRectAndRadius(visorRect, Radius.circular(visorRect.height * 0.46));
    canvas.drawRRect(visorR, _filled(visor));
    // A thin rim so the visor reads as glass on either body colour.
    canvas.drawRRect(visorR, _stroked(shade.withValues(alpha: 0.14), math.max(0.8, w * 0.012)));

    // Eyes
    final lookX = (pose.lookX + glance).clamp(-1.0, 1.0);
    final eyeDx = visorRect.width * 0.1 * lookX;
    final eyeDy = visorRect.height * 0.14 * pose.lookY;
    final eyeGap = visorRect.width * 0.21;
    final eyeW = visorRect.width * 0.16;
    final eyeHFull = visorRect.height * 0.46;
    final open = (pose.eyeOpen * (1 - blink)).clamp(0.06, 1.0);
    for (final side in const [-1.0, 1.0]) {
      final c = Offset(visorRect.center.dx + side * eyeGap + eyeDx, visorRect.center.dy + eyeDy);
      if (pose.happy > 0.5) {
        // "^ ^": an upward arc.
        _path
          ..reset()
          ..moveTo(c.dx - eyeW * 0.6, c.dy + eyeHFull * 0.12)
          ..quadraticBezierTo(c.dx, c.dy - eyeHFull * 0.5 * pose.happy, c.dx + eyeW * 0.6, c.dy + eyeHFull * 0.12);
        canvas.drawPath(_path, _stroked(eye, eyeW * 0.42));
      } else {
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(center: c, width: eyeW, height: eyeHFull * open),
          Radius.circular(eyeW),
        );
        canvas.drawRRect(r, _filled(eye));
      }
      // Worried brows: short lines tilted toward the middle.
      if (pose.brow > 0.05) {
        final by = c.dy - eyeHFull * 0.62;
        final inner = Offset(c.dx - side * eyeW * 0.7, by + eyeHFull * 0.12 * pose.brow);
        final outer = Offset(c.dx + side * eyeW * 0.7, by - eyeHFull * 0.04 * pose.brow);
        canvas.drawLine(inner, outer, _stroked(eye.withValues(alpha: 0.9 * pose.brow), eyeW * 0.28));
      }
    }

    // Mouth: a short line under the visor, opening while talking.
    final mouthY = visorRect.bottom + (headRect.bottom - visorRect.bottom) * 0.48;
    final talk = talking ? (0.5 + 0.5 * math.sin(phase * tau * 9)).abs() : 0.0;
    final smile = pose.happy * headH * 0.04;
    final mouthW = headW * (0.16 + 0.04 * pose.happy);
    if (talk > 0.15) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, mouthY), width: mouthW, height: headH * 0.1 * talk),
          Radius.circular(headH),
        ),
        _filled(mouth),
      );
    } else {
      _path
        ..reset()
        ..moveTo(cx - mouthW / 2, mouthY)
        ..quadraticBezierTo(cx, mouthY + smile - pose.brow * headH * 0.03, cx + mouthW / 2, mouthY);
      canvas.drawPath(_path, _stroked(mouth, math.max(1.2, headH * 0.045)));
    }
    canvas.restore();
  }

  /// Repaints only when something visible changed: a parent rebuild with
  /// the same pose, phase and colours draws nothing new.
  @override
  bool shouldRepaint(covariant _KynoPainter old) =>
      old.pose != pose ||
      old.phase != phase ||
      old.blink != blink ||
      old.glance != glance ||
      old.showBody != showBody ||
      old.talking != talking ||
      old.thinking != thinking ||
      old.body != body ||
      old.visor != visor ||
      old.eye != eye ||
      old.accent != accent ||
      old.shade != shade ||
      old.mouth != mouth;
}
