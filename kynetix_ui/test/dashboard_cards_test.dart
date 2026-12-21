import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/workout_service.dart';

// Cards that change shape: no jumps, and the carry-forward card answers a
// tap on the frame it lands.

MealEntry _meal(double kcal, DateTime at) => MealEntry(
      rawInput: 'thali',
      finalSavedInput: 'thali',
      section: MealSection.dinner,
      addedAt: at,
      dayOfWeek: at.weekday,
      parsedFoods: const ['thali'],
      result: NutritionResult.createCustom(canonicalMeal: 'thali', calories: kcal, protein: 30, source: 'test'),
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() {
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = null;
  });

  testWidgets('crossing the target morphs the label and eases the card taller', (tester) async {
    Widget label(int eaten) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FuelLabel(title: 'Fuel', consumedCal: eaten, targetCal: 2000, consumedPro: 90, targetPro: 120),
            ),
          ),
        );
    await tester.pumpWidget(label(1900));
    await tester.pumpAndSettle();
    final before = tester.getSize(find.byType(FuelLabel)).height;
    expect(find.bySemanticsLabel(RegExp('100 kcal left')), findsOneWidget);

    await tester.pumpWidget(label(2150));
    await tester.pump(const Duration(milliseconds: 60));
    // Mid-way: taller than before but not yet at the end (no jump).
    final mid = tester.getSize(find.byType(FuelLabel)).height;
    await tester.pumpAndSettle();
    final after = tester.getSize(find.byType(FuelLabel)).height;
    expect(after, greaterThan(before));
    expect(mid, inExclusiveRange(before, after));
    expect(find.text('No stress, tomorrow\'s a fresh page.'), findsOneWidget);
    expect(find.text('kcal over'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adjusting today for yesterday shows at once', (tester) async {
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Arjun',
      age: 28,
      gender: 'Male',
      height: 175,
      weight: 74,
      workoutDaysMin: 4,
      workoutDaysMax: 5,
      goal: 'Maintain',
      carryForwardEnabled: true,
    );
    final now = DateTime.now();
    final y = DateTime(now.year, now.month, now.day - 1, 20);
    logFor(y).add(MealSection.dinner, _meal(4200, y));

    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    // The midnight prompt may be up; this test is about the card.
    if (find.text('Not now').evaluate().isNotEmpty) {
      await tester.tap(find.text('Not now'));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.textContaining('Yesterday ended'), findsOneWidget);

    await tester.tap(find.text('Adjust today'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Today includes -300 kcal'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
