import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/insights_models.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/insights_screen.dart';
import 'package:kynetix/services/insights_engine.dart';
import 'package:kynetix/services/insights_report_service.dart';
import 'package:kynetix/services/nutrition_momentum.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/widgets/badge_book.dart';
import 'package:kynetix/widgets/k_badge_medal.dart';
import 'package:kynetix/widgets/medal_stage.dart';
import 'package:kynetix/widgets/nutrition_momentum_widgets.dart';

// Badges in one place: the order they stand in on Profile's shelf, the page
// behind "See all", and the next badge on Nutrition opening that badge.

Achievement _won(String id, DateTime at, {bool isNew = false}) => AchievementRegistry.fromId(id, earnedAt: at, isNew: isNew)!;

AchievementProgress _going(String id, int current, int target, [String what = 'days logged']) =>
    AchievementProgress(id: id, current: current, target: target, label: '$current / $target $what');

Future<void> _seed(List<Achievement> won) async {
  SharedPreferences.setMockInitialValues({
    'insights_achievements_v1': jsonEncode([for (final a in won) a.toJson()]),
  });
  InsightsReportService.instance.clearMemory();
  await InsightsReportService.instance.init();
  ProfileService.instance.currentUserProfile = const UserProfile(
    name: 'Arjun', age: 25, gender: 'Male', height: 178, weight: 72, workoutDaysMin: 4, workoutDaysMax: 5, goal: 'Fat Loss',
  );
}

