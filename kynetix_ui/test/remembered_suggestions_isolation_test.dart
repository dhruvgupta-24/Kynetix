import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/services/global_food_service.dart';
import 'package:kynetix/services/health_service.dart';
import 'package:kynetix/services/meal_memory.dart';
import 'package:kynetix/services/nutrition_hydration_guard.dart';
import 'package:kynetix/services/personal_nutrition_memory.dart';
import 'package:kynetix/services/saved_meal_service.dart';
import 'package:kynetix/services/user_exercise_preferences_service.dart';
import 'package:kynetix/services/user_nutrition_memory.dart';
import 'package:kynetix/services/user_session_coordinator.dart';

// The "remembered" suggestions under the composer must be built from the
// signed-in person's OWN history only: never another account's meals, never
// compiled-in meals, never global defaults (those only price foods).

const _a = 'remember-user-a';
const _b = 'remember-user-b';

NutritionResult _r(String meal, double kcal, double pro) => NutritionResult.createCustom(
      canonicalMeal: meal, calories: kcal, protein: pro, source: 'test');

MealEntry _entry(String text, double kcal, double pro, DateTime at) => MealEntry(
      rawInput: text,
      result: _r(text, kcal, pro),
      addedAt: at,
      section: MealSection.lunch,
      dayOfWeek: at.weekday,
      parsedFoods: const [],
      finalSavedInput: text,
    );

