import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/profile_tab.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/nutrition_target_engine.dart';
import 'package:kynetix/services/persistence_service.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The Profile tab rebuilds whenever it comes into view. Its record numbers
// (targets line, days logged, meals) walk every logged day, so they are
// cached and only worked out again when an input changes, without changing
// what the tab shows.

const _profile = UserProfile(
  name: 'Arjun',
  age: 25,
  gender: 'Male',
  height: 175.0,
  weight: 70.0,
  workoutDaysMin: 4,
  workoutDaysMax: 5,
  goal: 'Fat Loss',
);

MealEntry _meal(DateTime at) => MealEntry(
      rawInput: 'dal roti',
      finalSavedInput: 'dal roti',
      section: MealSection.lunch,
      addedAt: at,
      dayOfWeek: at.weekday,
      parsedFoods: const [],
      result: NutritionResult(
        canonicalMeal: 'dal roti',
        items: const [],
        calories: const NutrientRange(min: 400, max: 400),
        protein: const NutrientRange(min: 15, max: 15),
        confidence: 0.9,
        warnings: const [],
        source: 'test',
        createdAt: at,
      ),
    );

void _seedLogs() {
  final d1 = DateTime(2026, 12, 18, 13);
  final d2 = DateTime(2026, 12, 19, 13);
  dayLogStore
    ..clear()
    ..[dateKey(d1)] = (DayLog()
      ..add(MealSection.lunch, _meal(d1))
      ..add(MealSection.lunch, _meal(d1.add(const Duration(hours: 1)))))
    ..[dateKey(d2)] = (DayLog()..add(MealSection.lunch, _meal(d2)))
    ..['2026-12-20'] = DayLog(); // an empty day is not a logged day
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });
  setUp(_seedLogs);
  tearDown(() => dayLogStore.clear());

  test('same inputs reuse the numbers; any input change works them out again', () {
    final first = ProfileRecordStats.of(_profile);
    final count = ProfileRecordStats.computeCount;
    expect(first.daysLogged, 2);
    expect(first.meals, 3);
    expect(first.plan.avgDailyCalories, NutritionTargetEngine().weeklyPlan(_profile).avgDailyCalories);

    expect(identical(ProfileRecordStats.of(_profile), first), isTrue);
    expect(ProfileRecordStats.computeCount, count, reason: 'nothing changed, nothing recomputed');

    // A meal logged into an existing day (the store's size is unchanged).
    final d2 = DateTime(2026, 12, 19, 20);
    dayLogStore[dateKey(d2)]!.add(MealSection.dinner, _meal(d2));
    PersistenceService.notifyLogsChanged();
    expect(ProfileRecordStats.of(_profile).meals, 4);
    expect(ProfileRecordStats.computeCount, count + 1);

    // A new day appears (cloud hydration, a backfilled day).
    final d0 = DateTime(2026, 12, 10, 9);
    dayLogStore[dateKey(d0)] = DayLog()..add(MealSection.breakfast, _meal(d0));
    expect(ProfileRecordStats.of(_profile).daysLogged, 3);
    expect(ProfileRecordStats.computeCount, count + 2);

    // A saved profile is a new object: new targets.
    final heavier = _profile.copyWith(weight: 80);
    expect(
      ProfileRecordStats.of(heavier).plan.avgDailyCalories,
      NutritionTargetEngine().weeklyPlan(heavier).avgDailyCalories,
    );
    expect(ProfileRecordStats.computeCount, count + 3);
  });

  testWidgets('the tab shows the same record and rebuilds without recomputing', (tester) async {
    ProfileService.instance.currentUserProfile = _profile;
    tester.view.physicalSize = const Size(411, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var visible = true;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        // The shell hides inactive tabs with TickerMode; coming back into
        // view rebuilds the tab.
        return TickerMode(enabled: visible, child: const ProfileTab());
      }),
    ));
    await tester.pump(const Duration(seconds: 1));

    final plan = NutritionTargetEngine().weeklyPlan(_profile);
    expect(find.textContaining('${plan.avgDailyProtein.round()} g protein a day'), findsOneWidget);
    expect(find.text('days logged'), findsOneWidget);
    expect(find.text('meals'), findsOneWidget);
    final count = ProfileRecordStats.computeCount;

    for (var i = 0; i < 4; i++) {
      rebuild(() => visible = !visible);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(ProfileRecordStats.computeCount, count, reason: 'tab switches must not walk the day logs again');

    // A logged meal is picked up on the next rebuild.
    final d1 = DateTime(2026, 12, 18, 20);
    dayLogStore[dateKey(d1)]!.add(MealSection.dinner, _meal(d1));
    PersistenceService.notifyLogsChanged();
    rebuild(() => visible = false);
    await tester.pump(const Duration(milliseconds: 100));
    rebuild(() => visible = true);
    await tester.pump(const Duration(seconds: 1));
    expect(ProfileRecordStats.computeCount, count + 1);
    expect(ProfileRecordStats.of(_profile).meals, 4);
  });
}
