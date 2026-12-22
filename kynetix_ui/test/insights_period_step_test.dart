import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/insights_screen.dart';
import 'package:kynetix/screens/onboarding_screen.dart'; // UserProfile, currentUserProfile
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/nutrition_hydration_guard.dart';
import 'package:kynetix/services/persistence_service.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_widgets.dart' show KRing;

// Insights period steps: a chevron tap that lands on another week buzzes
// once and updates the report in place (nothing remounts, so the score
// rolls and the rings glide); at either end the chevron is off and a tap
// does nothing at all. The aggregates the report reads are memoised per
// data change.

DayLog _logFor(DateTime date) => DayLog()
  ..add(
    MealSection.breakfast,
    MealEntry(
      rawInput: 'Eggs',
      result: NutritionResult(
        canonicalMeal: 'Eggs',
        items: [
          NutritionItem(
            name: 'Eggs',
            quantity: 1,
            unit: 'serving',
            estimated: false,
            mode: EstimationMode.packagedKnown,
            calories: const NutrientRange(min: 300, max: 300),
            protein: const NutrientRange(min: 25, max: 25),
          ),
        ],
        calories: const NutrientRange(min: 300, max: 300),
        protein: const NutrientRange(min: 25, max: 25),
        confidence: 0.95,
        warnings: const [],
        source: 'test',
        createdAt: date,
      ),
      addedAt: date,
      section: MealSection.breakfast,
      dayOfWeek: date.weekday,
      parsedFoods: const ['Eggs'],
      finalSavedInput: 'Eggs',
    ),
  );

/// Three full weeks: 2026-W21 (May 18) to 2026-W23 (Jun 7).
Future<void> _seedThreeWeeks() async {
  dayLogStore.clear();
  for (var d = DateTime(2026, 5, 18); !d.isAfter(DateTime(2026, 6, 7)); d = d.add(const Duration(days: 1))) {
    dayLogStore[dateKey(d)] = _logFor(d);
  }
  await PersistenceService.saveDayLogs();
}

List<String> _recordHaptics(WidgetTester tester) {
  final haptics = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return haptics;
}

IconButton _chevron(WidgetTester tester, IconData icon) => tester.widget<IconButton>(
      find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton)),
    );

