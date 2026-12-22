import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/add_meal_screen.dart';
import 'package:kynetix/services/day_fuel.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_format.dart';
import 'package:kynetix/widgets/amount_stepper.dart';

import 'support/open_numbers.dart';

NutrientRange _n(double v) => NutrientRange(min: v, max: v);

NutritionItem _item(String name, double qty, String unit, double kcal, double protein) => NutritionItem(
      name: name,
      quantity: qty,
      unit: unit,
      estimated: false,
      mode: EstimationMode.directQuantity,
      calories: _n(kcal),
      protein: _n(protein),
      carbohydrates: _n((kcal - protein * 4) / 4),
      fat: _n(0),
      fiber: _n(0),
    );

NutritionResult _meal(String text, List<NutritionItem> items) {
  NutrientRange sum(double Function(NutritionItem) f) => _n(items.fold(0, (s, i) => s + f(i)));
  return NutritionResult(
    canonicalMeal: text,
    items: items,
    calories: sum((i) => i.calories.mid),
    protein: sum((i) => i.protein.mid),
    carbohydrates: sum((i) => i.carbohydrates!.mid),
    fat: _n(0),
    fiber: _n(0),
    confidence: 0.9,
    warnings: const [],
    source: 'test',
    createdAt: DateTime(2026, 12, 23),
  );
}

