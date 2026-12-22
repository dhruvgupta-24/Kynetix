import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/insights_models.dart' show AchievementCategory;
import '../services/insights_engine.dart' show AchievementRegistry;

// ─── Medals ───────────────────────────────────────────────────────────────────
// A badge as a struck medal. One light sits above the screen; every facet of
// the rim, the wall of the recess, the field and the relief is shaded from
// its own angle to that light, in mixes of ink and ground only (bone metal on
// Graphite, blackened steel on Paper). No hue, no glow.
//
// The silhouette tells the family before the glyph is read:
//   logging    a coin with a milled edge
//   training   a hexagon, the head of a dumbbell
//   nutrition  a petalled plate
//   milestones an eight-pointed star
//
// Counts are struck as figures (7, 30, 100); everything else as a glyph.
//
// `KBadgeMedal` draws one at rest. The medal you can hold is `MedalStage`
// (medal_stage.dart): it drives the same painter with a turn and a tip.

enum KMedalState { earned, progress, locked }

/// What is struck on a badge's face.
@immutable
class MedalMotif {
  const MedalMotif(this.glyph, [this.figure]);

  /// Solid glyph: the motif itself, or a small mark above [figure].
  final IconData glyph;

  /// A count, when the badge is about one.
  final String? figure;

  static MedalMotif of(String id) => switch (id) {
        'logged_first_day' => const MedalMotif(Icons.flag_rounded),
        'logged_7_days' => const MedalMotif(Icons.restaurant_rounded, '7'),
        'logged_30_days' => const MedalMotif(Icons.restaurant_rounded, '30'),
        'logged_100_days' => const MedalMotif(Icons.restaurant_rounded, '100'),
        'protein_target_3_row' => const MedalMotif(Icons.egg_rounded, '3'),
        'protein_target_7_row' => const MedalMotif(Icons.egg_rounded, '7'),
        'cal_adherence_week' => const MedalMotif(Icons.track_changes_rounded),
        'perfect_week' => const MedalMotif(Icons.done_all_rounded),
        'quality_score_80_week' => const MedalMotif(Icons.rice_bowl_rounded),
        'gym_3_row' => const MedalMotif(Icons.fitness_center_rounded, '3'),
        'gym_30_total' => const MedalMotif(Icons.fitness_center_rounded, '30'),
        'gym_100_total' => const MedalMotif(Icons.fitness_center_rounded, '100'),
        'first_monthly_report' => const MedalMotif(Icons.bar_chart_rounded),
        'improvement_month' => const MedalMotif(Icons.trending_up_rounded),
        'pb_protein_day' => const MedalMotif(Icons.egg_rounded),
        _ => const MedalMotif(Icons.star_rounded),
      };
}

AchievementCategory _familyOf(String id) =>
    AchievementRegistry.fromId(id)?.category ?? AchievementCategory.milestone;

/// A badge at rest. Earned: struck metal. In progress: an engraved outline
/// with [progress] (0 to 1) inked round its rim. Locked: the outline alone.
/// Purely visual: the words beside it say what it is.
class KBadgeMedal extends StatelessWidget {
  const KBadgeMedal({super.key, required this.id, required this.size, required this.state, this.progress, this.detail});
  final String id;
  final double size;
  final KMedalState state;
  final double? progress;

  /// Only while one medal grows into another: how much of the large medal's
  /// detail shows (0 to 1). Left out, it goes by [size].
  final Animation<double>? detail;

  /// How far the flat side of [id]'s medal sits above the bottom of its box,
  /// so medals of different shapes can stand on one line.
  static double footGap(String id, double size) =>
      _familyOf(id) == AchievementCategory.training ? size / 2 * 0.095 : 0;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: state == KMedalState.earned
              ? (detail == null
                  ? _StruckMedal(id: id, size: size, dark: KColor.isDark)
                  : CustomPaint(painter: MedalPainter(id: id, dark: KColor.isDark, detail: detail)))
              : CustomPaint(
                  painter: MedalOutlinePainter(
                    id: id,
                    progress: state == KMedalState.progress ? (progress ?? 0).clamp(0.0, 1.0) : null,
                    ink: KColor.ink,
                    fg: KColor.fg,
                    lip: KColor.isDark ? KColor.fg.withValues(alpha: 0.07) : KColor.card,
                    track: KColor.track,
                    detail: detail,
                  ),
                ),
        ),
      );
}

