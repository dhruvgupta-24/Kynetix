import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../services/hypertrophy_volume_service.dart';
import '../services/recovery_service.dart';
import '../services/workout_service.dart' show AcwrBand;
import '../ui/k_segmented.dart';
import 'muscle_body_map.dart';
import 'muscle_regions.dart';

// ─── The body hub ─────────────────────────────────────────────────────────────
// Your body, front and back, as the answer to "what can I train?".
//
// Recovery: a muscle glows ember the moment it has been trained and cools to
// full ink as it recovers; left alone for over a week it fades to graphite,
// gone cold. This week: ink fills in with the week's sets, full at ten, ember
// past twenty. Tap a muscle to read it; the list below says the same in words
// for anyone who can't use the picture.
//
// Colours and sentences come from the functions here, so they always agree.

/// Hours after which an untrained muscle counts as gone cold.
const kColdHours = 7 * 24;

/// A muscle's colour [hours] after it was trained; null when it never was.
Color? recoveryColor(int hours) {
  if (hours < 0) return null;
  // Still clearly ember until it is ready (24 hours, as RecoveryService
  // counts), then ink within a few hours, so colour and words agree.
  final cooling = Color.lerp(KColor.ember, KColor.ink, 0.26)!;
  if (hours < 24) return Color.lerp(KColor.ember, cooling, hours / 24);
  if (hours < 28) return Color.lerp(cooling, KColor.ink, (hours - 23) / 5);
  if (hours < kColdHours) return KColor.ink;
  // Cools to a grey that is still a step above a muscle never trained.
  final cold = Color.lerp(KColor.ink, KColor.card, 0.72)!;
  return Color.lerp(KColor.ink, cold, ((hours - kColdHours) / 72 + 0.45).clamp(0.0, 1.0));
}

/// A muscle's colour for [sets] this week; null for none.
Color? weekColor(double sets) {
  if (sets <= 0) return null;
  if (sets > HypertrophyVolumeService.optimalMax) return KColor.ember;
  final floor = Color.lerp(KColor.ink, KColor.card, 0.72)!;
  return Color.lerp(floor, KColor.ink, (sets / HypertrophyVolumeService.optimalMin).clamp(0.0, 1.0));
}

/// What recovery means for one muscle, in a sentence or two.
String recoveryLine(int hours, {DateTime? now}) {
  if (hours < 0) return 'Not trained yet.';
  final n = now ?? DateTime.now();
  final when = agoText(n.subtract(Duration(hours: hours)), now: n);
  if (hours < 24) {
    final left = 24 - hours;
    return 'Trained $when. Ready in about ${plural(left, 'hour')}.';
  }
  if (hours < 48) return 'Trained $when. Ready to go again.';
  if (hours < kColdHours) return 'Trained $when. Fully rested.';
  return 'Last trained $when. It has gone cold.';
}

/// What this week's sets mean for one muscle.
String weekLine(MuscleVolumeProgress m) {
  final sets = m.effectiveSets;
  final said = '${plural(sets, 'set')} this week';
  if (sets <= 0) return 'No sets yet this week. Ten is a good week.';
  if (m.isUnder) return '$said. ${plural((m.optimalFloor - sets).ceil(), 'more', plural: 'more')} reaches ten, where growth picks up.';
  if (m.isOptimal) return '$said. Right in the 10 to 20 that builds muscle.';
  return '$said. Past 20, extra sets mostly add fatigue.';
}

/// `Chest`, `Chest and back`, `Chest, back and lats`.
String nameList(List<String> names) {
  if (names.isEmpty) return '';
  final n = [names.first, for (final x in names.skip(1)) x.toLowerCase()];
  if (n.length == 1) return n.single;
  return '${n.sublist(0, n.length - 1).join(', ')} and ${n.last}';
}

/// "Chest is", but "quads are" and "back and lats are".
bool _many(List<String> names) => names.length != 1 || names.single.toLowerCase().endsWith('s');

