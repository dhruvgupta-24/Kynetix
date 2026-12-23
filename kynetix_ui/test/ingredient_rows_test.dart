import 'dart:math' as math;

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
    await open(tester, _meal('2 roti, 60 g zqx dal', [_item('roti', 2, 'serving', 200, 6), _item('zqx dal', 60, 'g', 90, 6)]));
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

  // A meal logged before comes back with every amount marked as typed. The
  // words still tell which ones the person never gave.
  group('a repeated meal', () {
    double grams(WidgetTester tester, String food) {
      final re = RegExp(r'^(\d+) g ' + food + r'$');
      final f = tester.widgetList<TextField>(find.byType(TextField)).map((w) => re.firstMatch(w.controller!.text)).nonNulls;
      return double.parse(f.single[1]!);
    }

    for (final (food, kcal) in [('dal', 53.0), ('aloo sabzi', 70.0), ('paneer bhurji', 132.0), ('chole', 98.0)]) {
      testWidgets('$food named without an amount follows the roti, on the person\'s own numbers', (tester) async {
        await open(tester, _meal('2 roti with $food', [_item('roti', 2, 'serving', 200, 6), _item(food, 70, 'g', kcal, 2.7)]));
        expect(grams(tester, food), 70, reason: 'opens as it was logged');
        await tester.tap(step('More roti'));
        await tester.pumpAndSettle();
        final at3 = grams(tester, food);
        expect(at3, greaterThan(70));
        await tester.tap(step('More roti'));
        await tester.pumpAndSettle();
        final at4 = grams(tester, food);
        expect(at4, greaterThan(at3));
        // Same food, same numbers per gram.
        expect(says('Calories ${(400 + kcal * at4 / 70).round()} kcal'), findsOneWidget);
        expect(find.text('Your numbers'), findsNothing, reason: 'growing with the roti is not an edit');
        // And back, to the gram.
        await tester.tap(step('Less roti'));
        await tester.pumpAndSettle();
        await tester.tap(step('Less roti'));
        await tester.pumpAndSettle();
        expect(grams(tester, food), 70);
        expect(says('Calories ${(200 + kcal).round()} kcal'), findsOneWidget);
      });
    }

    testWidgets('sixty random taps on roti and rice, then back: every gram and calorie returns', (tester) async {
      await open(
        tester,
        _meal('2 roti with dal and aloo sabzi with 1 ladle rice', [
          _item('roti', 2, 'serving', 200, 6),
          _item('dal', 95, 'g', 71, 3.6),
          _item('aloo sabzi', 65, 'g', 66, 1.9),
          _item('rice', 1, 'ladle', 130, 2.7),
        ]),
      );
      final rng = math.Random(7);
      var roti = 2.0, rice = 1.0;
      for (var i = 0; i < 60; i++) {
        final up = rng.nextBool();
        if (rng.nextBool()) {
          final to = nextAmount('serving', roti, up: up);
          if (to == null || to > 9) continue;
          roti = to;
          await tester.tap(step('${up ? 'More' : 'Less'} roti'));
        } else {
          final to = nextAmount('ladle', rice, up: up);
          if (to == null || to > 6) continue;
          rice = to;
          await tester.tap(step('${up ? 'More' : 'Less'} rice'));
        }
        await tester.pump();
        for (final food in ['dal', 'aloo sabzi']) {
          expect(grams(tester, food), inInclusiveRange(5, 900), reason: 'after $roti roti, $rice rice');
        }
      }
      while (roti != 2) {
        final up = roti < 2;
        roti = nextAmount('serving', roti, up: up)!;
        await tester.tap(step('${up ? 'More' : 'Less'} roti'));
        await tester.pump();
      }
      while (rice != 1) {
        final up = rice < 1;
        rice = nextAmount('ladle', rice, up: up)!;
        await tester.tap(step('${up ? 'More' : 'Less'} rice'));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(grams(tester, 'dal'), 95);
      expect(grams(tester, 'aloo sabzi'), 65);
      expect(says('Calories 467 kcal'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an amount in the words stays as written', (tester) async {
      await open(tester, _meal('2 roti with 70 g dal', [_item('roti', 2, 'serving', 200, 6), _item('dal', 70, 'g', 53, 2.7)]));
      await tester.tap(step('More roti'));
      await tester.pumpAndSettle();
      expect(grams(tester, 'dal'), 70);
    });

    testWidgets('once the person sets the dal, the roti leaves it alone', (tester) async {
      await open(tester, _meal('2 roti with dal', [_item('roti', 2, 'serving', 200, 6), _item('dal', 70, 'g', 53, 2.7)]));
      await tester.tap(step('More dal'));
      await tester.pumpAndSettle();
      expect(grams(tester, 'dal'), 80);
      await tester.tap(step('More roti'));
      await tester.pumpAndSettle();
      expect(grams(tester, 'dal'), 80);
    });

    testWidgets('taking the last roti away leaves the dal as it is', (tester) async {
      await open(tester, _meal('1 roti with dal', [_item('roti', 1, 'serving', 100, 3), _item('dal', 50, 'g', 38, 2)]));
      await tester.tap(step('Less roti'));
      await tester.pumpAndSettle();
      final half = grams(tester, 'dal');
      await tester.tap(step('Remove roti'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(grams(tester, 'dal'), half);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a logged meal opened to edit keeps every amount it was logged with', (tester) async {
      final now = DateTime.now();
      final meal = _meal('2 roti with dal', [_item('roti', 2, 'serving', 200, 6), _item('dal', 70, 'g', 53, 2.7)]);
      await open(tester, meal,
          editing: MealEntry(
            rawInput: '2 roti with dal',
            finalSavedInput: '2 roti with dal',
            section: MealSection.lunch,
            addedAt: now,
            dayOfWeek: now.weekday,
            parsedFoods: const ['roti', 'dal'],
            result: meal,
          ));
      await tester.tap(step('More roti'));
      await tester.pumpAndSettle();
      expect(grams(tester, 'dal'), 70);
    });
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
