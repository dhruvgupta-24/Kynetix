import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_theme.dart';
import '../models/day_log.dart';
import '../models/user_profile.dart';
import '../services/profile_service.dart';
import '../services/user_session_coordinator.dart';
import '../services/workout_service.dart';
import '../ui/k_brand_intro.dart' show KShearWordmark, kBrandBone, kBrandEmber, kBrandGraphite;
import '../ui/k_rolling.dart';
import '../ui/k_shear_text.dart';

// ─── Birthday ─────────────────────────────────────────────────────────────────
//
// Open the app on your birthday and Kynetix throws you a small party, once a
// year: confetti in the brand's own colours, your new age rolling up like a
// level counter, your year in numbers, and a pass for today.

class BirthdayService {
  const BirthdayService._();

  static String _key(String userId, int year) => 'birthday_party_${userId}_$year';

  /// Shows the party if today is the user's birthday and it hasn't been shown
  /// this year. Also brings a stale age up to date.
  static Future<void> maybeCelebrate(BuildContext context, {DateTime? now}) async {
    final profile = ProfileService.instance.currentUserProfile;
    final uid = UserSessionCoordinator.instance.currentUserId;
    if (profile == null || uid == null || profile.dateOfBirth == null) return;
    final today = now ?? DateTime.now();

    final fresh = profile.withCurrentAge(today);
    if (!identical(fresh, profile)) await ProfileService.instance.save(fresh);

    if (!fresh.isBirthday(today)) return;
    final prefs = await SharedPreferences.getInstance();
    final key = _key(uid, today.year);
    if (prefs.getBool(key) == true) return;
    await prefs.setBool(key, true);
    if (!context.mounted) return;
    KHaptics.milestone();
    // Reduced motion: the party is simply there, and leaves at once.
    final reduced = KMotion.reduced(context);
    await Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: reduced ? Duration.zero : KMotion.emphasized,
      reverseTransitionDuration: reduced ? Duration.zero : KMotion.standard,
      pageBuilder: (_, _, _) => BirthdayScreen(profile: fresh, now: today),
      transitionsBuilder: (_, a, _, child) {
        final eased = CurvedAnimation(parent: a, curve: KMotion.easeOut);
        return FadeTransition(
          opacity: eased,
          child: ScaleTransition(
            scale: Tween(begin: 1.06, end: 1.0).animate(eased),
            child: child,
          ),
        );
      },
    ));
  }
}

/// What the user did since their last birthday.
class BirthdayYear {
  const BirthdayYear({required this.workouts, required this.loggedDays, required this.kgMoved});
  final int workouts;
  final int loggedDays;
  final double kgMoved;

  static BirthdayYear since(DateTime from, DateTime to) {
    final sessions = WorkoutService.instance.sessions
        .where((s) => !s.date.isBefore(from) && s.date.isBefore(to) && !s.isEmpty)
        .toList();
    var days = 0;
    for (final e in dayLogStore.entries) {
      final d = DateTime.tryParse(e.key);
      if (d == null || d.isBefore(from) || !d.isBefore(to)) continue;
      if (e.value.allEntries.isNotEmpty) days++;
    }
    return BirthdayYear(
      workouts: sessions.length,
      loggedDays: days,
      kgMoved: sessions.fold(0.0, (a, s) => a + s.totalVolume),
    );
  }

  bool get isEmpty => workouts == 0 && loggedDays == 0;
}

class BirthdayScreen extends StatefulWidget {
  const BirthdayScreen({super.key, required this.profile, required this.now});
  final UserProfile profile;
  final DateTime now;

  @override
  State<BirthdayScreen> createState() => _BirthdayScreenState();
}

class _BirthdayScreenState extends State<BirthdayScreen> with SingleTickerProviderStateMixin {
  // Moment: celebration (bounded). About 60 pieces burst from behind the
  // age number and are gone in 2.2 s; a tap anywhere ends it at once.
  // Plays once, never loops. Reduced motion: no confetti at all.
  static const _burstTime = Duration(milliseconds: 2200);
  late final AnimationController _burst = AnimationController(vsync: this, duration: _burstTime);
  late final List<_Bit> _bits = _Bit.burst(60, widget.now.year * 31 + widget.now.day);
  final GlobalKey _stageKey = GlobalKey();
  final GlobalKey _ageKey = GlobalKey();

