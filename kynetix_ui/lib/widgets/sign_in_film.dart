import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../ui/k_rolling.dart';

// ─── The sign-in film ─────────────────────────────────────────────────────────
// What Kynetix does, shown instead of described: someone types a meal the way
// they'd say it, the numbers answer and today's rings advance; then a lift, and
// the line climbs to a new best. Large type is the picture. Everything on the
// stage is a real app piece (KRollingNumber, KDabbaRings, KSparklinePainter).
//
// Moment declaration
//   trigger: the sign-in screen is showing
//   change:  one thing moves at a time: the typing, the number, the line under
//            it, the picture, then a hold. As the numbers arrive the sentence
//            steps back, so there is one thing to look at.
//   loop:    two acts of about eight seconds, dissolving into each other. A
//            timer walks the shots, so a hold schedules no frames at all.
//   pauses:  while [paused] (the keyboard is up), while another route or sheet
//            is on top, under the launch intro, and in the background. It
//            carries on from the same shot.
//   haptic:  none; nobody touched anything.
//   off:     under reduced motion, with a screen reader on, and in tests: one
//            finished still.

/// The words and numbers on the stage. They are what the app itself says:
/// test/sign_in_film_test.dart runs the meal through the food table and the
/// set through the one rep max formula.
abstract final class SignInFilmScript {
  // Set as type, not left to chance: the break falls after a comma, and hard
  // spaces keep each food whole when large text needs a third line.
  static const meal = '2\u00A0roti, 1\u00A0katori\u00A0dal,\naloo\u00A0sabzi';
  static const mealKcal = 383;
  static const mealProtein = 14;

  static const lift = 'Bench press,\n60\u00A0kg\u00A0×\u00A08';
  static const liftKg = 60.0;
  static const liftReps = 8;
  static const liftMax = 76;
  static const best = 'New best estimated max';

  /// The estimated max after each earlier session, then today's.
  static const maxHistory = <double>[64, 66.5, 66, 69, 72, 76];
  static const lastSession = 5;

  /// The rings: a day on 2,200 kcal and 120 g of protein, before this meal
  /// (1,050 kcal and 58 g) and after it.
  static const kcalBefore = 1050 / 2200;
  static const kcalAfter = (1050 + mealKcal) / 2200;
  static const proteinBefore = 58 / 120;
  static const proteinAfter = (58 + mealProtein) / 120;

  /// All a screen reader hears: one sentence, never the stream.
  static const spoken = 'Type 2 roti, 1 katori dal, aloo sabzi and Kynetix logs 383 calories '
      'and 14 grams of protein. Log your bench press and it spots a new best.';
}

enum _Act { meal, lift }

/// One frame of the film: everything on the stage follows from it.
@immutable
class _Shot {
  const _Shot(
    this.act,
    this.hold, {
    this.typed = 0,
    this.caret = true,
    this.answer = false,
    this.detail = false,
    this.picture = false,
  });

  final _Act act;

  /// How long this shot stays before the next.
  final Duration hold;

  /// Letters on the page so far.
  final int typed;
  final bool caret;

  /// The big number, the line under it, and the picture's move.
  final bool answer, detail, picture;
}

/// The film's own pace. Slower than any interface token, because nobody is
/// waiting on it.
abstract final class _Pace {
  static const open = Duration(milliseconds: 520);
  static const blinkOff = Duration(milliseconds: 360);
  static const ready = Duration(milliseconds: 340);
  static const think = Duration(milliseconds: 480);
  static const roll = Duration(milliseconds: 900);
  static const afterRoll = Duration(milliseconds: 1150);
  static const afterDetail = Duration(milliseconds: 1000);
  static const sweep = Duration(milliseconds: 1200);
  static const hold = Duration(milliseconds: 4200);
  static const change = Duration(milliseconds: 900);

