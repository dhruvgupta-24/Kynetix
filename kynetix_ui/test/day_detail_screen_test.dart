import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/screens/day_detail_screen.dart';
import 'package:kynetix/services/workout_service.dart';

// The day screen: the day you swipe to is the day the dashboard selects
// before the rings fly home, and content slides under a shelf, not a hard
// invisible edge.

const _bench = Exercise(
  id: 'bench',
  name: 'Bench Press',
  muscleGroup: 'Chest',
  type: ExerciseType.barbellCompound,
);

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('the day you settle on is reported once, and the dashboard selects it', (tester) async {
    // Tall enough that the Meals card's "Open day" is built.
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('Today, '), findsOneWidget);

    await tester.tap(find.text('Open day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    expect(find.text('Yesterday'), findsOneWidget);

    // Selected under the day screen, before the pop.
    expect(find.textContaining('Looking back, ', skipOffstage: false), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    final y = DateTime.now().subtract(const Duration(days: 1));
    expect(find.textContaining('Looking back, '), findsOneWidget);
    expect(find.textContaining('${y.day} '), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('swiping reports only settled days', (tester) async {
    final reported = <DateTime>[];
    await tester.pumpWidget(MaterialApp(
      home: DayDetailScreen(date: DateTime.now(), onDayChanged: reported.add),
    ));
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    expect(reported.map((d) => d.day), [
      now.subtract(const Duration(days: 1)).day,
      now.subtract(const Duration(days: 2)).day,
    ]);
    await _unmount(tester);
  });

  testWidgets('a meal opens its details in place, one at a time', (tester) async {
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    MealEntry meal(String name, int minute) => MealEntry(
          rawInput: name,
          finalSavedInput: name,
          section: MealSection.lunch,
          addedAt: DateTime(now.year, now.month, now.day, 13, minute),
          dayOfWeek: now.weekday,
          parsedFoods: [name],
          result: NutritionResult.createCustom(canonicalMeal: name, calories: 420, protein: 21, source: 'test'),
        );
    logFor(now)
      ..add(MealSection.lunch, meal('rajma chawal', 0))
      ..add(MealSection.lunch, meal('paneer roll', 5));

    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: now)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Edit this meal'), findsNothing);

    await tester.ensureVisible(find.text('rajma chawal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('rajma chawal'));
    await tester.pumpAndSettle();
    expect(find.text('Edit this meal'), findsOneWidget);
    final open = tester.getRect(find.text('Edit this meal'));
    expect(open.top, greaterThan(tester.getRect(find.text('rajma chawal')).bottom));
    expect(open.top, lessThan(tester.getRect(find.text('paneer roll')).top));

    // Opening the other meal closes the first.
    await tester.ensureVisible(find.text('paneer roll'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('paneer roll'));
    await tester.pumpAndSettle();
    expect(find.text('Edit this meal'), findsOneWidget);
    expect(tester.getRect(find.text('Edit this meal')).top, greaterThan(tester.getRect(find.text('paneer roll')).bottom));

    await tester.ensureVisible(find.text('paneer roll'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('paneer roll'));
    await tester.pumpAndSettle();
    expect(find.text('Edit this meal'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('the bar gains its surface as the day scrolls under it', (tester) async {
    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: DateTime.now())));
    await tester.pump(const Duration(seconds: 1));
    Finder shelf() => find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == KColor.surface,
        );
    expect(shelf(), findsNothing);

    await tester.drag(find.byType(ListView).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 500));
    expect(shelf(), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a workout answers the training question; no choices that change nothing', (tester) async {
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final svc = WorkoutService.instance;
    addTearDown(svc.clearAll);
    final now = DateTime.now();
    WorkoutSession push(String id) => WorkoutSession(
          id: id,
          date: now,
          splitDayName: 'Push',
          entries: [ExerciseEntry(exercise: _bench, sets: const [SetEntry(weight: 60, reps: 8)])],
          durationMinutes: 50,
        );

    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: now)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Did you train?'), findsOneWidget);
    await _unmount(tester);

    await tester.runAsync(() => svc.saveDraftSession(push('ws_draft_1766300000000')));
    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: now)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Training now'), findsOneWidget);
    expect(find.text('Push, workout in progress'), findsOneWidget);
    await _unmount(tester);

    await tester.runAsync(() async {
      await svc.clearDraftSession();
      await svc.saveSession(push('ws_1766300000000'));
    });
    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: now)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('You trained'), findsOneWidget);
    expect(find.text('Push, from your logged workout'), findsOneWidget);
    expect(find.text('Did you train?'), findsNothing);
    expect(find.text('Other workouts'), findsNothing);
    await _unmount(tester);
  });
}