  /// Where the burst starts: the age number's centre, on the stage.
  final ValueNotifier<Offset?> _origin = ValueNotifier<Offset?>(null);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started || KMotion.reduced(context)) return;
    _started = true;
    // The number's position is known after the first layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final stage = _stageKey.currentContext?.findRenderObject() as RenderBox?;
      final age = _ageKey.currentContext?.findRenderObject() as RenderBox?;
      if (stage == null || age == null || !stage.hasSize || !age.hasSize) return;
      _origin.value = stage.globalToLocal(age.localToGlobal(age.size.center(Offset.zero)));
      _burst.forward();
    });
  }

  /// A tap ends the confetti: the party itself stays.
  void _endBurst() {
    if (_burst.isAnimating) _burst.value = 1;
  }

  @override
  void dispose() {
    _burst.dispose();
    _origin.dispose();
    super.dispose();
  }

  String get _first {
    final n = widget.profile.name.trim();
    return n.isEmpty ? 'legend' : n.split(RegExp(r'\s+')).first;
  }

  @override
  Widget build(BuildContext context) {
    final age = widget.profile.age;
    final lastBirthday = DateTime(widget.now.year - 1, widget.now.month, widget.now.day);
    final year = BirthdayYear.since(lastBirthday, DateTime(widget.now.year, widget.now.month, widget.now.day));
    final title = 'HAPPY BIRTHDAY, ${_first.toUpperCase()}';

    return Scaffold(
      backgroundColor: kBrandGraphite,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _endBurst,
        child: Stack(
          key: _stageKey,
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(painter: _ConfettiPainter(_bits, _burst, _origin)),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(26, 18, 26, 22),
                child: LayoutBuilder(builder: (context, c) {
                  final titleSize = KShearText.fit(
                    title,
                    _brand(10),
                    c.maxWidth,
                    maxLines: 3,
                    min: 30,
                    max: 64,
                    ember: true,
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const KShearWordmark(fontSize: 18, ink: kBrandBone, ember: kBrandEmber),
                          const Spacer(),
                          Text(
                            '${widget.now.day.toString().padLeft(2, '0')}.${widget.now.month.toString().padLeft(2, '0')}',
                            style: _label(color: _boneQuiet),
                          ),
                        ],
                      ),
                      const Spacer(flex: 2),
                      Text('Level', style: _label(color: kBrandEmber)),
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          KRollingNumber(
                            '$age',
                            key: _ageKey,
                            fromZero: true,
                            duration: const Duration(milliseconds: 1600),
                            style: _brand(132, height: 0.86),
                            semanticsLabel: 'You are $age',
                          ),
                          const SizedBox(width: 10),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Text('Unlocked', style: _label(color: kBrandBone, size: 15)),
                          ),
                        ],
                      ),
                      ),
                      const SizedBox(height: 18),
                      Semantics(
                        header: true,
                        child: KShearText(title, style: _brand(titleSize), ember: kBrandEmber, maxLines: 3),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'Another lap around the sun, and you showed up for it.',
                        style: _text(17, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 22),
                      _Rules(age: age),
                      if (!year.isEmpty) ...[
                        const SizedBox(height: 22),
                        _YearStrip(year: year),
                      ],
                      const Spacer(flex: 3),
                      SizedBox(
                        width: double.infinity,
                        height: 56,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: kBrandBone,
                            foregroundColor: kBrandGraphite,
                            shape: const StadiumBorder(),
                            textStyle: _text(16, weight: FontWeight.w700, color: kBrandGraphite),
                          ),
                          onPressed: () {
                            KHaptics.commit();
                            Navigator.of(context).pop();
                          },
                          child: const Text("Let's get it"),
                        ),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

TextStyle _brand(double size, {double height = 0.92}) => TextStyle(
      fontFamily: KText.brandFace,
      fontWeight: FontWeight.w800,
      fontSize: size,
      height: height,
      letterSpacing: size * -0.02,
      color: kBrandBone,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

// The party is dark in every theme, like the brand intro: it reads the brand
// colours (Graphite, Bone, Ember) and fixed tints of them, never the theme.
Color get _boneQuiet => kBrandBone.withValues(alpha: 0.6);
Color get _boneSoft => kBrandBone.withValues(alpha: 0.7);

/// Small labels: sentence case on the type scale's label style, no wide
/// tracking (DESIGN_SYSTEM: no letterSpacing over 1.0).
TextStyle _label({Color color = kBrandBone, double size = 12}) => KText.label.copyWith(
      fontWeight: FontWeight.w700,
      fontSize: size,
      color: color,
    );

TextStyle _text(double size, {FontWeight weight = FontWeight.w500, Color color = kBrandBone}) => TextStyle(
      fontFamily: KText.family,
      fontWeight: weight,
      fontSize: size,
      height: 1.4,
      color: color,
    );

/// Today's house rules, set like a printed ticket.
class _Rules extends StatelessWidget {
  const _Rules({required this.age});
  final int age;

  List<String> get _lines => [
        'Rest day is allowed. So is a heavy single, your call.',
        'Cake counts as carbs. We checked.',
        if (age == 18)
          'Teen mode is done. Full Kyno, no training wheels.'
        else if (age < 18)
          'Growing is a full-time job. Eat like it.'
        else
          'Kyno is not judging the macros today.',
      ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: kBrandBone.withValues(alpha: 0.08),
        borderRadius: KRadius.md,
        border: Border.all(color: kBrandBone.withValues(alpha: 0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Today's rules", style: _label(color: kBrandEmber)),
          const SizedBox(height: 8),
          for (var i = 0; i < _lines.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 24, child: Text('0${i + 1}', style: _label(color: _boneQuiet))),
                  Expanded(child: Text(_lines[i], style: _text(14.5))),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The year since the last birthday, in three numbers.
class _YearStrip extends StatelessWidget {
  const _YearStrip({required this.year});
  final BirthdayYear year;

  @override
  Widget build(BuildContext context) {
    Widget stat(String v, String l) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(v, style: _brand(28, height: 1)),
              ),
              const SizedBox(height: 4),
              Text(l, style: _text(12, color: _boneSoft)),
            ],
          ),
        );
    final kg = year.kgMoved >= 1000 ? '${(year.kgMoved / 1000).toStringAsFixed(1)}t' : '${year.kgMoved.round()}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Since your last birthday', style: _label(color: _boneQuiet)),
        const SizedBox(height: 10),
        Row(
          children: [
            stat('${year.workouts}', year.workouts == 1 ? 'workout' : 'workouts'),
            stat(kg, year.kgMoved >= 1000 ? 'moved' : 'kg moved'),
            stat('${year.loggedDays}', year.loggedDays == 1 ? 'day logged' : 'days logged'),
          ],
        ),
      ],
    );
  }
}