/// The picture's summary while no muscle is picked.
({String title, String body}) recoverySummary(RecoveryReport r) {
  if (r.muscles.isEmpty) {
    return (title: 'Fresh', body: 'Train something and it lights up here, then cools as it recovers.');
  }
  final hot = [for (final m in r.muscles) if (m.state == RecoveryState.recovering) m.muscleGroup];
  final cold = [for (final m in r.muscles) if (m.hoursSinceLastTraining >= kColdHours) m.muscleGroup];
  final body = [
    if (hot.isEmpty)
      'Everything you train is ready.'
    else if (hot.length > 4)
      '${nameList(hot.take(3).toList())} and ${hot.length - 3} more are still recovering.'
    else
      '${nameList(hot)} ${_many(hot) ? 'are' : 'is'} still recovering.',
    if (cold.isNotEmpty) '${nameList(cold.take(3).toList())} ${_many(cold) ? 'have' : 'has'} gone cold.',
  ].join(' ');
  return (title: '${(r.overallReadiness * 100).round()}% ready', body: body);
}

({String title, String body}) weekSummary(WeeklyHypertrophyReport w) {
  if (w.isEmpty) return (title: 'No sets yet', body: 'This week starts empty. Each muscle fills in as you log.');
  final good = [for (final m in w.muscles) if (m.isOptimal) m.muscle];
  final over = [for (final m in w.muscles) if (m.isHigh) m.muscle];
  final body = [
    if (good.isEmpty && over.isEmpty)
      'Ten a muscle is where growth picks up.'
    else if (good.isNotEmpty)
      '${nameList(good)} ${_many(good) ? 'are' : 'is'} in the 10 to 20 that builds muscle.',
    if (over.isNotEmpty) '${nameList(over)} ${_many(over) ? 'are' : 'is'} past 20.',
  ].join(' ');
  return (title: '${plural(w.totalWorkingSets, 'set')} this week', body: body);
}

enum _Mode { recovery, week }

/// One muscle group as the picture sees it.
class _Muscle {
  _Muscle(this.name, this.color, this.line, this.short, {this.bar})
      : regions = {for (final part in name.split('&')) ...muscleRegionsFor(part)},
        view = muscleTargetFor(name)?.view;
  final String name;
  final Color? color;
  final String line;

  /// The figure in the list ("yesterday", "6 sets").
  final String short;

  /// Share of a good week, for the list's bar.
  final double? bar;
  final Set<String> regions;
  final BodyView? view;
}

class BodyHub extends StatefulWidget {
  const BodyHub({
    super.key,
    required this.recovery,
    required this.week,
    required this.load,
    this.loadRatio,
    this.sleepHours,
    this.hrvMs,
  });

  final RecoveryReport recovery;
  final WeeklyHypertrophyReport week;

  /// How this week's work compares with the last four.
  final AcwrBand load;
  final double? loadRatio;
  final double? sleepHours, hrvMs;

  @override
  State<BodyHub> createState() => _BodyHubState();
}

class _BodyHubState extends State<BodyHub> {
  _Mode _mode = _Mode.recovery;
  bool _list = false;

  /// The picked muscle: a region on one side of the body.
  (BodyView, String)? _pick;

  List<_Muscle> _muscles() => switch (_mode) {
        _Mode.recovery => [
            for (final m in widget.recovery.muscles)
              _Muscle(
                m.muscleGroup,
                recoveryColor(m.hoursSinceLastTraining),
                recoveryLine(m.hoursSinceLastTraining),
                agoText(DateTime.now().subtract(Duration(hours: m.hoursSinceLastTraining))),
              ),
          ],
        _Mode.week => [
            for (final m in widget.week.muscles)
              _Muscle(
                m.muscle,
                weekColor(m.effectiveSets),
                weekLine(m),
                m.setsDisplay == '1 sets' ? '1 set' : m.setsDisplay,
                bar: m.effectiveSets / m.optimalCeiling,
              ),
          ],
      };

  /// The group a region belongs to on [view]. Rear delts and shoulders share
  /// a region; the side you look at decides. Several groups can share one
  /// (back and lats): the first wins, and recovery lists the latest first.
  static _Muscle? _groupAt(List<_Muscle> all, BodyView view, String region) {
    _Muscle? any;
    for (final m in all) {
      if (!m.regions.contains(region)) continue;
      if (m.view == view) return m;
      any ??= m;
    }
    return any;
  }

  static Map<String, Color> _colors(List<_Muscle> all, BodyView view) {
    final out = <String, Color>{};
    for (final region in view == BodyView.front ? kFrontRegions : kBackRegions) {
      final c = _groupAt(all, view, region)?.color;
      if (c != null) out[region] = c;
    }
    return out;
  }