/// An earned medal at rest. A shelf of them is redrawn on every frame of a
/// scroll, and each is a dozen shaded layers, so the drawing is kept as one
/// image per badge, size and theme. The first frame draws it live, so there
/// is never a gap while the image is made.
class _StruckMedal extends StatefulWidget {
  const _StruckMedal({required this.id, required this.size, required this.dark});
  final String id;
  final double size;
  final bool dark;

  @override
  State<_StruckMedal> createState() => _StruckMedalState();
}

class _StruckMedalState extends State<_StruckMedal> {
  static final Map<String, ui.Image> _struck = {};
  static const _keep = 48;

  /// Room round the medal for its shadow, as a share of its size.
  static const _room = 0.14;

  ui.Image? _image;
  String? _key;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _strike();
  }

  @override
  void didUpdateWidget(covariant _StruckMedal old) {
    super.didUpdateWidget(old);
    _strike();
  }

  void _strike() {
    final dpr = math.max(2.0, MediaQuery.devicePixelRatioOf(context));
    final key = '${widget.id}|${widget.size}|${widget.dark}|$dpr';
    if (key == _key) return;
    _key = key;
    _image = _struck[key];
    if (_image == null) unawaited(_draw(key, dpr));
  }

  Future<void> _draw(String key, double dpr) async {
    final box = widget.size * (1 + 2 * _room);
    final px = (box * dpr).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(px / box)
      ..translate(widget.size * _room, widget.size * _room);
    MedalPainter(id: widget.id, dark: widget.dark).paint(canvas, Size.square(widget.size));
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(px, px);
      _struck[key] = image;
      if (_struck.length > _keep) _struck.remove(_struck.keys.first);
      if (mounted && key == _key) setState(() => _image = image);
    } catch (_) {
      // Keep drawing it live.
    } finally {
      picture.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _image == null ? MedalPainter(id: widget.id, dark: widget.dark) : _StruckPainter(_image!, _room),
      );
}

class _StruckPainter extends CustomPainter {
  _StruckPainter(this.image, this.room);
  final ui.Image image;
  final double room;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
        (Offset.zero & size).inflate(size.shortestSide * room),
        Paint()..filterQuality = FilterQuality.medium,
      );

  @override
  bool shouldRepaint(_StruckPainter old) => old.image != image;
}

// ─── Geometry ─────────────────────────────────────────────────────────────────

/// The shape of one medal at one size: its outline, the steps in from the
/// rim, and which way each part of the rim faces. Built once per size.
class MedalDie {
  MedalDie(String id, this.r) : family = _familyOf(id), motif = MedalMotif.of(id) {
    edge = _outline(r, milled: true);
    final (land, field) = switch (family) {
      AchievementCategory.consistency => (0.885, 0.80),
      AchievementCategory.training => (0.86, 0.765),
      AchievementCategory.nutrition => (0.815, 0.735),
      AchievementCategory.milestone => (0.79, 0.71),
    };
    fieldR = r * (field - 0.035);
    landPath = _step(r * land);
    wallPath = _step(r * field);
    fieldPath = _step(fieldR);
    if (family == AchievementCategory.consistency) {
      final n = _reeds;
      final pts = Float32List(n * 4);
      for (var i = 0; i < n; i++) {
        final a = 2 * math.pi * (i + 0.5) / n;
        final c = math.cos(a), s = math.sin(a);
        pts[i * 4] = c * r * 0.915;
        pts[i * 4 + 1] = s * r * 0.915;
        pts[i * 4 + 2] = c * r * 0.985;
        pts[i * 4 + 3] = s * r * 0.985;
      }
      reeds = pts;
    } else {
      reeds = null;
    }
  }

  final double r;
  final AchievementCategory family;
  final MedalMotif motif;

  late final Path edge, landPath, wallPath, fieldPath;
  late final double fieldR;

  /// Grooves of a milled coin edge, as line pairs.
  late final Float32List? reeds;

  /// A ring of small beads just inside the recess, as points.
  late final Float32List beads = _beadsAlong(_step(fieldR * 0.90));