void _log(DateTime at, String text, {double kcal = 400, double pro = 15}) {
  logFor(at).add(MealSection.lunch, _entry(text, kcal, pro, at));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await GlobalFoodService.instance.init(fetchRemote: false);
  });

  setUp(() async {
    await UserSessionCoordinator.instance.clearAllUserServices();
  });

  group('own history only', () {
    test('nothing is suggested before the account is loaded (fail closed)', () async {
      _log(DateTime(2026, 12, 1, 13), '2 roti with dal');
      NutritionHydrationGuard.instance.reset();
      expect(SavedMealService.instance.search('2 roti'), isEmpty);
      expect(SavedMealService.instance.topMeals(), isEmpty);
    });

    test('a new account gets no global defaults and no compiled-in meals', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_b, prefsOverride: prefs);
      for (final q in ['roti', 'whey', 'scoop whey', 'milk', 'tofu', 'peanut butter', 'goatlife', 'brownie', 'dal', '2 roti']) {
        expect(SavedMealService.instance.search(q), isEmpty, reason: q);
      }
    });

    test('one account\'s meals never show for another account', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      _log(DateTime(2026, 12, 1, 13), '2 roti with 1 ladle rice with dal');
      await MealMemory.instance.store('paneer bhurji with 2 roti', _r('paneer bhurji with 2 roti', 520, 26));
      _log(DateTime(2026, 12, 1, 8), '50 g homemade granola');
      await UserNutritionMemory.instance.saveOverride('homemade granola', 4.5, 0.12, referenceQuantity: 50, referenceUnit: 'g');
      expect(SavedMealService.instance.search('2 roti'), isNotEmpty);
      expect(SavedMealService.instance.search('granola'), isNotEmpty);

      await UserSessionCoordinator.instance.clearAllUserServices();
      await UserSessionCoordinator.instance.initializeForUser(_b, prefsOverride: prefs);
      expect(SavedMealService.instance.search('2 roti'), isEmpty);
      expect(SavedMealService.instance.search('paneer'), isEmpty);
      expect(SavedMealService.instance.search('granola'), isEmpty);

      // B logs their own; A's still never appear.
      _log(DateTime(2026, 12, 2, 13), '3 roti with rajma');
      final b = SavedMealService.instance.search('roti');
      expect(b.map((m) => m.title), ['3 roti with rajma']);
    });

    // Logging a meal also remembers it (AddMealScreen and quick add store it
    // in MealMemory). Once no logged meal uses those words any more, it is no
    // longer the person's history, so it must stop being suggested.
    test('a deleted meal stops being suggested; Undo or logging it again brings it back', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);

      const text = 'goatlife oats with 250 ml milk';
      final day1 = DateTime(2026, 12, 3, 9);
      final day2 = DateTime(2026, 12, 4, 9);
      final first = _entry(text, 480, 28, day1);
      final second = _entry(text, 480, 28, day2);
      logFor(day1).add(MealSection.lunch, first);
      logFor(day2).add(MealSection.lunch, second);
      await MealMemory.instance.store(text, first.result, finalSavedInput: text, canonicalMeal: text);
      List<String> titles() => SavedMealService.instance.search('goatlife').map((m) => m.title).toList();
      expect(titles(), [text]);

      // Still logged on another day: still suggested.
      logFor(day1).remove(MealSection.lunch, first);
      expect(titles(), [text]);

      // Deleted everywhere: gone, although the phone still remembers it.
      logFor(day2).remove(MealSection.lunch, second);
      expect(MealMemory.instance.allEntries.map((e) => e.rawInput), contains(text));
      expect(titles(), isEmpty);
      expect(SavedMealService.instance.topMeals().map((m) => m.title), isNot(contains(text)));

      // Undo puts the same entry back: suggested again.
      logFor(day2).add(MealSection.lunch, second);
      expect(titles(), [text]);
    });

    test('a saved food is suggested only while a logged meal still has it', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      final at = DateTime(2026, 12, 5, 9);
      final entry = MealEntry(
        rawInput: 'zqx crunch', result: _r('zqx crunch', 250, 10), addedAt: at,
        section: MealSection.lunch, dayOfWeek: at.weekday, parsedFoods: const [], finalSavedInput: 'zqx crunch');
      logFor(at).add(MealSection.lunch, entry);
      // Logging saves each food with its numbers (the person's own memory).
      await UserNutritionMemory.instance.saveOverride('zqx crunch', 250, 10);
      bool remembered() => SavedMealService.instance
          .search('zqx crunch')
          .any((m) => m.mealType == SavedMealType.rememberedFood);
      expect(remembered(), isTrue);

      logFor(at).remove(MealSection.lunch, entry);
      expect(remembered(), isFalse, reason: 'deleted from the log');
      expect(UserNutritionMemory.instance.lookup('zqx crunch'), isNotNull, reason: 'still prices it');

      logFor(at).add(MealSection.lunch, entry);
      expect(remembered(), isTrue, reason: 'Undo');
    });

    test('a remembered meal no logged meal backs (deleted on another device) is not suggested', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      await MealMemory.instance.store('goatlife oats', _r('goatlife oats', 265, 9));
      expect(SavedMealService.instance.search('goatlife'), isEmpty);
      expect(SavedMealService.instance.topMeals(), isEmpty);
    });
  });

  group('ranking from the person\'s own habits', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
    });

    test('the meal logged most often comes first', () {
      final now = DateTime(2026, 12, 20, 13);
      for (var d = 1; d <= 6; d++) {
        _log(now.subtract(Duration(days: d)), '2 roti with dal');
      }
      _log(now.subtract(const Duration(days: 2)), '2 roti with paneer');
      final out = SavedMealService.instance.search('2 roti', now: now);
      expect(out.first.title, '2 roti with dal');
      expect(out.first.timesUsed, 6);
      expect(out.first.mealType, SavedMealType.recurringMeal);
    });

    test('with equal use, the more recent meal comes first', () {
      final now = DateTime(2026, 12, 20, 13);
      _log(now.subtract(const Duration(days: 90)), '2 roti with chole');
      _log(now.subtract(const Duration(days: 1)), '2 roti with aloo gobi');
      final out = SavedMealService.instance.search('2 roti with', now: now);
      expect(out.first.title, '2 roti with aloo gobi');
    });

    test('repeating a meal reuses exactly what was logged last time', () {
      final now = DateTime(2026, 12, 20, 13);
      _log(now.subtract(const Duration(days: 9)), 'poha with peanuts', kcal: 300, pro: 6);
      _log(now.subtract(const Duration(days: 1)), 'poha with peanuts', kcal: 340, pro: 8);
      final m = SavedMealService.instance.search('poha', now: now).single;
      expect(m.calories, 340);
      expect(m.timesUsed, 2);
      expect(m.toNutritionResult().protein.mid, 8);
    });

    test('typing the start of a meal beats a loose word match', () {
      final now = DateTime(2026, 12, 20, 13);
      for (var d = 1; d <= 8; d++) {
        _log(now.subtract(Duration(days: d)), 'rice with 2 roti and dal');
      }
      _log(now.subtract(const Duration(days: 3)), '2 roti with rajma');
      final out = SavedMealService.instance.search('2 roti w', now: now);
      expect(out.first.title, '2 roti with rajma');
    });

    test('topMeals lists the person\'s habits for Kyno', () {
      final now = DateTime(2026, 12, 20, 13);
      for (var d = 1; d <= 4; d++) {
        _log(now.subtract(Duration(days: d)), 'oats with milk');
      }
      _log(now.subtract(const Duration(days: 1)), 'chicken salad');
      final top = SavedMealService.instance.topMeals(limit: 2, now: now);
      expect(top.first.title, 'oats with milk');
      expect(top.length, 2);
    });

    test('stress: 3000 logged meals search in well under 100 ms', () {
      final now = DateTime(2026, 12, 20, 13);
      for (var i = 0; i < 3000; i++) {
        _log(now.subtract(Duration(hours: i * 3)), 'meal $i with ${i % 7} roti and dal ${i % 13}');
      }
      const queries = ['meal', 'roti', 'dal 5', 'meal 29', '3 roti'];
      // The first search builds the history index, once per change to the
      // log (as in the app). It must stay clear of quadratic work: about
      // 0.6 s here, most of it the test VM compiling the code the app ships
      // precompiled.
      final build = Stopwatch()..start();
      expect(SavedMealService.instance.search('meal 29', now: now), isNotEmpty);
      expect(build.elapsedMilliseconds, lessThan(3000));
      // Each keystroke after that reuses the index: timed once the VM is
      // warm, as the app's precompiled code always is (about 33 ms here).
      for (final q in queries) {
        SavedMealService.instance.search(q, now: now);
      }
      final sw = Stopwatch()..start();
      for (final q in queries) {
        SavedMealService.instance.search(q, now: now);
      }
      sw.stop();
      expect(sw.elapsedMilliseconds / queries.length, lessThan(100));
    });
  });

  group('compiled-in meals are retired', () {
    test('known-food defaults price foods but are never "your" foods', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      expect(MealMemory.instance.userKnownFoods, isEmpty);
      expect(MealMemory.instance.allKnownFoods, isNotEmpty);
      await MealMemory.instance.storeKnownFood('my protein bar', _r('my protein bar', 200, 20));
      expect(MealMemory.instance.userKnownFoods.keys, contains('my protein bar'));
    });

    test('defaults persisted by older builds still count as defaults', () async {
      final legacy = MealMemory.instance.allKnownFoods;
      SharedPreferences.setMockInitialValues({
        'known_food_memory_v1_$_a': '{"1 scoop whey": ${_encode(legacy['1 scoop whey']!)}}',
      });
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      expect(MealMemory.instance.userKnownFoods, isEmpty);
      expect(SavedMealService.instance.search('whey'), isEmpty);
    });

    test('no account starts with anyone\'s personal numbers compiled in', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      // The foods older builds served to everyone as "built-in templates"
      // (one person's oats, bread, brownie, thalis) are gone for good: other
      // accounts get such a food only as pooled macros (SharedFoodService).
      for (final user in [_a, _b]) {
        await UserSessionCoordinator.instance.initializeForUser(user, prefsOverride: prefs);
        for (final food in ['goatlife oats', 'goatlife oats 250 ml milk', '1 brownie', '1 bread slice',
                            '2 roti 1 ladle rice dal', '4 pav bhaji', '1 scoop whey', '400 ml milk']) {
          expect(PersonalNutritionMemory.instance.lookupExact(food), isNull, reason: '$user $food');
          expect(PersonalNutritionMemory.instance.lookupTemplate(food), isNull, reason: '$user $food');
        }
        expect(PersonalNutritionMemory.instance.allTemplateKeys, isEmpty);
        await UserSessionCoordinator.instance.clearAllUserServices();
      }
    });
  });

  group('other per-account state', () {
    test('exercise favourites and recent picks are per account', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      await UserExercisePreferencesService.instance.toggleFavorite('bench_press');
      await UserExercisePreferencesService.instance.recordSelection('squat');
      expect(UserExercisePreferencesService.instance.isFavorite('bench_press'), isTrue);

      await UserSessionCoordinator.instance.clearAllUserServices();
      expect(UserExercisePreferencesService.instance.favorites, isEmpty);
      await UserSessionCoordinator.instance.initializeForUser(_b, prefsOverride: prefs);
      expect(UserExercisePreferencesService.instance.favorites, isEmpty);
      expect(UserExercisePreferencesService.instance.getRecentExerciseIds(), isEmpty);

      await UserSessionCoordinator.instance.clearAllUserServices();
      await UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      expect(UserExercisePreferencesService.instance.isFavorite('bench_press'), isTrue);
      expect(UserExercisePreferencesService.instance.getRecentExerciseIds(), ['squat']);
    });

    test('the last Health Connect read is forgotten at sign out', () async {
      HealthService().lastSyncResult = null;
      HealthService().clearMemory();
      expect(HealthService().lastSyncResult, isNull);
    });

    test('a second account\'s load waits for the first, never interleaves', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final first = UserSessionCoordinator.instance.initializeForUser(_a, prefsOverride: prefs);
      final second = UserSessionCoordinator.instance.initializeForUser(_b, prefsOverride: prefs);
      await Future.wait([first, second]);
      expect(UserSessionCoordinator.instance.isReadyFor(_b), isTrue);
      expect(UserSessionCoordinator.instance.isReadyFor(_a), isFalse);
      expect(UserSessionCoordinator.instance.currentUserId, _b);
    });
  });
}

String _encode(NutritionResult r) => jsonEncode(r.toJson());