  /// A hand typing on a phone: a little uneven, a beat after a comma.
  static Duration key(String text, int i) {
    if (i >= text.length) return think;
    final c = text[i - 1];
    if (c == ',') return const Duration(milliseconds: 300);
    if (c == ' ' || c == '\u00A0' || c == '\n') return const Duration(milliseconds: 84);
    return Duration(milliseconds: 58 + (i * 7) % 5 * 7);
  }
}

List<_Shot> _script() => [
      for (final act in _Act.values) ...[
        _Shot(act, _Pace.open),
        _Shot(act, _Pace.blinkOff, caret: false),
        _Shot(act, _Pace.ready),
        for (var i = 1; i <= _sentenceOf(act).length; i++) _Shot(act, _Pace.key(_sentenceOf(act), i), typed: i),
        ...switch (act) {
          // Number, then protein, then the rings take it in.
          _Act.meal => [
              _Shot(act, _Pace.afterRoll, typed: 999, caret: false, answer: true),
              _Shot(act, _Pace.afterDetail, typed: 999, caret: false, answer: true, detail: true),
              _Shot(act, _Pace.hold, typed: 999, caret: false, answer: true, detail: true, picture: true),
            ],
          // Number, then the line climbs to it, then it gets its name.
          _Act.lift => [
              _Shot(act, _Pace.afterRoll, typed: 999, caret: false, answer: true),
              _Shot(act, _Pace.sweep, typed: 999, caret: false, answer: true, picture: true),
              _Shot(act, _Pace.hold, typed: 999, caret: false, answer: true, detail: true, picture: true),
            ],
        },
      ],
    ];

String _sentenceOf(_Act act) => act == _Act.meal ? SignInFilmScript.meal : SignInFilmScript.lift;

class SignInFilm extends StatefulWidget {
  const SignInFilm({super.key, this.paused = false, this.room = 1});

  /// Hold the current shot (the keyboard is up).
  final bool paused;

  /// How much height the page can spare: 1 for the full stage, 0 for the
  /// smallest, and anything between.
  final double room;

  /// Test seam: play the film under `flutter test`, where ambient motion is
  /// off. Reduced motion still wins.
  @visibleForTesting
  static bool debugPlay = false;

  @override
  State<SignInFilm> createState() => SignInFilmState();
}

@visibleForTesting
class SignInFilmState extends State<SignInFilm> with WidgetsBindingObserver {
  static final List<_Shot> _shots = _script();

  /// The finished meal: what shows whenever the film doesn't play.
  static final int _still = _shots.lastIndexWhere((s) => s.act == _Act.meal);

  int _i = 0;

  /// Counts acts shown, so each act's pieces start fresh.
  int _pass = 0;
  Timer? _next;
  bool _resumed = true;

  /// Whether the film may run at all here (false shows the still).
  bool _allowed = false;