  static Float32List _beadsAlong(Path ring) {
    const n = 60;
    final m = ring.computeMetrics().first;
    final pts = Float32List(n * 2);
    for (var i = 0; i < n; i++) {
      final at = m.getTangentForOffset(m.length * i / n)!.position;
      pts[i * 2] = at.dx;
      pts[i * 2 + 1] = at.dy;
    }
    return pts;
  }

  int get _reeds => r < 30 ? 44 : (r < 60 ? 64 : 96);

  /// The outline without milling, for engraved (not yet earned) medals.
  static Path plainOutline(String id, double r) => MedalDie(id, r)._outline(r, milled: false);

  Path _step(double at) => family == AchievementCategory.training
      ? _hexagon(at)
      : (Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: at)));

  Path _outline(double r, {required bool milled}) {
    switch (family) {
      case AchievementCategory.consistency:
        if (!milled) return Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: r));
        final n = _reeds;
        final depth = r * 0.016;
        return _polar(n * 6, (a) => r - depth * (0.5 - 0.5 * math.cos(a * n)));
      case AchievementCategory.training:
        return _hexagon(r);
      case AchievementCategory.nutrition:
        // Twelve round petals: arcs of circles set on a ring.
        const d = 0.80, q = 0.20;
        return _polar(12 * 14, (a) {
          final off = _within(a, 12);
          final s = d * math.sin(off);
          return r * (d * math.cos(off) + math.sqrt(math.max(0, 0.0605 - s * s))) / (d + q + 0.046);
        });
      case AchievementCategory.milestone:
        return _star(r);
    }
  }

  /// Angle from the middle of the nearest of [n] equal sectors.
  static double _within(double a, int n) {
    final w = 2 * math.pi / n;
    return a - w * (a / w).roundToDouble();
  }

  static Path _polar(int steps, double Function(double a) radius) {
    final p = Path();
    for (var i = 0; i < steps; i++) {
      final a = 2 * math.pi * i / steps - math.pi / 2;
      final rr = radius(a);
      final x = math.cos(a) * rr, y = math.sin(a) * rr;
      i == 0 ? p.moveTo(x, y) : p.lineTo(x, y);
    }
    return p..close();
  }

  /// Flat side down, so it can stand on a shelf. Starts at the top.
  static Path _hexagon(double r) {
    final v = [for (var i = 0; i < 6; i++) Offset(math.cos(i * math.pi / 3), math.sin(i * math.pi / 3)) * (r * 1.045)];
    return _rounded(v, r * 0.2, start: 4);
  }

  static Path _star(double r) => _rounded([
        for (var i = 0; i < 16; i++)
          Offset(math.cos((i - 4) * math.pi / 8), math.sin((i - 4) * math.pi / 8)) * (i.isEven ? r * 1.025 : r * 0.87),
      ], r * 0.075);

  /// A closed polygon with rounded corners. It starts midway along the side
  /// after vertex [start] when given (top centre of the hexagon), else at
  /// the first vertex.
  static Path _rounded(List<Offset> v, double cut, {int? start}) {
    final n = v.length;
    final p = Path();
    final first = start ?? 0;
    final from = start == null ? null : (v[first] + v[(first + 1) % n]) / 2;
    if (from != null) p.moveTo(from.dx, from.dy);
    for (var k = 0; k < n; k++) {
      final i = (first + (start == null ? 0 : 1) + k) % n;
      final a = v[(i - 1 + n) % n], b = v[i], c = v[(i + 1) % n];
      final p1 = b + (a - b) / (a - b).distance * cut;
      final p2 = b + (c - b) / (c - b).distance * cut;
      if (k == 0 && from == null) {
        p.moveTo(p1.dx, p1.dy);
      } else {
        p.lineTo(p1.dx, p1.dy);
      }
      p.quadraticBezierTo(b.dx, b.dy, p2.dx, p2.dy);
    }
    return p..close();
  }

  /// Which way the wall of the recess runs at angle [a].
  double wallFacing(double a) => family == AchievementCategory.training ? facing(a) : a;

  /// Which way the rim faces at angle [a], as an angle in the medal's plane.
  double facing(double a) {
    switch (family) {
      case AchievementCategory.consistency:
        return a;
      case AchievementCategory.training:
        // Six flat sides, their middles at 30, 90, 150...
        return a - _within(a - math.pi / 6, 6) * 0.94;
      case AchievementCategory.nutrition:
        final off = _within(a, 12);
        return a + off * 2.6;
      case AchievementCategory.milestone:
        // Sixteen facets, two to a point.
        final off = _within(a, 8);
        final side = off == 0 ? 0.0 : off.sign;
        return a - off + side * 0.95 * math.min(1, off.abs() / 0.03);
    }
  }
}