void main() {
  group('insightsPeriodStep', () {
    const keys = ['2026-W23', '2026-W21', '2026-W22'];

    test('steps to the neighbour in time order', () {
      expect(insightsPeriodStep(keys, '2026-W22', next: true), '2026-W23');
      expect(insightsPeriodStep(keys, '2026-W22', next: false), '2026-W21');
    });

    test('changes nothing at either end, so nothing should buzz', () {
      expect(insightsPeriodStep(keys, '2026-W23', next: true), isNull);
      expect(insightsPeriodStep(keys, '2026-W21', next: false), isNull);
      expect(insightsPeriodStep(const <String>[], null, next: true), isNull);
      expect(insightsPeriodStep(const ['2026-W23'], '2026-W23', next: false), isNull);
    });

    test('an unknown selection steps to the latest period', () {
      expect(insightsPeriodStep(keys, null, next: false), '2026-W23');
      expect(insightsPeriodStep(keys, '2025-W01', next: true), '2026-W23');
    });
  });

  group('InsightsMemo', () {
    test('serves the same value for the same stamp, computing it once', () {
      final memo = InsightsMemo();
      var runs = 0;
      List<int> compute() {
        runs++;
        return [runs];
      }

      final a = memo.read((1, 'day'), 'streaks', compute);
      final b = memo.read((1, 'day'), 'streaks', compute);
      expect(identical(a, b), isTrue);
      expect(runs, 1);

      // Another key under the same stamp is its own value.
      memo.read((1, 'day'), 'records', compute);
      expect(runs, 2);
    });

    test('a new stamp or a clear starts over, so nothing stale survives', () {
      final memo = InsightsMemo();
      var runs = 0;
      int compute() => ++runs;

      expect(memo.read((1, 'day'), 'streaks', compute), 1);
      expect(memo.read((2, 'day'), 'streaks', compute), 2, reason: 'the logs changed');
      expect(memo.read((2, 'day'), 'streaks', compute), 2);
      memo.clear();
      expect(memo.read((2, 'day'), 'streaks', compute), 3, reason: 'cleared on a recompute');
    });
  });

  group('Insights screen period chevrons', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      try {
        await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
      } catch (_) {}
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await PersistenceService.reset();
      await WorkoutService.instance.clearAll();
      WorkoutService.instance.resetReadyForTesting();
      await WorkoutService.instance.init();

      NutritionHydrationGuard.instance.reset();
      NutritionHydrationGuard.instance.currentUserIdOverride = 'test-user-id';
      NutritionHydrationGuard.instance.markComplete('test-user-id');

      currentUserProfile = const UserProfile(
        name: 'Arjun',
        age: 25,
        gender: 'Male',
        height: 178.0,
        weight: 76.0,
        workoutDaysMin: 4,
        workoutDaysMax: 5,
        goal: 'Fat Loss',
      );
      ProfileService.instance.currentUserProfile = currentUserProfile;
    });

    testWidgets('a step buzzes once and updates the report in place; the ends do nothing', (tester) async {
      await _seedThreeWeeks();
      final haptics = _recordHaptics(tester);

      await tester.pumpWidget(const MaterialApp(home: InsightsScreen()));
      await tester.pumpAndSettle();

      // The latest report opens: its next chevron is off.
      expect(find.text('Jun 1 to Jun 7, 2026'), findsOneWidget);
      expect(_chevron(tester, Icons.chevron_right_rounded).onPressed, isNull);
      expect(_chevron(tester, Icons.chevron_left_rounded).onPressed, isNotNull);
      await tester.tap(find.byIcon(Icons.chevron_right_rounded), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(haptics, isEmpty, reason: 'a tap at the end changes nothing, so it must not buzz');
      expect(find.text('Jun 1 to Jun 7, 2026'), findsOneWidget);

      final ringBefore = tester.element(find.byType(KRing).first);

      // One step back: exactly one tick, on the tap.
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pump();
      expect(haptics, ['HapticFeedbackType.selectionClick']);
      await tester.pumpAndSettle();
      expect(find.text('May 25 to May 31, 2026'), findsOneWidget);
      expect(
        identical(tester.element(find.byType(KRing).first), ringBefore),
        isTrue,
        reason: 'stepping a week must update the report in place, not remount it',
      );
      expect(_chevron(tester, Icons.chevron_right_rounded).onPressed, isNotNull);

      // Back to the first week, where the previous chevron is off.
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pumpAndSettle();
      expect(find.text('May 18 to May 24, 2026'), findsOneWidget);
      expect(haptics, hasLength(2));
      expect(_chevron(tester, Icons.chevron_left_rounded).onPressed, isNull);
      await tester.tap(find.byIcon(Icons.chevron_left_rounded), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(haptics, hasLength(2), reason: 'no tick at the first report either');
      expect(find.text('May 18 to May 24, 2026'), findsOneWidget);
    });

    testWidgets('at text x2.0 the period name wraps instead of being cut', (tester) async {
      await _seedThreeWeeks();
      tester.view.physicalSize = const Size(360 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: const InsightsScreen(),
      ));
      await tester.pumpAndSettle();

      final label = tester.widget<Text>(find.text('Jun 1 to Jun 7, 2026'));
      expect(label.maxLines, isNull);
      expect(label.softWrap, isNot(false));
      expect(label.overflow, isNot(TextOverflow.fade));
      expect(tester.getSize(find.text('Jun 1 to Jun 7, 2026')).height, greaterThan(40),
          reason: 'two lines at this size, never one faded line');
    });

    testWidgets('week, month and year hold on a small phone at large text', (tester) async {
      await _seedThreeWeeks();
      const bench = Exercise(id: 'bench', name: 'Incline dumbbell bench press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound);
      const curl = Exercise(id: 'curl', name: 'Lying leg curl', muscleGroup: 'Hamstrings', type: ExerciseType.isolation);
      for (final d in [DateTime(2026, 5, 20), DateTime(2026, 5, 28), DateTime(2026, 6, 2), DateTime(2026, 6, 4)]) {
        await WorkoutService.instance.saveSession(WorkoutSession(
          id: 's${d.day}',
          date: d,
          splitDayName: 'Push',
          entries: [
            for (final e in [bench, curl]) ExerciseEntry(exercise: e, sets: const [SetEntry(weight: 60, reps: 8), SetEntry(weight: 62.5, reps: 6)]),
          ],
        ));
      }
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(320, 7000);
      tester.view.devicePixelRatio = 1;
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(MaterialApp(
          key: ValueKey(scale),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const InsightsScreen(),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'week at x$scale');
        await tester.tap(find.text('Month'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'month at x$scale');
        await tester.tap(find.text('Year'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'year at x$scale');
      }
    });

    testWidgets('tapping back through the weeks faster than anything settles stays in step', (tester) async {
      await _seedThreeWeeks();
      await tester.pumpWidget(const MaterialApp(home: InsightsScreen()));
      await tester.pumpAndSettle();
      final left = find.byIcon(Icons.chevron_left_rounded), right = find.byIcon(Icons.chevron_right_rounded);
      final at = tester.getCenter(left);
      for (final chevron in [left, left, right, right, left]) {
        await tester.tap(chevron);
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.getCenter(left), at, reason: 'the arrows never move under the thumb');
      }
      await tester.pumpAndSettle();
      expect(find.text('May 25 to May 31, 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
