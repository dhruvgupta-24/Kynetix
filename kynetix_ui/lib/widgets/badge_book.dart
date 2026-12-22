import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/insights_models.dart';
import '../services/insights_engine.dart';
import '../services/insights_report_service.dart';
import '../services/persistence_service.dart';
import '../services/profile_service.dart';
import '../services/workout_service.dart';
import 'analytics_charts.dart' show shortDate;
import 'k_badge_medal.dart';
import 'medal_stage.dart';

// ─── Badges ───────────────────────────────────────────────────────────────────
// One reading of every badge (BadgeBook) and the places that show it: the
// shelf on Profile, the page behind "See all", and one badge up close.

/// One badge and where it stands.
@immutable
class BadgeEntry {
  const BadgeEntry({required this.badge, required this.state, this.progress});

  final Achievement badge;
  final KMedalState state;
  final AchievementProgress? progress;

  String get id => badge.id;
  bool get earned => state == KMedalState.earned;
  bool get isNew => earned && badge.isNew;

  /// "14 Nov", with the year once it is not this one.
  static String dateText(DateTime d) =>
      d.year == DateTime.now().year ? shortDate(d) : '${shortDate(d)} ${d.year}';

  /// "23 of 30".
  String? get count => progress == null ? null : '${progress!.current} of ${progress!.target}';

  /// "23 of 30 days logged": the count and what is being counted.
  String? get countInWords {
    final p = progress;
    if (p == null) return null;
    final what = p.label.contains(' / ') ? p.label.split(' / ').last.trim() : '${p.target}';
    return '${p.current} of $what';
  }

  /// The one line under a badge's name.
  String get standing {
    if (earned) return isNew ? 'New, ${dateText(badge.earnedAt)}' : dateText(badge.earnedAt);
    return count ?? 'Still to come';
  }

  /// The whole badge, spoken.
  String get spoken => switch (state) {
        KMedalState.earned => '${badge.title}. Earned ${dateText(badge.earnedAt)}${isNew ? '. New' : ''}',
        KMedalState.progress => '${badge.title}. In progress, ${countInWords ?? count}',
        KMedalState.locked => '${badge.title}. Still to come',
      };
}

/// Every badge, sorted into earned (newest first), in progress (closest
/// first) and still to come.
@immutable
class BadgeBook {
  const BadgeBook({required this.earned, required this.inProgress, required this.toCome});

  final List<BadgeEntry> earned, inProgress, toCome;

  int get total => earned.length + inProgress.length + toCome.length;

  /// The one closest to being earned.
  BadgeEntry? get next => inProgress.isNotEmpty ? inProgress.first : toCome.firstOrNull;

