import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/day_status.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/widgets/analytics_charts.dart' show dayDate;
import 'package:kynetix/widgets/consistency_heatmap.dart';

void main() {
  group('ConsistencyScene', () {
    test('lays out 16 Monday-first weeks ending in the current week', () {
      final today = DateTime(2026, 10, 21); // a Wednesday
      final scene = ConsistencyScene.build(today, (_) => DayMark.none);
      expect(scene.start, DateTime(2026, 7, 6));
      expect(scene.start.weekday, DateTime.monday);
      expect(scene.todayCol, 15);
      expect(scene.todayRow, 2);
      expect(scene.dayAt(15, 2), today);
      // Thursday to Sunday of this week are still to come.
      for (var r = 3; r < 7; r++) {
        expect(scene.markAt(15, r), isNull);
      }
      expect(scene.markAt(15, 2), DayMark.none);
      expect(scene.summary, '0 days logged in the last 16 weeks');
    });

    test('counts logged days and a streak that waits for an open today', () {
      final today = DateTime(2026, 10, 21);
      DayMark markOf(DateTime d) {
        final ago = DateTime.utc(2026, 10, 21).difference(DateTime.utc(d.year, d.month, d.day)).inDays;
        if (ago == 1) return DayMark.completed;
        if (ago == 2) return DayMark.logged;
        if (ago == 5) return DayMark.logged;
        return DayMark.none;
      }

      final scene = ConsistencyScene.build(today, markOf);
      expect(scene.loggedDays, 3);
      expect(scene.streak, 2);
      expect(scene.summary, '3 days logged in the last 16 weeks · 2 day streak');
    });

    test('day maths survives a daylight saving change inside the window', () {
      final today = DateTime(2026, 11, 4);
      final scene = ConsistencyScene.build(today, (_) => DayMark.logged);
      expect(scene.todayCol, 15);
      expect(scene.dayAt(scene.todayCol, scene.todayRow), today);
      expect(scene.streak, scene.loggedDays);
    });
  });

  group('ConsistencyGeometry', () {
    test('a tap anywhere on a square (or its trailing gap) resolves to that square', () {
      const geo = ConsistencyGeometry(origin: Offset(14, 16), cell: 12, gap: 3);
      for (final (c, r) in const [(0, 0), (7, 3), (15, 6)]) {
        final rect = geo.rectFor(c, r);
        expect(geo.cellAt(rect.center), (c, r));
        expect(geo.cellAt(rect.topLeft), (c, r));
        expect(geo.cellAt(rect.bottomRight - const Offset(0.1, 0.1)), (c, r));
      }
      expect(geo.cellAt(const Offset(2, 40)), isNull); // weekday labels
      expect(geo.cellAt(const Offset(40, 2)), isNull); // month labels
      expect(geo.cellAt(geo.origin + Offset(geo.gridSize.width + 5, 5)), isNull);
    });
  });

  group('ConsistencyHeatmap', () {
    Widget app(double target, {bool reduced = false, double above = 0}) => MaterialApp(
          builder: (context, child) =>
              MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: reduced), child: child!),
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [SizedBox(height: above), ConsistencyHeatmap(avgTarget: target), const SizedBox(height: 900)],
            ),
          ),
        );

    setUp(() {
      dayLogStore.clear();
      final now = DateTime.now();
      for (var i = 1; i < 6; i++) {
        final d = DateTime(now.year, now.month, now.day - i, 13);
        dayLogStore[dateKey(d)] = DayLog()..add(MealSection.lunch, _meal(d, i == 1 ? 2140 : 900, 118));
      }
    });
    tearDown(dayLogStore.clear);

    testWidgets('the wave waits until the grid is on screen, plays once, and exposes a summary', (tester) async {
      await tester.pumpWidget(app(2000, above: 900));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isFalse, reason: 'still below the fold');

      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('^Consistency, 5 days logged in the last 16 weeks, 5 day streak')), findsOneWidget);
      expect(find.text('5 days in a row'), findsOneWidget);

      // Nothing ticks while idle, and it does not play again.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(2100));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a tap reads a day out, sliding reads the next, and Open leads into it', (tester) async {
      await tester.pumpWidget(app(2000, reduced: true));
      await tester.pumpAndSettle();
      final now = DateTime.now();
      final yesterday = DateTime(now.year, now.month, now.day - 1);
      final painter = tester
          .widgetList<CustomPaint>(find.descendant(of: find.byType(ConsistencyHeatmap), matching: find.byType(CustomPaint)))
          .map((c) => c.painter)
          .whereType<ConsistencyPainter>()
          .single;
      final grid = find.descendant(
        of: find.byType(ConsistencyHeatmap),
        matching: find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ConsistencyPainter),
      );
      Offset at(DateTime day) {
        final i = DateTime.utc(day.year, day.month, day.day)
            .difference(DateTime.utc(painter.scene.start.year, painter.scene.start.month, painter.scene.start.day))
            .inDays;
        return tester.getTopLeft(grid) + painter.geometry.rectFor(i ~/ 7, i % 7).center;
      }

      await tester.tapAt(at(yesterday));
      await tester.pumpAndSettle();
      expect(find.text(dayDate(yesterday)), findsOneWidget);
      expect(find.text('2,140 kcal, 118 g protein. Target met'), findsOneWidget);
      expect(find.bySemanticsLabel('Open ${dayDate(yesterday)}'), findsOneWidget);

      // Slide a week back: a day with nothing in it.
      final weekBack = DateTime(yesterday.year, yesterday.month, yesterday.day - 7);
      final g = await tester.startGesture(at(yesterday));
      await g.moveTo(at(yesterday) + Offset(-painter.geometry.pitch * 0.6, 0));
      await g.moveTo(at(weekBack));
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text(dayDate(weekBack)), findsOneWidget);
      expect(find.text('Nothing logged'), findsNWidgets(2), reason: 'the reading, and the key under the grid');
    });

    testWidgets('screen readers step through the days', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(app(2000, reduced: true));
      await tester.pumpAndSettle();
      final now = DateTime.now();
      final grid = find.semantics.byLabel(RegExp('^Consistency,'));
      tester.semantics.decrease(grid);
      await tester.pumpAndSettle();
      tester.semantics.decrease(grid);
      await tester.pumpAndSettle();
      final yesterday = DateTime(now.year, now.month, now.day - 1);
      expect(grid.evaluate().single.value, startsWith('${dayDate(yesterday)}, 2,140 kcal'));
      semantics.dispose();
    });
  });
}

MealEntry _meal(DateTime at, double kcal, double protein) => MealEntry(
      rawInput: 'dal roti',
      finalSavedInput: 'dal roti',
      section: MealSection.lunch,
      addedAt: at,
      dayOfWeek: at.weekday,
      parsedFoods: const ['dal roti'],
      result: NutritionResult(
        canonicalMeal: 'dal roti',
        items: const [],
        calories: NutrientRange(min: kcal, max: kcal),
        protein: NutrientRange(min: protein, max: protein),
        confidence: 0.9,
        warnings: const [],
        source: 'test',
        createdAt: at,
      ),
    );