  void _tap(BodyView view, String? region, List<_Muscle> all) {
    final m = region == null ? null : _groupAt(all, view, region);
    final next = region == null || _pick == (view, region) ? null : (view, region);
    if (next == _pick) return;
    KHaptics.select();
    // Every region of the group lifts together, so remember one of them.
    setState(() => _pick = next == null ? null : (view, m?.regions.firstWhere((r) => r == region, orElse: () => region!) ?? region!));
  }

  @override
  Widget build(BuildContext context) {
    final all = _muscles();
    final pick = _pick;
    final picked = pick == null ? null : _groupAt(all, pick.$1, pick.$2);
    final lifted = pick == null ? const <String>{} : {pick.$2, ...?picked?.regions};
    final said = pick != null
        ? (
            title: picked?.name ?? _regionName(pick.$2),
            body: picked?.line ?? (_mode == _Mode.recovery ? 'Not trained yet.' : 'Not counted on its own.'),
          )
        : _mode == _Mode.recovery
            ? recoverySummary(widget.recovery)
            : weekSummary(widget.week);

    return KCard(
      borderRadius: KRadius.xl,
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.lg, KSpacing.lg, KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KSegmented<_Mode>(
            height: 48,
            segments: const [KSegment(_Mode.recovery, 'Recovery'), KSegment(_Mode.week, 'This week')],
            value: _mode,
            onChanged: (m) => setState(() {
              _mode = m;
              _pick = null;
            }),
          ),
          const SizedBox(height: KSpacing.lg),
          KWhenSeen(
            builder: (context, seen) => LayoutBuilder(
              builder: (context, box) {
                final each = (box.maxWidth - KSpacing.md) / 2;
                final height = math.min(each * 1280 / 727, 330.0);
                Widget side(BodyView view, String label) => Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Semantics(
                            label: '$label of the body. ${said.title}. ${said.body} Use the list below to hear each muscle.',
                            excludeSemantics: true,
                            child: MuscleBodyMap(
                              view: view,
                              wave: true,
                              height: height,
                              // Before it is seen the body rests; then the
                              // colours rise from the feet.
                              muscleColorMap: seen ? _colors(all, view) : const {},
                              selected: pick?.$1 == view ? lifted : const {},
                              onMuscleTap: (r) => _tap(view, r, all),
                            ),
                          ),
                          const SizedBox(height: KSpacing.xs),
                          ExcludeSemantics(
                            child: Text(label, textAlign: TextAlign.center, style: KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted)),
                          ),
                        ],
                      ),
                    );
                return Row(
                  children: [
                    side(BodyView.front, 'Front'),
                    const SizedBox(width: KSpacing.md),
                    side(BodyView.back, 'Back'),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: KSpacing.md),
          _Readout(title: said.title, body: said.body),
          const SizedBox(height: KSpacing.md),
          _Legend(mode: _mode),
          const SizedBox(height: KSpacing.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: KTextAction(
              _list ? 'Hide the list' : 'See every muscle',
              haptic: false,
              onTap: () => setState(() => _list = !_list),
            ),
          ),
          KEaseSize(
            child: _list
                ? Column(
                    children: [
                      for (var i = 0; i < all.length; i++) ...[
                        if (i > 0) const KHairline(),
                        _MuscleRow(muscle: all[i]),
                      ],
                      if (all.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
                          child: Text('Nothing trained yet.', style: KText.caption.copyWith(color: KColor.textMuted)),
                        ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
          const KHairline(),
          _LoadLine(band: widget.load, ratio: widget.loadRatio, sleepHours: widget.sleepHours, hrvMs: widget.hrvMs),
        ],
      ),
    );
  }

  static String _regionName(String region) => switch (region) {
        'upper-back' => 'Upper back',
        'lower-back' => 'Lower back',
        'gluteal' => 'Glutes',
        'hamstring' => 'Hamstrings',
        'quadriceps' => 'Quads',
        'deltoids' => 'Shoulders',
        'trapezius' => 'Traps',
        'forearm' => 'Forearms',
        'tibialis' => 'Shins',
        'hip-flexors' => 'Hip flexors',
        _ => '${region[0].toUpperCase()}${region.substring(1)}',
      };
}

/// The line under the body: a muscle's name and state, or the whole body's.
/// A new one slides in as the old one fades.
class _Readout extends StatelessWidget {
  const _Readout({required this.title, required this.body});
  final String title, body;

  @override
  Widget build(BuildContext context) => KEaseSize(
        child: Semantics(
          liveRegion: true,
          child: AnimatedSwitcher(
            duration: KMotion.of(context, KMotion.standard),
            reverseDuration: KMotion.of(context, KMotion.instant),
            switchInCurve: KMotion.easeOut,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topLeft,
              children: [
                for (final p in previous) Positioned(left: 0, right: 0, top: 0, child: p),
                ?current,
              ],
            ),
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.12), end: Offset.zero).animate(a),
                child: child,
              ),
            ),
            child: SizedBox(
              key: ValueKey('$title|$body'),
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: KText.h1.copyWith(fontSize: 24)),
                  const SizedBox(height: 2),
                  Text(body, style: KText.body.copyWith(color: KColor.textSecondary, height: 1.4)),
                ],
              ),
            ),
          ),
        ),
      );
}