  /// Where the film is, for tests.
  int get shot => _i;
  int get shotCount => _shots.length;
  bool get playing => _next?.isActive ?? false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant SignInFilm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _sync();
  }

  @override
  void dispose() {
    _next?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    // Not gated on accessibleNavigation: Android raises it as soon as any
    // accessibility service reads the screen (password managers, remote
    // support), not only a screen reader. A reader gets one fixed sentence
    // whatever the picture is doing.
    _allowed = !KMotion.reduced(context) &&
        (KMotion.ambientAllowed(context) || SignInFilm.debugPlay);
    final run = _allowed &&
        !widget.paused &&
        _resumed &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (!run) {
      _next?.cancel();
      _next = null;
    } else if (!playing) {
      _wait();
    }
  }

  void _wait() => _next = Timer(_shots[_i].hold, _advance);

  void _advance() {
    if (!mounted) return;
    setState(() {
      final from = _shots[_i].act;
      _i = (_i + 1) % _shots.length;
      if (_shots[_i].act != from) _pass++;
    });
    _wait();
  }

  @override
  Widget build(BuildContext context) {
    final shot = _shots[_allowed ? _i : _still];
    return Semantics(
      container: true,
      image: true,
      label: SignInFilmScript.spoken,
      excludeSemantics: true,
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, box) {
            final stage = _Stage.measure(context, box.maxWidth, widget.room);
            return SizedBox(
              height: stage.height,
              child: AnimatedSwitcher(
                duration: KMotion.of(context, _Pace.change),
                // The old act is gone before the new one arrives, so two
                // sentences are never on the page together.
                switchInCurve: const Interval(0.5, 1, curve: KMotion.easeOut),
                switchOutCurve: const Interval(0.55, 1, curve: Curves.easeInOut),
                layoutBuilder: (current, previous) => Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: [...previous, ?current],
                ),
                child: _ActView(
                  key: ValueKey(_allowed ? _pass : -1),
                  shot: shot,
                  stage: stage,
                  still: !_allowed,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ─── Stage ────────────────────────────────────────────────────────────────────

/// Where everything sits, worked out once from the width and the reader's
/// text size, so nothing on the stage shifts while the film runs. The
/// sentence hangs from the top left, the numbers stand at the bottom left,
/// and the picture fills the right, its rings running off the screen's edge.
@immutable
class _Stage {
  const _Stage({
    required this.width,
    required this.height,
    required this.words,
    required this.number,
    required this.label,
    required this.climb,
    required this.pictureLeft,
    required this.pictureSize,
  });

  final double width, height;

  /// Where the lift's line is drawn, from the stage's bottom left.
  final Rect climb;
  final TextStyle words, number, label;
  final double pictureLeft, pictureSize;

  /// The page's side margin, which the rings cross on their way off screen.
  static const _margin = KSpacing.xl;

  static _Stage measure(BuildContext context, double width, double room) {
    double fit(double small, double full) => small + (full - small) * room.clamp(0.0, 1.0);
    final scaler = MediaQuery.textScalerOf(context);
    final asked = scaler.scale(16) / 16;
    // Type this large is already readable, so it grows more gently than the
    // labels beside it (the way Android's own font scaling treats it).
    final gentle = 1 + (asked - 1) * 0.4;
    final words = KText.display.copyWith(
      fontSize: fit(27, 36) * gentle,
      height: 1.14,
      letterSpacing: fit(-0.7, -0.95),
      wordSpacing: fit(1, 2),
      fontWeight: FontWeight.w600,
    );
    final number = KText.numDisplay.copyWith(
      fontSize: fit(54, 78) * gentle,
      letterSpacing: fit(-2.3, -3.4),
      height: 1,
    );
    final base = KText.bodyMedium.copyWith(
      fontSize: fit(15, 17),
      height: 1.25,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.25,
      color: KColor.textSecondary,
    );

    Size size(String s, TextStyle st) {
      final p = TextPainter(
        text: TextSpan(text: s, style: st),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      final out = p.size;
      p.dispose();
      return out;
    }

    // The labels take the reader's full size, up to the longest one filling
    // the page's width.
    final label = base.copyWith(
      fontSize: base.fontSize! * math.min(asked, width / size(SignInFilmScript.best, base).width),
    );

    // The taller of the two sentences sets the stage, and the picture may
    // rise beside the last line only where that line leaves it room.
    var wordsH = 0.0;
    var lastTop = 0.0;
    var lastRight = 0.0;
    for (final act in _Act.values) {
      final p = TextPainter(
        text: TextSpan(text: _sentenceOf(act), style: words),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: width);
      final lines = p.computeLineMetrics();
      final last = lines.last;
      wordsH = math.max(wordsH, p.height);
      lastTop = math.max(lastTop, p.height - last.height);
      lastRight = math.max(lastRight, last.width);
      p.dispose();
    }

    final digits = size('${SignInFilmScript.mealKcal}', number);
    final unit = size('kcal', label);
    final detail = size('${SignInFilmScript.mealProtein} g protein', label);
    final numbersW = math.max(digits.width + 8 + unit.width, detail.width);
    final numbersH = digits.height + 6 + detail.height;

    var picture = fit(122, 188);
    // The screen's edge cuts the rings through the middle of the inner one: a
    // cut that only touches a ring looks like a mistake. At large text the
    // picture slides further off rather than into the numbers.
    final left = math.max(width + _margin - picture * 0.822, numbersW + KSpacing.lg);
    final top = lastRight + KSpacing.lg < left ? lastTop + 4 : wordsH + KSpacing.sm;
    final height = math.max(wordsH + fit(10, 22) + numbersH, top + picture);
    picture = math.min(picture, height - top);

    // The lift's line runs from beside its number to the right margin, and
    // stands on the words under it.
    final max = size('${SignInFilmScript.liftMax}', number).width + 8 + size('kg', label).width;
    final climb = Rect.fromLTRB(
      max + KSpacing.lg,
      detail.height + 8,
      width,
      math.max(picture * 0.9, detail.height + 60),
    );
    return _Stage(
      width: width,
      height: height,
      words: words,
      number: number,
      label: label,
      climb: climb,
      pictureLeft: left,
      pictureSize: picture,
    );
  }
}

// ─── One act ──────────────────────────────────────────────────────────────────

class _ActView extends StatelessWidget {
  const _ActView({super.key, required this.shot, required this.stage, required this.still});

  final _Shot shot;
  final _Stage stage;

  /// The finished still: nothing rolls, sweeps or fades in.
  final bool still;

  @override
  Widget build(BuildContext context) {
    final meal = shot.act == _Act.meal;
    final text = _sentenceOf(shot.act);
    final instant = still || KMotion.reduced(context);
    Duration d(Duration v) => instant ? Duration.zero : v;

    Widget rolling(int value, TextStyle style) => KRollingNumber.int(
          value,
          style: style,
          duration: d(_Pace.roll),
          fromZero: !instant,
        );

    final detail = meal
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              rolling(SignInFilmScript.mealProtein, stage.label.copyWith(color: KColor.protein)),
              Text(' g protein', style: stage.label.copyWith(color: KColor.protein)),
            ],
          )
        : Text.rich(
            TextSpan(children: [
              TextSpan(text: SignInFilmScript.best.substring(0, 8), style: stage.label.copyWith(color: KColor.ember)),
              TextSpan(text: SignInFilmScript.best.substring(8)),
            ]),
            style: stage.label,
          );

    return MediaQuery.withNoTextScaling(
      // The stage already sized its type for the reader (_Stage.measure).
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: meal ? stage.pictureLeft : stage.climb.left,
            bottom: meal ? 0 : stage.climb.top,
            child: meal
                ? KDabbaRings(
                    size: stage.pictureSize,
                    stroke: stage.pictureSize * 0.098,
                    sweepIn: false,
                    duration: d(_Pace.sweep),
                    curve: Curves.easeInOutCubic,
                    rings: [
                      KRingSpec(
                        shot.picture ? SignInFilmScript.kcalAfter : SignInFilmScript.kcalBefore,
                        KRingColors.calories,
                      ),
                      KRingSpec(
                        shot.picture ? SignInFilmScript.proteinAfter : SignInFilmScript.proteinBefore,
                        KRingColors.protein,
                      ),
                    ],
                  )
                : _Climb(
                    size: stage.climb.size,
                    climbed: shot.picture,
                    duration: d(_Pace.sweep),
                  ),
          ),
          // The sentence steps back once it has been answered.
          AnimatedOpacity(
            opacity: shot.answer && !still ? 0.62 : 1,
            duration: d(KMotion.slow),
            child: _TypedLine(
              text: text,
              style: stage.words,
              typed: math.min(shot.typed, text.length),
              caret: shot.caret,
              width: stage.width,
            ),
          ),
          Positioned(
            left: 0,
            bottom: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (shot.answer)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      _Arrive(
                        duration: d(KMotion.standard),
                        child: rolling(
                          meal ? SignInFilmScript.mealKcal : SignInFilmScript.liftMax,
                          stage.number.copyWith(color: meal ? KColor.ember : KColor.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _Arrive(
                        duration: d(KMotion.standard),
                        child: Text(meal ? 'kcal' : 'kg', style: stage.label),
                      ),
                    ],
                  ),
                const SizedBox(height: 6),
                // Its line is kept from the start, so the number never moves
                // up to make room.
                shot.detail
                    ? _Arrive(duration: d(KMotion.emphasized), child: detail)
                    : Text(' ', style: stage.label),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Fades its child in once, on mount.
class _Arrive extends StatelessWidget {
  const _Arrive({required this.duration, required this.child});
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: duration,
        curve: KMotion.easeOut,
        builder: (context, t, child) => Opacity(opacity: t, child: child),
        child: child,
      );
}

// ─── Typing ───────────────────────────────────────────────────────────────────

/// The sentence as far as it has been typed. It is laid out once, whole, and
/// a letter only widens the window over it: words never jump to the next line
/// half way through.
class _TypedLine extends StatefulWidget {
  const _TypedLine({
    required this.text,
    required this.style,
    required this.typed,
    required this.caret,
    required this.width,
  });

  final String text;
  final TextStyle style;
  final int typed;
  final bool caret;
  final double width;

  @override
  State<_TypedLine> createState() => _TypedLineState();
}

class _TypedLineState extends State<_TypedLine> {
  TextPainter? _p;

  TextPainter _layout() => TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: widget.width);

  @override
  void didUpdateWidget(covariant _TypedLine old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text || old.style != widget.style || old.width != widget.width) {
      _p?.dispose();
      _p = null;
    }
  }

  @override
  void dispose() {
    _p?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _p ??= _layout();
    return CustomPaint(
      size: Size(widget.width, p.height),
      painter: _TypedPainter(p, widget.typed, widget.text.length, widget.caret, KColor.ink),
    );
  }
}

class _TypedPainter extends CustomPainter {
  _TypedPainter(this.p, this.typed, this.length, this.caret, this.ink);
  final TextPainter p;
  final int typed, length;
  final bool caret;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final line = p.preferredLineHeight;
    final at = p.getOffsetForCaret(
      TextPosition(offset: typed, affinity: TextAffinity.upstream),
      Rect.zero,
    );
    if (typed >= length) {
      p.paint(canvas, Offset.zero);
    } else if (typed > 0) {
      canvas.save();
      canvas.clipPath(Path()
        ..addRect(Rect.fromLTRB(-4, -4, size.width + 8, at.dy))
        ..addRect(Rect.fromLTRB(-4, at.dy, at.dx, at.dy + line)));
      p.paint(canvas, Offset.zero);
      canvas.restore();
    }
    if (caret) {
      final h = line * 0.8;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(at.dx + (typed == 0 ? 0 : 2), at.dy + (line - h) / 2, 3, h),
          const Radius.circular(1.5),
        ),
        Paint()..color = ink,
      );
    }
  }

  @override
  bool shouldRepaint(_TypedPainter old) =>
      old.p != p || old.typed != typed || old.caret != caret || old.ink != ink;
}

// ─── The climb ────────────────────────────────────────────────────────────────

/// The estimated max over the last few sessions, resting at the old best; then
/// it climbs to today's, which lands in ember (a record).
class _Climb extends StatelessWidget {
  const _Climb({required this.size, required this.climbed, required this.duration});
  final Size size;
  final bool climbed;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    const values = SignInFilmScript.maxHistory;
    // How much of the line's length lies before today's session.
    final pts = KSparklinePainter.layout(values, size);
    final whole = kSmoothPath(pts).computeMetrics().first.length;
    final before = kSmoothPath(pts.sublist(0, pts.length - 1)).computeMetrics().first.length;
    final rest = math.min(1.0, before / whole);
    return SizedBox.fromSize(
      size: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: climbed ? 1 : rest),
        duration: duration,
        curve: Curves.easeInOutCubic,
        builder: (context, t, _) => CustomPaint(
          painter: KSparklinePainter(
            values: values,
            t: t,
            ink: KColor.ink,
            mark: KColor.ember,
            surface: KColor.bg,
            strokeWidth: 3.5,
            marks: const {SignInFilmScript.lastSession},
          ),
        ),
      ),
    );
  }
}