  BadgeEntry? find(String id) {
    for (final e in [...earned, ...inProgress, ...toCome]) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// Fewer than this on the shelf would leave nothing to scroll to.
  static const shelfFloor = 5;

  /// Earned (newest first), then the next one. A young shelf is filled out
  /// with the ones after that, so it always has something to reach for.
  List<BadgeEntry> get shelf {
    final up = [...inProgress, ...toCome];
    return [...earned, ...up.take(math.max(1, shelfFloor - earned.length))];
  }

  factory BadgeBook.of(List<Achievement> achievements, List<AchievementProgress> progress) {
    // Newest first; badges from the same day keep the later award in front.
    final order = [for (var i = 0; i < achievements.length; i++) i]
      ..sort((a, b) {
        final c = achievements[b].earnedAt.compareTo(achievements[a].earnedAt);
        return c != 0 ? c : b.compareTo(a);
      });
    final earned = [for (final i in order) BadgeEntry(badge: achievements[i], state: KMedalState.earned)];
    final have = {for (final a in achievements) a.id};
    final by = {for (final p in progress) p.id: p};
    final started = <BadgeEntry>[], waiting = <BadgeEntry>[];
    for (final p in progress) {
      final badge = have.contains(p.id) ? null : AchievementRegistry.fromId(p.id);
      if (badge != null && p.current > 0) {
        started.add(BadgeEntry(badge: badge, state: KMedalState.progress, progress: p));
      }
    }
    // Closest first. One already at its target is only waiting to be awarded
    // (the next recompute does it), so it is never "the next one".
    double rank(BadgeEntry e) => e.progress!.fraction >= 1 ? -1 : e.progress!.fraction;
    started.sort((a, b) => rank(b).compareTo(rank(a)));
    final under = {for (final e in started) e.id};
    for (final id in AchievementRegistry.allIds) {
      if (have.contains(id) || under.contains(id)) continue;
      waiting.add(BadgeEntry(badge: AchievementRegistry.fromId(id)!, state: KMedalState.locked, progress: by[id]));
    }
    return BadgeBook(earned: earned, inProgress: started, toCome: waiting);
  }

  static Object? _key;
  static BadgeBook? _last;

  /// The signed-in account's badges. Working out progress walks every logged
  /// day, so it is done again only when the logs, the workouts, the profile
  /// or the badges themselves change.
  static BadgeBook current() {
    final service = InsightsReportService.instance;
    final achievements = service.achievements;
    final key = (
      achievements.map((a) => '${a.id}${a.earnedAt.millisecondsSinceEpoch}${a.isNew}').join('|'),
      PersistenceService.dayLogNotifier.value,
      PersistenceService.lastLogsChangedAt,
      PersistenceService.lastDayLogsHydratedAt,
      PersistenceService.sessionEpoch,
      WorkoutService.instance.lastWorkoutsChangedAt,
      ProfileService.instance.currentUserProfile,
    );
    final last = _last;
    if (last != null && key == _key) return last;
    _key = key;
    return _last = BadgeBook.of(achievements, service.progress);
  }
}

// ─── Ways in ──────────────────────────────────────────────────────────────────

/// Opens one badge up close. [heroTag] is the tag on the medal that was
/// tapped, so it is that medal that grows. [linkToAll] offers the way to the
/// rest; leave it out when that is where the reader came from.
Future<void> openBadge(BuildContext context, String id, {Object? heroTag, bool linkToAll = true}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BadgePage(id: id, heroTag: heroTag, linkToAll: linkToAll)),
    );

Future<void> openAllBadges(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const BadgesPage()));

/// A medal that grows into the page it opens.
class BadgeHero extends StatelessWidget {
  const BadgeHero({super.key, required this.entry, required this.size, required this.tag, this.child});
  final BadgeEntry entry;
  final double size;
  final Object? tag;

  /// Drawn instead of the resting medal (the one in the hand).
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final at = child ?? KBadgeMedal(id: entry.id, size: size, state: entry.state, progress: entry.progress?.fraction);
    if (tag == null || KMotion.reduced(context)) return at;
    return Hero(
      tag: tag!,
      transitionOnUserGestures: true,
      // In flight it is the resting medal, never the one in the hand: the
      // large one, scaled, taking on its finer detail as it grows.
      flightShuttleBuilder: (_, flight, _, _, _) => FittedBox(
        child: KBadgeMedal(
          id: entry.id,
          size: BadgePage.medalSize,
          state: entry.state,
          progress: entry.progress?.fraction,
          detail: flight,
        ),
      ),
      child: at,
    );
  }
}

// ─── The shelf ────────────────────────────────────────────────────────────────

/// Profile's row of medals, standing on a ledge. It runs edge to edge and
/// always shows part of one more, so it is plain that it scrolls.
class BadgeShelf extends StatelessWidget {
  const BadgeShelf({super.key});

  static const double medal = 76;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: InsightsReportService.instance,
        builder: (context, _) {
          final book = BadgeBook.current();
          final items = book.shelf;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(KSpacing.p, 0, KSpacing.p - 4, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: 'Badges', style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
                            TextSpan(
                              text: '   ${book.earned.length} of ${book.total}',
                              style: KText.numSmall.copyWith(color: KColor.textMuted, fontWeight: FontWeight.w500),
                            ),
                          ]),
                        ),
                      ),
                    ),
                    KTextAction(
                      'See all',
                      semanticLabel: 'See all badges',
                      haptic: false,
                      onTap: () => openAllBadges(context),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: KSpacing.xs),
              LayoutBuilder(
                builder: (context, box) {
                  // As many whole medals as fit beside half of the next one.
                  final scale = MediaQuery.textScalerOf(context).scale(12.5) / 12.5;
                  final room = box.maxWidth - KSpacing.p - medal * 0.55;
                  final least = 104 * math.max(1.0, 0.45 + 0.6 * scale);
                  final width = room / math.max(1, (room / least).floor());
                  return Stack(
                    children: [
                      const Positioned(left: 0, right: 0, top: medal, child: _Ledge()),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.only(left: KSpacing.p, right: KSpacing.p - KSpacing.md),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final e in items) _ShelfItem(key: ValueKey('shelf-${e.id}'), entry: e, width: width),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          );
        },
      );
}