class _Legend extends StatelessWidget {
  const _Legend({required this.mode});
  final _Mode mode;

  @override
  Widget build(BuildContext context) {
    final items = switch (mode) {
      _Mode.recovery => [
          (recoveryColor(0)!, 'Just trained'),
          (recoveryColor(72)!, 'Ready'),
          (recoveryColor(kColdHours + 72)!, 'Gone cold'),
        ],
      _Mode.week => [
          (weekColor(2)!, 'A start'),
          (weekColor(10)!, '10 sets or more'),
          (weekColor(21)!, 'Past 20'),
        ],
    };
    return ExcludeSemantics(
      child: Wrap(
        spacing: KSpacing.lg,
        runSpacing: KSpacing.xs,
        children: [
          for (final (c, label) in items)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 9, height: 9, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Flexible(child: Text(label, style: KText.caption.copyWith(color: KColor.textSecondary))),
              ],
            ),
        ],
      ),
    );
  }
}

class _MuscleRow extends StatelessWidget {
  const _MuscleRow({required this.muscle});
  final _Muscle muscle;

  @override
  Widget build(BuildContext context) {
    final m = muscle;
    final bar = m.bar;
    return Semantics(
      label: '${m.name}. ${m.line}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(color: m.color ?? KColor.track, shape: BoxShape.circle),
                ),
                const SizedBox(width: KSpacing.md),
                Expanded(child: Text(m.name, style: KText.bodyMedium)),
                const SizedBox(width: KSpacing.sm),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.36),
                  child: Text(m.short, textAlign: TextAlign.end, style: KText.numSmall.copyWith(color: KColor.textSecondary)),
                ),
              ],
            ),
            if (bar != null) ...[
              const SizedBox(height: 8),
              // The tick marks ten sets, half way along a twenty-set bar.
              Stack(
                alignment: Alignment.center,
                children: [
                  KBar(progress: bar, colors: [m.color ?? KColor.track], height: 5),
                  Container(width: 1.5, height: 11, color: KColor.textMuted),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// This week against your usual, and last night's sleep when it is known.
class _LoadLine extends StatelessWidget {
  const _LoadLine({required this.band, this.ratio, this.sleepHours, this.hrvMs});
  final AcwrBand band;
  final double? ratio, sleepHours, hrvMs;

  @override
  Widget build(BuildContext context) {
    final hot = switch (band) {
      AcwrBand.elevated || AcwrBand.high || AcwrBand.extreme => true,
      _ => false,
    };
    final r = ratio;
    final title = switch (band) {
      AcwrBand.building => 'Finding your usual week',
      _ when r != null => '${amount(r)}× your usual week',
      _ => '${band.label} week',
    };
    final synced = [
      if (sleepHours != null) 'Slept ${sleepHours!.toStringAsFixed(1)} h',
      if (hrvMs != null) 'heart rate variability ${hrvMs!.round()} ms',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: KSpacing.md, bottom: KSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: KIcon(
                  hot ? Icons.trending_up_rounded : Icons.check_circle_outline_rounded,
                  color: hot ? KColor.ember : KColor.textSecondary,
                  size: KIcons.md,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: KText.bodyMedium.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(band.coachingInsight, style: KText.caption.copyWith(color: KColor.textSecondary, height: 1.4)),
                    if (synced.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text('${synced.join(', ')}.', style: KText.caption.copyWith(color: KColor.textSecondary)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
