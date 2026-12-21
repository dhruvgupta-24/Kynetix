import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/data/micronutrient_library.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/workout_service.dart';

// The fuel card's "Details" sheet describes the day the dashboard is showing.
// Looking back at a past day, its nutrients card must count that day's
// meals, not today's.

NutrientRange _r(double v) => NutrientRange(min: v, max: v);

MealEntry _meal(String name, double kcal, DateTime at) {
  final item = NutritionItem(
    name: name,
    quantity: 1,
    unit: 'serving',
    estimated: false,
    mode: EstimationMode.directQuantity,
    calories: _r(kcal),
    protein: _r(12),
    micros: MicronutrientLibrary.instance.estimate(name, kcal),
  );
  return MealEntry(
    rawInput: name,
    finalSavedInput: name,
    section: MealSection.lunch,
    addedAt: at,
    dayOfWeek: at.weekday,
    parsedFoods: [name],
    result: NutritionResult(
      canonicalMeal: name,
      items: [item],
      calories: _r(kcal),
      protein: _r(12),
      confidence: 0.9,
      warnings: const [],
      source: 'test',
      createdAt: at,
    ),
  );
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('a past day\'s detail sheet counts that day\'s meals', (tester) async {
    final now = DateTime.now();
    final past = DateTime(now.year, now.month, now.day - 9, 13);
    logFor(past).add(MealSection.lunch, _meal('rajma chawal', 520, past));

    await tester.pumpWidget(MaterialApp(home: DashboardScreen(initialDate: past)));
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // Today is empty; the past day has one tracked meal.
    expect(find.text('Tracked for 1 of 1 meal that day'), findsOneWidget);
    expect(find.text('Nothing logged today'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