/// The edge the medals stand on: a lit lip and the shade under it.
class _Ledge extends StatelessWidget {
  const _Ledge();

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: 1, child: ColoredBox(color: KColor.fg.withValues(alpha: KColor.isDark ? 0.20 : 0.16))),
            SizedBox(
              height: 9,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: KColor.isDark
                        ? [KColor.card, KColor.card.withValues(alpha: 0)]
                        : [KColor.fg.withValues(alpha: 0.05), KColor.fg.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}

class _ShelfItem extends StatelessWidget {
  const _ShelfItem({super.key, required this.entry, required this.width});
  final BadgeEntry entry;
  final double width;

  @override
  Widget build(BuildContext context) {
    final tag = 'shelf:${entry.id}';
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.only(right: KSpacing.md),
        child: Pressable(
          onTap: () => openBadge(context, entry.id, heroTag: tag),
          semanticLabel: entry.spoken,
          borderRadius: KRadius.md,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Transform.translate(
                offset: Offset(0, KBadgeMedal.footGap(entry.id, BadgeShelf.medal)),
                child: BadgeHero(entry: entry, size: BadgeShelf.medal, tag: tag),
              ),
              const SizedBox(height: KSpacing.md),
              Text(
                entry.badge.title,
                style: KText.caption.copyWith(
                  fontSize: 12.5,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: entry.earned ? KColor.textPrimary : KColor.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                entry.standing,
                style: KText.caption.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: entry.isNew ? KColor.textPrimary : KColor.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Every badge ──────────────────────────────────────────────────────────────

/// The page behind "See all": earned with their dates, the ones under way,
/// and the ones still to come.
class BadgesPage extends StatefulWidget {
  const BadgesPage({super.key});

  @override
  State<BadgesPage> createState() => _BadgesPageState();
}

class _BadgesPageState extends State<BadgesPage> {
  /// "New" stays long enough to be seen, then has done its work.
  Timer? _seen;

  @override
  void initState() {
    super.initState();
    _seen = Timer(const Duration(seconds: 3), () {
      if (mounted) InsightsReportService.instance.markAchievementsViewed().ignore();
    });
  }

  @override
  void dispose() {
    _seen?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return KPage(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Badges', style: KText.h2),
      ),
      body: ListenableBuilder(
        listenable: InsightsReportService.instance,
        builder: (context, _) {
          final book = BadgeBook.current();
          return ListView(
            padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, bottom + KSpacing.xxxl),
            children: [
              _Tally(earned: book.earned.length, total: book.total),
              if (book.earned.isNotEmpty) ...[
                const SizedBox(height: KSpacing.xxl),
                _EarnedGrid(entries: book.earned),
              ],
              if (book.inProgress.isNotEmpty) ...[
                const SizedBox(height: KSpacing.xxxl),
                const _Heading('In progress'),
                for (final e in book.inProgress) _BadgeRow(entry: e, last: e == book.inProgress.last),
              ],
              if (book.toCome.isNotEmpty) ...[
                const SizedBox(height: KSpacing.xxxl),
                const _Heading('Still to come'),
                for (final e in book.toCome) _BadgeRow(entry: e, last: e == book.toCome.last),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Tally extends StatelessWidget {
  const _Tally({required this.earned, required this.total});
  final int earned, total;

  @override
  Widget build(BuildContext context) => Semantics(
        label: '$earned of $total badges earned',
        excludeSemantics: true,
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: '$earned', style: KText.numDisplay.copyWith(fontSize: 56)),
            TextSpan(text: '  of $total earned', style: KText.h3.copyWith(color: KColor.textSecondary)),
          ]),
        ),
      );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: KSpacing.xs),
        child: Semantics(
          header: true,
          child: Text(text, style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
      );
}

class _EarnedGrid extends StatelessWidget {
  const _EarnedGrid({required this.entries});
  final List<BadgeEntry> entries;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final across = (box.maxWidth / (104 * math.max(1.0, 0.4 + 0.62 * scale))).floor().clamp(1, 4);
          final width = box.maxWidth / across;
          final medal = math.min(92.0, width - KSpacing.lg);
          return Wrap(
            runSpacing: KSpacing.xxl,
            children: [
              for (final e in entries)
                SizedBox(
                  key: ValueKey('achievement_${e.id}'),
                  width: width,
                  child: Pressable(
                    onTap: () => openBadge(context, e.id, heroTag: 'all:${e.id}', linkToAll: false),
                    semanticLabel: e.spoken,
                    borderRadius: KRadius.md,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: KSpacing.xs),
                      child: Column(
                        children: [
                          BadgeHero(entry: e, size: medal, tag: 'all:${e.id}'),
                          const SizedBox(height: KSpacing.md),
                          Text(
                            e.badge.title,
                            textAlign: TextAlign.center,
                            style: KText.caption.copyWith(fontSize: 13, height: 1.3, fontWeight: FontWeight.w600, color: KColor.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            e.standing,
                            textAlign: TextAlign.center,
                            style: KText.caption.copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                              color: e.isNew ? KColor.textPrimary : KColor.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
}

class _BadgeRow extends StatelessWidget {
  const _BadgeRow({required this.entry, required this.last});
  final BadgeEntry entry;

  /// The last of its group: no rule under it.
  final bool last;

  @override
  Widget build(BuildContext context) {
    final going = entry.state == KMedalState.progress;
    return Column(
      children: [
        Pressable(
          key: ValueKey('achievement_${entry.id}'),
          onTap: () => openBadge(context, entry.id, heroTag: 'all:${entry.id}', linkToAll: false),
          semanticLabel: '${entry.spoken}. ${entry.badge.description}',
          borderRadius: KRadius.sm,
          scale: 0.985,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              children: [
                BadgeHero(entry: entry, size: 56, tag: 'all:${entry.id}'),
                const SizedBox(width: KSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.badge.title,
                        style: KText.h3.copyWith(color: going ? KColor.textPrimary : KColor.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        going ? '${entry.countInWords}' : howToEarn(entry.id),
                        style: KText.caption.copyWith(
                          fontSize: 12.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: going ? KColor.textSecondary : KColor.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!last) const KHairline(indent: 72),
      ],
    );
  }
}

/// What it takes, for a badge not earned yet. The registry's descriptions
/// are written for the day it is won ("Logged meals on 7 days").
String howToEarn(String id) => switch (id) {
      'logged_first_day' => 'Log your first meal.',
      'logged_7_days' => 'Log meals on 7 days.',
      'logged_30_days' => 'Log meals on 30 days.',
      'logged_100_days' => 'Log meals on 100 days.',
      'protein_target_3_row' => 'Hit your protein target 3 days in a row.',
      'protein_target_7_row' => 'Hit your protein target 7 days in a row.',
      'cal_adherence_week' => 'Keep calories on target every day you log in a week.',
      'perfect_week' => 'Hit calories and protein every day, Monday to Sunday.',
      'gym_3_row' => 'Train 3 days in a row.',
      'gym_30_total' => 'Log 30 workouts.',
      'gym_100_total' => 'Log 100 workouts.',
      'quality_score_80_week' => 'Average a meal quality of 80 or more for a week.',
      'first_monthly_report' => 'Log meals on 10 days of one month.',
      'improvement_month' => 'End a month hitting your calories more often than you began it.',
      'pb_protein_day' => 'Log a day with some protein in it.',
      _ => AchievementRegistry.fromId(id)?.description ?? '',
    };

// ─── One badge ────────────────────────────────────────────────────────────────

/// One badge up close. An earned one can be picked up and turned
/// ([MedalStage]); the rest show how far along they are.
class BadgePage extends StatefulWidget {
  const BadgePage({super.key, required this.id, this.heroTag, this.linkToAll = true});
  final String id;
  final Object? heroTag;
  final bool linkToAll;

  static const double medalSize = 232;

  @override
  State<BadgePage> createState() => _BadgePageState();
}

class _BadgePageState extends State<BadgePage> {
  bool _touched = false;

  /// Read once: "New" and the date must not change under the reader when the
  /// badge is marked as seen.
  late final BadgeEntry? _entry = BadgeBook.current().find(widget.id);

  @override
  void initState() {
    super.initState();
    // Opening the only new badge is seeing it.
    final service = InsightsReportService.instance;
    if ((_entry?.isNew ?? false) && service.newAchievementCount == 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) => service.markAchievementsViewed().ignore());
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = _entry;
    final reduced = KMotion.reduced(context);
    return KPage(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (widget.linkToAll)
            Padding(
              padding: const EdgeInsets.only(right: KSpacing.lg),
              child: KTextAction('All badges', haptic: false, onTap: () => openAllBadges(context)),
            ),
        ],
      ),
      body: e == null
          ? const SizedBox.shrink()
          : SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.xxxl),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight, minWidth: box.maxWidth),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // A little above the middle reads as the middle.
                        BadgeHero(
                          entry: e,
                          size: BadgePage.medalSize,
                          tag: widget.heroTag,
                          child: e.earned
                              ? MedalStage(
                                  id: e.id,
                                  size: BadgePage.medalSize,
                                  back: MedalBack(
                                    title: e.badge.title,
                                    date: '${shortDate(e.badge.earnedAt)} ${e.badge.earnedAt.year}',
                                    owner: (ProfileService.instance.currentUserProfile?.name ?? '').trim(),
                                  ),
                                  semanticLabel: '${e.badge.title} medal',
                                  greet: ModalRoute.of(context)?.animation,
                                  onTouched: () => setState(() => _touched = true),
                                )
                              : null,
                        ),
                        const SizedBox(height: KSpacing.xxxl + KSpacing.xs),
                        Semantics(header: true, child: Text(e.badge.title, textAlign: TextAlign.center, style: KText.h1)),
                        const SizedBox(height: KSpacing.sm),
                        ConstrainedBox(
                          // A short measure breaks two sentences more evenly.
                          constraints: BoxConstraints(maxWidth: MediaQuery.textScalerOf(context).scale(270)),
                          child: Text(
                            e.earned ? e.badge.description : howToEarn(e.id),
                            textAlign: TextAlign.center,
                            style: KText.body.copyWith(color: KColor.textSecondary),
                          ),
                        ),
                        const SizedBox(height: KSpacing.lg),
                        if (e.earned)
                          Text(
                            'Earned ${BadgeEntry.dateText(e.badge.earnedAt)}, ${agoText(e.badge.earnedAt)}',
                            textAlign: TextAlign.center,
                            style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted, fontFeatures: const [FontFeature.tabularFigures()]),
                          )
                        else if (e.progress != null)
                          _HowFar(entry: e)
                        else
                          Text('Still to come', style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted)),
                        const SizedBox(height: KSpacing.xxl),
                        if (e.earned)
                          // Gone once it has been picked up; its room stays.
                          AnimatedOpacity(
                            opacity: _touched ? 0 : 1,
                            duration: KMotion.of(context, KMotion.standard),
                            child: Text(
                              reduced ? 'Tap it to see the back.' : 'Tilt it with a finger. Flick to spin it, tap to turn it over.',
                              textAlign: TextAlign.center,
                              style: KText.caption.copyWith(color: KColor.textMuted),
                            ),
                          ),
                        const SizedBox(height: kToolbarHeight),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// "23 of 30 days logged" and what is left.
class _HowFar extends StatelessWidget {
  const _HowFar({required this.entry});
  final BadgeEntry entry;

  @override
  Widget build(BuildContext context) {
    final p = entry.progress!;
    final left = math.max(0, p.target - p.current);
    return MergeSemantics(
      child: Column(
        children: [
          Text(
            entry.countInWords!,
            textAlign: TextAlign.center,
            style: KText.numMedium.copyWith(fontSize: 18),
          ),
          if (left > 0) ...[
            const SizedBox(height: 4),
            Text('$left to go', style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted)),
          ],
        ],
      ),
    );
  }
}