// ─── Light ────────────────────────────────────────────────────────────────────

/// The one light and the eye, seen from the medal: turning the medal moves
/// them the other way, which is what slides the shine across it.
class MedalLight {
  MedalLight(Matrix4 pose) {
    final m = pose.storage;
    double back(int col, double x, double y, double z) => m[col * 4] * x + m[col * 4 + 1] * y + m[col * 4 + 2] * z;
    // Above the screen, a touch to the left, toward the reader (z is away).
    const wx = -0.22, wy = -0.76, wz = -0.61;
    lx = back(0, wx, wy, wz);
    ly = back(1, wx, wy, wz);
    lz = back(2, wx, wy, wz);
    ex = back(0, 0, 0, -1);
    ey = back(1, 0, 0, -1);
    ez = back(2, 0, 0, -1);
    final hx = lx + ex, hy = ly + ey, hz = lz + ez;
    final len = math.max(1e-6, math.sqrt(hx * hx + hy * hy + hz * hz));
    _hx = hx / len;
    _hy = hy / len;
    _hz = hz / len;
  }

  late final double lx, ly, lz, ex, ey, ez;
  late final double _hx, _hy, _hz;

  /// How bright a facet facing (x, y, z) is, 0 to 1.
  double on(double x, double y, double z, {double shine = 0.55, double tight = 14}) {
    final d = math.max(0.0, x * lx + y * ly + z * lz);
    final h = math.max(0.0, x * _hx + y * _hy + z * _hz);
    return (0.14 + 0.62 * d + shine * math.pow(h, tight)).clamp(0.0, 1.0);
  }

  /// A bevel at [a] in the plane, leaning [out] of it.
  double bevel(double a, {double out = 0.72, double shine = 0.55}) {
    final z = -math.sqrt(1 - out * out);
    return on(math.cos(a) * out, math.sin(a) * out, z, shine: shine);
  }

  /// Where a face domed by [curve] mirrors the light, in radii from its
  /// centre. Null when it faces too far away to.
  Offset? glint(double curve) => _hz > -0.2 ? null : Offset(_hx, _hy) / (-_hz * curve);

  /// The way the light falls across the face, unit length (down at rest).
  Offset get fall {
    final o = Offset(-lx, -ly);
    final d = o.distance;
    return d < 1e-3 ? const Offset(0, 1) : o / d;
  }
}

/// The metal: brightness to colour, between ink and ground.
class MedalMetal {
  const MedalMetal(this.dark);
  final bool dark;

  KPalette get _p => dark ? KPalette.dark : KPalette.light;

  Color at(double v) {
    final x = v.clamp(0.0, 1.0);
    return dark
        ? Color.lerp(_p.bg, _p.ink, 0.10 + 0.90 * x)!
        : Color.lerp(_p.ink, _p.bg, 0.02 + 0.86 * math.pow(x, 1.7))!;
  }
}

// ─── Painter: struck medal ────────────────────────────────────────────────────

/// Draws an earned medal. [turn] and [tip] (radians: right and down are
/// positive) pose it in perspective; past a quarter turn the back shows.
class MedalPainter extends CustomPainter {
  MedalPainter({
    required this.id,
    required this.dark,
    this.turn,
    this.tip,
    this.back,
    this.forceBack = false,
    this.detail,
    MedalDie? die,
  })  : _givenDie = die,
        super(repaint: Listenable.merge([turn, tip, detail]));

  final String id;
  final bool dark;
  final Animation<double>? turn, tip;

  /// What the back says. Null draws a blank back.
  final MedalBack? back;

  /// Show the back lying flat (reduced motion's crossfade).
  final bool forceBack;