Widget _app(Widget home, {double scale = 1, bool reduced = false}) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: reduced),
        child: child!,
      ),
      home: home,
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });

  group('BadgeBook', () {
    test('the shelf: earned newest first, then the next one', () {
      final book = BadgeBook.of([
        _won('logged_first_day', DateTime(2026, 10, 9)),
        _won('pb_protein_day', DateTime(2026, 10, 9)),
        _won('gym_3_row', DateTime(2026, 10, 14)),
        _won('logged_30_days', DateTime(2026, 11, 14)),
        _won('logged_7_days', DateTime(2026, 10, 16)),
      ], [
        _going('protein_target_7_row', 2, 7),
        _going('logged_100_days', 65, 100),
        _going('gym_30_total', 0, 30, 'sessions'),
      ]);
      expect(
        book.shelf.map((e) => e.id),
        ['logged_30_days', 'logged_7_days', 'gym_3_row', 'pb_protein_day', 'logged_first_day', 'logged_100_days'],
        reason: 'same-day badges keep the later award in front; the closest one ends the shelf',
      );
      expect(book.next!.id, 'logged_100_days');
      expect(book.next!.standing, '65 of 100');
      expect(book.next!.countInWords, '65 of 100 days logged');
      expect(book.inProgress.map((e) => e.id), ['logged_100_days', 'protein_target_7_row']);
      expect(book.toCome.map((e) => e.id), contains('gym_30_total'), reason: 'nothing done towards it yet');
      expect(book.total, AchievementRegistry.allIds.length);
    });

    test('a young shelf is filled out, so there is always something to scroll to', () {
      final book = BadgeBook.of([_won('logged_first_day', DateTime(2026, 12, 20), isNew: true)], [_going('logged_7_days', 2, 7)]);
      expect(book.shelf, hasLength(BadgeBook.shelfFloor));
      expect(book.shelf.take(2).map((e) => e.id), ['logged_first_day', 'logged_7_days']);
      expect(book.shelf.first.standing, startsWith('New, '));
      expect(book.shelf.skip(2).every((e) => e.state == KMedalState.locked), isTrue);
      expect(BadgeBook.of(const [], const []).shelf, hasLength(BadgeBook.shelfFloor));
    });

    test('one already at its target waits for its award; it is not the next one', () {
      final book = BadgeBook.of(const [], [_going('logged_7_days', 7, 7), _going('logged_30_days', 9, 30)]);
      expect(book.next!.id, 'logged_30_days');
    });

    test('every badge says how it is earned, in the present', () {
      for (final id in AchievementRegistry.allIds) {
        // "Log meals on 7 days.", never "Logged meals on 7 days."
        expect(howToEarn(id), matches(RegExp(r'^(Log|Hit|Keep|Train|Average|End) ')), reason: id);
      }
    });
  });

  testWidgets('the shelf always shows part of one more medal, at any text size', (tester) async {
    await _seed([_won('logged_first_day', DateTime(2026, 10, 9)), _won('gym_3_row', DateTime(2026, 10, 14))]);
    for (final width in const [320.0, 360.0, 412.0]) {
      for (final scale in const [1.0, 1.5, 2.0]) {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(_app(const Scaffold(body: BadgeShelf()), scale: scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final edges = [
          for (final e in BadgeBook.current().shelf) tester.getRect(find.byKey(ValueKey('shelf-${e.id}'))).left,
        ];
        final cut = edges.where((x) => x < width && x + BadgeShelf.medal > width - 12);
        expect(cut, hasLength(1), reason: '$width at x$scale: one medal is cut by the edge');
      }
    }
    addTearDown(tester.view.reset);
  });

  testWidgets('a medal opens up close: earned ones can be held, the rest say how far', (tester) async {
    await _seed([_won('logged_30_days', DateTime(2026, 11, 14))]);
    await tester.pumpWidget(_app(const Scaffold(body: BadgeShelf())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 days logged'));
    await tester.pumpAndSettle();
    expect(find.byType(MedalStage), findsOneWidget);
    expect(find.textContaining('Earned 14 Nov'), findsOneWidget);
    expect(tester.widget<MedalStage>(find.byType(MedalStage)).back.spoken, 'Arjun, 30 days logged, 14 Nov 2026');
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    expect(find.byType(BadgesPage), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Perfect week'), 200, scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Perfect week'));
    await tester.pumpAndSettle();
    expect(find.byType(MedalStage), findsNothing);
    expect(find.text(howToEarn('perfect_week')), findsWidgets);
    expect(find.text('All badges'), findsNothing, reason: 'the reader came from there');
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('the pages hold at a small phone and large text, and with motion reduced', (tester) async {
    await _seed([
      for (final (i, id) in AchievementRegistry.allIds.take(7).indexed) _won(id, DateTime(2026, 10, 9 + i), isNew: i == 6),
    ]);
    addTearDown(tester.view.reset);
    for (final (width, scale) in const [(320.0, 1.0), (320.0, 1.5), (360.0, 2.0)]) {
      tester.view.physicalSize = Size(width, 640);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(_app(key(width, scale, const BadgesPage()), scale: scale, reduced: scale == 1.5));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'all badges at $width x$scale');
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final id in const ['logged_30_days', 'gym_100_total', 'quality_score_80_week']) {
        await tester.pumpWidget(_app(key(width, scale, BadgePage(key: ValueKey(id), id: id)), scale: scale, reduced: scale == 1.5));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$id at $width x$scale');
      }
    }
  });

  testWidgets('"New" is cleared once the page has been read, and a quick visit leaves no timer', (tester) async {
    await _seed([_won('logged_30_days', DateTime(2026, 11, 14), isNew: true)]);
    await tester.pumpWidget(_app(const BadgesPage()));
    await tester.pump(const Duration(milliseconds: 500));
    // The binding fails this test if the 3 s timer outlives the page.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(InsightsReportService.instance.newAchievementCount, 1);

    await tester.pumpWidget(_app(const BadgesPage()));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(InsightsReportService.instance.newAchievementCount, 0);
    expect(find.text('14 Nov'), findsOneWidget);
  });

  testWidgets('Next badge on Nutrition opens that badge, not Insights', (tester) async {
    await _seed(const []);
    var old = 0;
    await tester.pumpWidget(_app(Scaffold(
      body: ThisWeekCard(
        momentum: const NutritionMomentum(
          streak: StreakSnapshot(days: 2, best: 2, todayLogged: true, last7: [false, false, false, false, false, true, true], proteinDays: 0),
          challenges: [],
        ),
        nextBadge: _going('logged_7_days', 2, 7),
        onOpenBadges: () => old++,
      ),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next badge'));
    await tester.pumpAndSettle();
    final page = tester.widget<BadgePage>(find.byType(BadgePage));
    expect(page.id, 'logged_7_days');
    expect(find.byType(InsightsScreen), findsNothing);
    expect(old, 0);
    expect(find.text('A week of logs'), findsOneWidget);
    expect(find.byType(KTextAction), findsOneWidget, reason: 'and the way to the rest is on it');
  });
}

Widget key(double width, double scale, Widget child) => KeyedSubtree(key: ValueKey('$width$scale'), child: child);