// ─── Confetti ─────────────────────────────────────────────────────────────────

/// One piece: its launch angle and speed, spin, size, colour and shape.
class _Bit {
  _Bit(this.angle, this.speed, this.spin, this.size, this.color, this.shape, this.phase, this.life);
  final double angle, speed, spin, size, phase;

  /// When it has faded out, as a fraction of the burst (0.7 to 1).
  final double life;
  final Color color;
  final int shape; // 0 strip, 1 square, 2 dot, 3 shear chip (the logo's cut)

  /// The brand's own colours, from the dark palette in every theme: ember,
  /// bone, protein sage, goal brass and a lighter ember.
  static List<Color> get _colors => [
        kBrandEmber,
        kBrandBone,
        KPalette.dark.protein,
        KPalette.dark.goal,
        Color.lerp(kBrandEmber, kBrandBone, 0.25)!,
      ];

  /// [n] pieces fanned upward from one point.
  static List<_Bit> burst(int n, int seed) {
    final r = math.Random(seed);
    final colors = _colors;
    return [
      for (var i = 0; i < n; i++)
        _Bit(
          // Up and out: -165 to -15 degrees.
          -math.pi * (0.08 + 0.84 * r.nextDouble()),
          0.55 + r.nextDouble() * 0.6,
          (r.nextDouble() - 0.5) * 14,
          4 + r.nextDouble() * 8,
          colors[r.nextInt(colors.length)],
          r.nextInt(4),
          r.nextDouble() * math.pi * 2,
          0.7 + r.nextDouble() * 0.3,
        ),
    ];
  }
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.bits, this.t, this.origin) : super(repaint: Listenable.merge([t, origin]));
  final List<_Bit> bits;
  final Animation<double> t;
  final ValueListenable<Offset?> origin;

  // Allocated once, reused every frame.
  final Paint _p = Paint();
  static final Path _cut = Path()
    ..moveTo(-0.6, 0.3)
    ..lineTo(-0.1, -0.3)
    ..lineTo(0.6, -0.3)
    ..lineTo(0.1, 0.3)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final o = origin.value;
    final v = t.value;
    if (o == null || v <= 0 || v >= 1) return;
    // Seconds into the burst; a launch, then gravity takes over.
    final secs = v * 2.2;
    final g = size.height * 1.6;
    for (final b in bits) {
      final local = v / b.life;
      if (local >= 1) continue;
      final v0 = b.speed * size.height * 1.1;
      final x = o.dx + math.cos(b.angle) * v0 * secs;
      final y = o.dy + math.sin(b.angle) * v0 * secs + 0.5 * g * secs * secs;
      final fade = local > 0.7 ? (1 - local) / 0.3 : 1.0;
      _p.color = b.color.withValues(alpha: 0.95 * fade);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(b.phase + local * b.spin);
      // A tilting piece shows its edge: squash one axis with a cosine.
      canvas.scale(1, math.cos(local * 12 + b.phase).abs() * 0.8 + 0.2);
      switch (b.shape) {
        case 0:
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: b.size * 0.45, height: b.size * 1.6), const Radius.circular(1.5)),
            _p,
          );
        case 1:
          canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: b.size, height: b.size), _p);
        case 2:
          canvas.drawCircle(Offset.zero, b.size * 0.45, _p);
        default:
          // The cut from the logo: a slanted parallelogram.
          canvas.scale(b.size, b.size);
          canvas.drawPath(_cut, _p);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.bits != bits;
}