  /// Between the plain small medal (0) and the full large one (1), for one
  /// growing into the other. Null goes by size.
  final Animation<double>? detail;
  final MedalDie? _givenDie;

  static const _perspective = 0.0009;

  MedalMetal get _metal => MedalMetal(dark);

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    // The outline touches the box; the shadow may spill past it.
    final die = _givenDie != null && _givenDie.r == r * 0.985 ? _givenDie : MedalDie(id, r * 0.985);
    final yaw = -(turn?.value ?? 0), pitch = tip?.value ?? 0;
    final flat = yaw == 0 && pitch == 0;
    final facing = math.cos(yaw) * math.cos(pitch);
    final showBack = forceBack || facing < 0;

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    _shadow(canvas, die, yaw, pitch);

    final pose = Matrix4.identity()..setEntry(3, 2, _perspective * 110 / math.max(r, 60));
    pose
      ..rotateY(yaw)
      ..rotateX(pitch);
    final spin = Matrix4.identity()
      ..rotateY(yaw)
      ..rotateX(pitch);
    if (showBack && !forceBack) {
      pose.rotateY(math.pi);
      spin.rotateY(math.pi);
    }
    final light = MedalLight(spin);
    if (!flat) _side(canvas, die, pose, light);
    canvas.save();
    if (!flat) canvas.transform((pose.clone()..translateByDouble(0.0, 0.0, -_thick(die) / 2, 1.0)).storage);
    _rim(canvas, die, light);
    if (showBack) {
      _reverse(canvas, die, light);
    } else {
      _face(canvas, die, light);
      _shine(canvas, die, light);
    }
    canvas.restore();
    canvas.restore();
  }

  static double _thick(MedalDie die) => die.r * 0.13;

  void _shadow(Canvas canvas, MedalDie die, double yaw, double pitch) {
    final r = die.r;
    final w = math.max(0.12, math.cos(yaw).abs()), h = math.max(0.12, math.cos(pitch).abs());
    canvas.save();
    canvas.translate(0, r * 0.07);
    canvas.scale(w * 0.97, h * 0.97);
    canvas.drawPath(
      die.edge,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, dark ? 0.55 : 0.30)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, math.max(1.5, r * 0.07)),
    );
    canvas.restore();
  }

  /// The edge you see when it is tilted: the outline stacked through the
  /// medal's thickness, far side first.
  void _side(Canvas canvas, MedalDie die, Matrix4 pose, MedalLight light) {
    final t = _thick(die);
    final lean = math.sqrt(light.ex * light.ex + light.ey * light.ey);
    if (lean < 0.01) return;
    final v = light.on(light.ex / lean, light.ey / lean, 0, shine: 0.4);
    final layers = (t * lean / 0.8).ceil().clamp(2, 24);
    final paint = Paint();
    for (var i = 0; i <= layers; i++) {
      final k = i / layers;
      // Brighter at the two shoulders, darker in the waist of the edge.
      final shoulder = (2 * k - 1).abs();
      paint.color = _metal.at((v * (0.62 + 0.38 * shoulder)).clamp(0.02, 1.0));
      canvas.save();
      canvas.transform((pose.clone()..translateByDouble(0.0, 0.0, t / 2 - t * k, 1.0)).storage);
      canvas.drawPath(die.edge, paint);
      canvas.restore();
    }
  }

  Shader _sweep(MedalDie die, double Function(double a) shade, {int n = 120}) => SweepGradient(
        colors: [for (var i = 0; i <= n; i++) _metal.at(shade(2 * math.pi * (i % n) / n))],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: die.r));

  void _rim(Canvas canvas, MedalDie die, MedalLight light) {
    final r = die.r;
    canvas.drawPath(die.edge, Paint()..shader = _sweep(die, (a) => light.bevel(die.facing(a))));
    final reeds = die.reeds;
    if (reeds != null) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        reeds,
        Paint()
          ..strokeWidth = math.max(0.8, r * 0.019)
          ..strokeCap = StrokeCap.butt
          ..shader = _sweep(die, (a) => light.bevel(a) * 0.42, n: 60),
      );
    }
    // The land: the flat polished ring you would feel with a thumb.
    canvas.drawPath(
      die.landPath,
      Paint()..shader = _sweep(die, (a) => light.on(0, 0, -1, shine: 0) * (0.94 + 0.24 * _lustre(light, a)) + 0.08),
    );
    // The wall down into the recess faces the middle, so it is lit opposite.
    canvas.drawPath(die.wallPath, Paint()..shader = _sweep(die, (a) => light.bevel(die.wallFacing(a) + math.pi, out: 0.86)));
  }

  /// Cartwheel lustre: two soft spokes of light on turned metal that swing
  /// round as it is tilted.
  double _lustre(MedalLight light, double a) {
    final at = math.atan2(light.ly + light.ey, light.lx + light.ex);
    final c = math.cos(a - at);
    return math.pow(c.abs(), 5).toDouble();
  }

  void _face(Canvas canvas, MedalDie die, MedalLight light) {
    final r = die.r;
    // The recess is left dark, as on an old coin, so the relief reads.
    final field = light.on(0, 0, -1, shine: 0.35);
    canvas.drawPath(
      die.fieldPath,
      Paint()..shader = _sweep(die, (a) => (field * (dark ? 0.24 : 0.36)) * (0.80 + 0.75 * _lustre(light, a)), n: 72),
    );
    _hub(canvas, die, field * (dark ? 0.24 : 0.36) * 0.95, 0.5);
    _recessShade(canvas, die, light);
    final fine = detail?.value ?? _detailFor(r);
    if (fine > 0) _beads(canvas, die, light, fine);

    for (final (tp, at, depth, alpha) in _struckOn(die, fine)) {
      _relief(canvas, light, r, tp, at, depth: depth, alpha: alpha);
    }
  }

  /// The light itself on the metal. A struck face is very slightly domed, so
  /// it shows where the dome leans halfway between the light and the eye:
  /// high up at rest, and sliding across as the medal is turned.
  void _shine(Canvas canvas, MedalDie die, MedalLight light) {
    final at = light.glint(0.62);
    if (at == null || at.distance > 1.9) return;
    final r = die.r, c = _metal.at(1);
    canvas.save();
    canvas.clipPath(die.edge);
    canvas.drawCircle(
      at * r,
      r * 0.95,
      Paint()
        ..shader = ui.Gradient.radial(
          at * r,
          r * 0.95,
          [c.withValues(alpha: dark ? 0.30 : 0.24), c.withValues(alpha: dark ? 0.10 : 0.08), c.withValues(alpha: 0)],
          const [0, 0.5, 1],
        ),
    );
    canvas.restore();
  }

  /// Spokes of light would meet in a point at the centre; real metal is
  /// worn smooth there.
  void _hub(Canvas canvas, MedalDie die, double v, double reach) {
    final c = _metal.at(v), r = die.fieldR * reach;
    canvas.drawCircle(
      Offset.zero,
      r,
      Paint()..shader = ui.Gradient.radial(Offset.zero, r, [c, c.withValues(alpha: 0)], const [0.1, 1]),
    );
  }

  /// The rim's shade over the near side of the recess.
  void _recessShade(Canvas canvas, MedalDie die, MedalLight light) {
    final r = die.r;
    canvas.save();
    canvas.clipPath(die.fieldPath);
    final cast = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Rect.fromCircle(center: Offset.zero, radius: r * 1.4))
      ..addPath(die.fieldPath, light.fall * (r * 0.05));
    canvas.drawPath(
      cast,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, dark ? 0.55 : 0.6)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.03),
    );
    canvas.restore();
  }

  void _beads(Canvas canvas, MedalDie die, MedalLight light, double alpha) {
    final r = die.r, pts = die.beads;
    final d = light.fall * (r * 0.009);
    final p = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = r * 0.026;
    canvas.save();
    canvas.translate(d.dx, d.dy);
    canvas.drawRawPoints(ui.PointMode.points, pts, p..color = _metal.at(0).withValues(alpha: alpha));
    canvas.restore();
    // A shader keeps the paint's own alpha.
    canvas.drawRawPoints(ui.PointMode.points, pts, p..shader = _sweep(die, (a) => 0.34 + 0.34 * _lustre(light, a), n: 60));
  }

  /// A raised shape. Its top is polished and shaded along the light; the
  /// edge toward the light is bright, the far edge falls away dark, and a
  /// soft shade lies past it on the field.
  void _relief(Canvas canvas, MedalLight light, double r, TextPainter Function(Paint c) of, Offset at,
      {double depth = 1, double alpha = 1}) {
    final step = math.max(0.5, r * 0.017) * depth;
    final fall = light.fall;
    final top = light.on(0, 0, -1, shine: 0.35);
    void put(Paint c, Offset by) {
      final tp = of(c);
      final to = at + by - Offset(tp.width / 2, tp.height / 2);
      tp.paint(canvas, to);
      tp.dispose();
    }

    put(Paint()..color = _metal.at(0).withValues(alpha: 0.42 * alpha), fall * (step * 3.0));
    put(Paint()..color = _metal.at(0).withValues(alpha: alpha), fall * (step * 1.7));
    put(Paint()..color = _metal.at(1).withValues(alpha: alpha), fall * -step);
    final reach = r * 0.55;
    put(
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, alpha)
        ..shader = ui.Gradient.linear(
          at - fall * reach,
          at + fall * reach,
          [_metal.at((dark ? 0.34 : 0.44) + 0.98 * top), _metal.at((dark ? 0.10 : 0.20) + 0.88 * top)],
        ),
      Offset.zero,
    );
  }

  // ── Back

  void _reverse(Canvas canvas, MedalDie die, MedalLight light) {
    final r = die.r, f = die.fieldR;
    final field = light.on(0, 0, -1, shine: 0.3);
    final base = field + (dark ? 0.10 : 0.26);
    canvas.drawPath(
      die.fieldPath,
      Paint()..shader = _sweep(die, (a) => base * (0.90 + 0.20 * _lustre(light, a)), n: 72),
    );
    _hub(canvas, die, base * 0.95, 0.75);
    _recessShade(canvas, die, light);
    // Under the words, which are cut in and stay dark.
    _shine(canvas, die, light);
    final b = back;
    if (b == null || r < 40) return;
    // Engraved: cut into the metal, so the far wall of each cut is lit.
    final lip = light.fall * math.max(0.6, r * 0.009);
    TextPainter line(String s, double size, FontWeight w, Color c, {double height = 1.12, double wide = 1.5}) => TextPainter(
          text: TextSpan(
            text: s,
            style: TextStyle(
              fontFamily: KText.displayFace, fontSize: size, fontWeight: w, letterSpacing: -size * 0.02, height: height, color: c,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: f * wide);
    final rows = <(TextPainter Function(Color), double)>[
      if (b.owner.isNotEmpty) ((c) => line(b.owner, r * 0.115, FontWeight.w600, c, wide: 1.35), r * 0.09),
      ((c) => line(b.title, r * 0.205, FontWeight.w700, c), r * 0.10),
      ((c) => line(b.date, r * 0.115, FontWeight.w600, c, wide: 1.35), 0),
    ];
    final cut = _metal.at(0.0), lit = _metal.at(1);
    var h = 0.0;
    final laid = [for (final (f, gap) in rows) (f(cut), f(lit), gap)];
    for (final (tp, _, gap) in laid) {
      h += tp.height + gap;
    }
    var y = -h / 2;
    for (final (tp, hi, gap) in laid) {
      final x = -tp.width / 2;
      hi.paint(canvas, Offset(x, y) + lip);
      tp.paint(canvas, Offset(x, y));
      y += tp.height + gap;
      tp.dispose();
      hi.dispose();
    }
  }

  @override
  bool shouldRepaint(MedalPainter old) =>
      old.id != id || old.dark != dark || old.turn != turn || old.tip != tip || old.back != back || old.forceBack != forceBack || old.detail != detail;
}

/// The words cut into the back.
@immutable
class MedalBack {
  const MedalBack({required this.title, required this.date, this.owner = ''});
  final String title, date, owner;

  String get spoken => [if (owner.isNotEmpty) owner, title, date].join(', ');

  @override
  bool operator ==(Object other) =>
      other is MedalBack && other.title == title && other.date == date && other.owner == owner;

  @override
  int get hashCode => Object.hash(title, date, owner);
}

TextPainter _icon(IconData icon, double size, Paint c) => TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(fontFamily: icon.fontFamily, package: icon.fontPackage, fontSize: size, height: 1, foreground: c),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

TextPainter _figure(String s, double size, Paint c) => TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontFamily: KText.displayFace,
          fontSize: size,
          height: 1,
          fontWeight: FontWeight.w700,
          letterSpacing: -size * 0.04,
          foreground: c,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

/// Below about 120 px a medal is its figure alone; above it there is room for
/// the small mark and the ring of beads.
double _detailFor(double r) => r < 60 ? 0 : 1;

/// The parts of the motif and where they sit: a figure (with a small mark
/// above it as [fine] goes to 1), or the glyph alone. The last two values
/// are how proud of the field each part stands, and its opacity.
List<(TextPainter Function(Paint c), Offset at, double depth, double alpha)> _struckOn(MedalDie die, double fine) {
  final f = die.fieldR, glyph = die.motif.glyph, fig = die.motif.figure;
  if (fig == null) return [((c) => _icon(glyph, f * 1.18, c), Offset.zero, 1, 1)];
  final wide = switch (fig.length) { 1 => 1.36, 2 => 1.18, _ => 0.90 };
  // A figure's box is taller than the figure: letterSpacing trails the last
  // one and the room for descenders sits below, so centre what you see.
  final size = f * wide * (1.06 - 0.14 * fine);
  final y = f * (fig.length > 2 ? 0.06 : 0.12) * fine;
  return [
    if (fine > 0) ((c) => _icon(glyph, f * 0.36, c), Offset(0, -f * 0.60), 0.6, fine),
    ((c) => _figure(fig, size, c), Offset(size * 0.02, y + size * 0.063), 1, 1),
  ];
}

// ─── Painter: engraved outline ────────────────────────────────────────────────

/// A medal still to be struck: its outline cut into the page. [progress]
/// inks the rim clockwise from the top; null leaves it empty.
class MedalOutlinePainter extends CustomPainter {
  MedalOutlinePainter({
    required this.id,
    required this.progress,
    required this.ink,
    required this.fg,
    required this.lip,
    required this.track,
    this.detail,
  }) : super(repaint: detail);

  final String id;
  final double? progress;
  final Color ink, fg, lip, track;

  /// As [MedalPainter.detail].
  final Animation<double>? detail;

  @override
  void paint(Canvas canvas, Size size) {
    final box = size.shortestSide / 2;
    final w = progress == null ? math.max(1.2, box * 0.030) : math.max(1.8, math.min(4.4, box * 0.062));
    final r = box - w / 2 - 0.5;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    final outline = MedalDie.plainOutline(id, r);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = w;
    final p = progress;
    // The lower lip of the cut catches the light.
    canvas.drawPath(outline.shift(Offset(0, math.max(0.8, box * 0.022))), pen..color = lip);
    canvas.drawPath(outline, pen..color = p == null ? fg.withValues(alpha: 0.20) : track);

    if (p != null && p > 0) {
      final m = outline.computeMetrics().first;
      canvas.drawPath(
        m.extractPath(0, m.length * p),
        pen
          ..color = ink
          ..strokeCap = StrokeCap.round,
      );
    }

    final die = MedalDie(id, r);
    canvas.drawPath(
      die.fieldPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, box * 0.016)
        ..color = fg.withValues(alpha: 0.10),
    );
    final cut = fg.withValues(alpha: p == null ? 0.30 : 0.62);
    void put(TextPainter Function(Paint) of, Offset at, double alpha) {
      for (final (c, by) in [(lip, Offset(0, math.max(0.7, box * 0.018))), (cut, Offset.zero)]) {
        final tp = of(Paint()..color = c.withValues(alpha: c.a * alpha));
        tp.paint(canvas, at + by - Offset(tp.width / 2, tp.height / 2));
        tp.dispose();
      }
    }

    for (final (of, at, _, alpha) in _struckOn(die, detail?.value ?? _detailFor(r))) {
      put(of, at, alpha);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(MedalOutlinePainter old) =>
      old.id != id || old.progress != progress || old.ink != ink || old.fg != fg || old.lip != lip || old.track != track || old.detail != detail;
}