const _profile = UserProfile(
  name: 'Arjun',
  age: 28,
  gender: 'Male',
  height: 175,
  weight: 74,
  workoutDaysMin: 4,
  workoutDaysMax: 5,
  goal: 'Maintain',
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });
  setUp(() => dayLogStore.clear());
  tearDown(() {
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = null;
  });

  group('one tap moves an amount to the next round one', () {
    void both(String unit, double q, double? down, double up) {
      expect(nextAmount(unit, q, up: false), down == null ? isNull : closeTo(down, 1e-9), reason: '$q $unit down');
      expect(nextAmount(unit, q, up: true), closeTo(up, 1e-9), reason: '$q $unit up');
    }

    test('pieces go by one, and by half below one', () {
      both('serving', 2, 1, 3);
      both('serving', 1, 0.5, 2);
      both('serving', 0.5, null, 1);
      both('slice', 2.5, 2, 3);
    });
    test('katoris and spoons go by half', () {
      both('katori', 1, 0.5, 1.5);
      both('tsp', 0.5, null, 1);
      both('Bowls', 1.3, 1, 1.5);
    });
    test('grams go in tens that widen, landing on round numbers', () {
      both('g', 64, 60, 70);
      both('g', 100, 90, 125);
      both('ml', 250, 225, 275);
      both('g', 300, 275, 350);
      both('g', 10, null, 20);
      both('g', 4, null, 10);
    });
    test('any amount can be stepped down to nothing and never goes negative', () {
      for (final unit in ['g', 'katori', 'serving', '', 'packet']) {
        for (final start in [0.25, 0.5, 1.0, 3.7, 87.0, 1234.0]) {
          double? q = start;
          var taps = 0;
          while (q != null) {
            final next = nextAmount(unit, q, up: false);
            if (next != null) expect(next, lessThan(q));
            q = next;
            expect(++taps, lessThan(2600), reason: 'half steps from 1,234 take 2,468');
            if (q != null) expect(q, greaterThan(0));
          }
        }
      }
    });
  });

  Finder field(String text) => find.byWidgetPredicate((w) => w is TextField && w.controller?.text == text);
  Finder says(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);
  Finder step(String label) =>
      find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label && w.properties.button == true);

  Future<void> open(WidgetTester tester, NutritionResult meal, {DateTime? date, MealEntry? editing}) async {
    tester.view.physicalSize = const Size(1236, 2751);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: AddMealScreen(
        section: MealSection.lunch,
        date: date ?? DateTime.now(),
        initialResult: editing == null ? meal : null,
        initialEntry: editing,
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('plus and minus change the amount and every number with it', (tester) async {
    await open(tester, _meal('2 roti, zqx dal', [_item('roti', 2, 'serving', 200, 6), _item('zqx dal', 60, 'g', 90, 6)]));
    expect(says('200 kcal, 6 g protein'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(3), reason: 'the meal and two names; number fields are closed');

    await tester.tap(step('More roti'));
    await tester.pumpAndSettle();
    expect(field('3 roti'), findsOneWidget);
    expect(says('300 kcal, 9 g protein'), findsOneWidget);
    expect(says('Calories 390 kcal'), findsOneWidget);
    expect(find.text('Your numbers'), findsNothing, reason: 'an amount is not an edit');

    // Down to a half, then the bin takes it out, with Undo.
    for (final now in ['2 roti', '1 roti', '0.5 roti']) {
      await tester.tap(step('Less roti'));
      await tester.pumpAndSettle();
      expect(field(now == '1 roti' ? 'roti' : now), findsOneWidget, reason: now);
    }
    expect(says('50 kcal, 1.5 g protein'), findsOneWidget);
    await tester.tap(step('Remove roti'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(says('Calories 90 kcal'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(field('0.5 roti'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a hundred quick taps drift by nothing', (tester) async {
    await open(tester, _meal('150 g zqx dal', [_item('zqx dal', 150, 'g', 225, 13.3)]));
    for (var i = 0; i < 50; i++) {
      await tester.tap(step('More zqx dal'));
      await tester.pump();
    }
    for (var i = 0; i < 50; i++) {
      await tester.tap(step('Less zqx dal'));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(field('150 g zqx dal').last, findsOneWidget);
    expect(field('150 g zqx dal'), findsNWidgets(2), reason: 'the row and the untouched meal text');
    expect(says('225 kcal, 13.3 g protein'), findsOneWidget);
  });

  testWidgets('numbers a person typed scale with the amount and stay theirs', (tester) async {
    await open(tester, _meal('2 zqx laddu', [_item('zqx laddu', 2, 'serving', 200, 6)]));
    await openNumbers(tester);
    await tester.enterText(field('200'), '260');
    await tester.pump();
    expect(find.text('Your numbers'), findsOneWidget);
    await tester.tap(step('More zqx laddu'));
    await tester.pumpAndSettle();
    expect(says('390 kcal, 9 g protein'), findsOneWidget);
    expect(find.text('Your numbers'), findsOneWidget);
  });

  testWidgets('Re-estimate waits until the words change', (tester) async {
    await open(tester, _meal('2 zqx laddu', [_item('zqx laddu', 2, 'serving', 200, 6)]));
    expect(find.text('Re-estimate'), findsNothing);
    await tester.enterText(field('2 zqx laddu').first, '2 zqx laddu and chai');
    await tester.pumpAndSettle();
    expect(find.text('Re-estimate'), findsOneWidget);
    await tester.enterText(field('2 zqx laddu and chai'), '2 zqx laddu');
    await tester.pumpAndSettle();
    expect(find.text('Re-estimate'), findsNothing);
  });

  testWidgets('the bar says what the meal leaves, and never counts an edited meal twice', (tester) async {
    ProfileService.instance.currentUserProfile = _profile;
    final today = DateTime.now();
    final meal = _meal('2 zqx laddu', [_item('zqx laddu', 2, 'serving', 200, 6)]);
    final day = DayFuel.of(today);
    expect(day.targetKcal, greaterThan(1000));
    await open(tester, meal);
    expect(says('Leaves ${thousands(day.targetKcal - 200)} kcal and ${day.targetProtein - 6} g protein today'), findsOneWidget);

    await tester.tap(step('More zqx laddu'));
    await tester.pumpAndSettle();
    expect(says('Leaves ${thousands(day.targetKcal - 300)} kcal and ${day.targetProtein - 9} g protein today'), findsOneWidget);

    // The same meal, logged, then opened to edit: its own numbers are not in
    // the way.
    final entry = MealEntry(
      rawInput: '2 zqx laddu',
      finalSavedInput: '2 zqx laddu',
      section: MealSection.lunch,
      addedAt: today,
      dayOfWeek: today.weekday,
      parsedFoods: const ['zqx laddu'],
      result: meal,
    );
    logFor(today).add(MealSection.lunch, entry);
    await tester.pumpWidget(const SizedBox());
    await open(tester, meal, editing: entry);
    expect(says('Leaves ${thousands(day.targetKcal - 200)} kcal and ${day.targetProtein - 6} g protein today'), findsOneWidget);

    // Past the target it says so plainly; another day is not today.
    await tester.pumpWidget(const SizedBox());
    final past = today.subtract(const Duration(days: 3));
    final then = DayFuel.of(past);
    await open(tester, _meal('zqx feast', [_item('zqx feast', 1, 'serving', then.targetKcal + 100.0, then.targetProtein + 5.0)]), date: past);
    expect(says('Goes 100 kcal over with protein done that day'), findsOneWidget);
  });
}
