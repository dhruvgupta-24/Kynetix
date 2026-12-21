import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/data/indian_curry_table.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/services/accompaniment_portion_resolver.dart';
import 'package:kynetix/services/food_role_classifier.dart';
import 'package:kynetix/services/global_food_service.dart';
import 'package:kynetix/services/meal_memory.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/saved_meal_service.dart';
import 'package:kynetix/services/shared_food_service.dart';
import 'package:kynetix/services/user_nutrition_memory.dart';
import 'package:kynetix/services/user_session_coordinator.dart';

// One global food list, private suggestions, private edits.
//
//  * The owner's foods are on the list, and any food someone logs that is not
//    on it yet is added with the numbers they logged (the first logger
//    defines a food).
//  * Every account's macros come from its own memory first, then the curated
//    tables, then the global list, then Kyno.
//  * A food on the list never changes: someone who edits it keeps the edit in
//    their own memory only.
//  * The "Remembered" suggestions show only meals that account logged itself.

const _owner = 'shared-owner';
const _b = 'shared-user-b';
const _c = 'shared-user-c';

// ── A stand-in for the server ─────────────────────────────────────────────────
// The real list is public.shared_foods, filled by the day_logs trigger and
// read by shared_food_numbers (proven against the live database in a
// rolled-back transaction: first logger wins, edits and later logs never
// change a food, teens never add, whole meals, amounts in names, meal words,
// impossible numbers and untouched offline guesses are left out). This fake
// follows the same rules so the app side can be tested end to end.

final _global = <String, Map<String, SharedFood>>{};
var _calls = 0;
final _asked = <String>[];
final _combo = RegExp(r'[+,&/]|\b(with|and|aur|n)\b', caseSensitive: false);
const _mealWords = {'breakfast', 'lunch', 'dinner', 'snack', 'meal', 'food', 'brunch', 'supper', 'total'};

Future<List<SharedFood>> _fakeServer(List<String> keys) async {
  _calls++;
  _asked.addAll(keys);
  return [for (final k in keys) ...?_global[k]?.values];
}

/// Puts a food on the list unless it is there already (the first logger
/// defines it). [kcal] and the rest are per one [unit].
void _globalAdd(String name, double kcal, double protein,
    {String unit = 'serving', double? carbs, double? fat, double? fiber}) {
  final k = SharedFoodService.keyFor(name);
  final u = SharedFoodService.unitKey(unit);
  _global.putIfAbsent(k, () => {}).putIfAbsent(
      u,
      () => SharedFood(key: k, unit: u, kcal: kcal, protein: protein,
          carbs: carbs, fat: fat, fiber: fiber));
}

/// What the day_logs trigger does with a logged meal's items.
void _shareLogged(List<NutritionItem> items) {
  for (final i in items) {
    if (i.offlineGuess || _combo.hasMatch(i.name) || RegExp(r'^\s*\d').hasMatch(i.name)) continue;
    final k = SharedFoodService.keyFor(i.name);
    if (k.length < 2 || _mealWords.contains(k) || i.quantity <= 0) continue;
    final factor = const {'kg': 1000.0, 'l': 1000.0}[i.unit] ?? 1.0;
    final q = i.quantity * factor;
    if (i.calories.mid <= 0) continue;
    _globalAdd(i.name, i.calories.mid / q, i.protein.mid / q,
        unit: i.unit,
        carbs: i.carbohydrates == null ? null : i.carbohydrates!.mid / q,
        fat: i.fat == null ? null : i.fat!.mid / q,
        fiber: i.fiber == null ? null : i.fiber!.mid / q);
  }
}

MealEntry _entry(String text, NutritionResult r, DateTime at) => MealEntry(
      rawInput: text,
      result: r,
      addedAt: at,
      section: MealSection.breakfast,
      dayOfWeek: at.weekday,
      parsedFoods: const [],
      finalSavedInput: text,
    );

/// What logging a meal does: the day log (whose upload offers its foods to
/// the list), and each food's numbers per unit in the person's own memory.
Future<MealEntry> _logAndRemember(String text, NutritionResult r, DateTime at) async {
  final entry = _entry(text, r, at);
  logFor(at).add(MealSection.breakfast, entry);
  _shareLogged(r.items);
  for (final i in r.items) {
    final q = i.quantity > 0 ? i.quantity : 1.0;
    await UserNutritionMemory.instance.saveOverride(
      i.name, i.calories.mid / q, i.protein.mid / q,
      carbohydratesPerUnit: i.carbohydrates == null ? null : i.carbohydrates!.mid / q,
      fatPerUnit: i.fat == null ? null : i.fat!.mid / q,
      fiberPerUnit: i.fiber == null ? null : i.fiber!.mid / q,
      referenceQuantity: q,
      referenceUnit: i.unit,
    );
  }
  return entry;
}

/// What logging on the phone does: the day log, the saved foods (unless
/// [saveFoods] is off) and the phone's memory of the whole meal.
Future<MealEntry> _logOnPhone(String text, NutritionResult r, DateTime at, {bool saveFoods = true}) async {
  final MealEntry entry;
  if (saveFoods) {
    entry = await _logAndRemember(text, r, at);
  } else {
    entry = _entry(text, r, at);
    logFor(at).add(MealSection.breakfast, entry);
    _shareLogged(r.items);
  }
  await MealMemory.instance.store(text, r, finalSavedInput: text, canonicalMeal: text);
  return entry;
}

/// A result as the edit screen saves it after the person changed [item] to
/// [kcal] and [protein] (their numbers, not an estimate).
NutritionResult _edited(NutritionResult r, String item, double kcal, double protein) {
  final items = [
    for (final i in r.items)
      if (i.name == item)
        NutritionItem(
          name: i.name, quantity: i.quantity, unit: i.unit, estimated: false,
          mode: EstimationMode.directQuantity,
          calories: NutrientRange(min: kcal, max: kcal),
          protein: NutrientRange(min: protein, max: protein),
        )
      else
        i,
  ];
  return r.copyWith(items: items);
}

Future<void> _signIn(String user, SharedPreferences prefs) async {
  await UserSessionCoordinator.instance.clearAllUserServices();
  SharedFoodService.instance.resetForTesting();
  SharedFoodService.instance.fetcherOverride = _fakeServer;
  await UserSessionCoordinator.instance.initializeForUser(user, prefsOverride: prefs);
}

void _profile(PortionAnchor anchor) {
  ProfileService.instance.currentUserProfile = UserProfile(
    name: 'T', age: 25, gender: 'male', height: 175, weight: 70,
    workoutDaysMin: 3, workoutDaysMax: 4, goal: 'muscle', portionAnchor: anchor);
}

NutritionItem _item(NutritionResult r, String word) => r.items.firstWhere((i) => i.name.contains(word));

double _grams(NutritionItem i) {
  final g = AccompanimentPortionResolver.gramsPerUnit(i.unit);
  return g == null ? i.quantity : i.quantity * g;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await GlobalFoodService.instance.init(fetchRemote: false);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _global.clear();
    _calls = 0;
    _asked.clear();
    await UserSessionCoordinator.instance.clearAllUserServices();
    SharedFoodService.instance.resetForTesting();
  });

  tearDown(() => SharedFoodService.instance.resetForTesting());

  group('the matching key is the server\'s', () {
    test('keyFor gives exactly what public.food_key gave on the database', () {
      final fixture = jsonDecode(File('test/fixtures/food_key_sql_cases.json').readAsStringSync()) as Map<String, dynamic>;
      final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();
      expect(cases.length, greaterThan(30));
      for (final c in cases) {
        expect(SharedFoodService.keyFor(c['name'] as String), c['key'], reason: c['name'] as String);
      }
    });

    test('spelling variants of one food share a key, different foods do not', () {
      expect(SharedFoodService.keyFor('Goat life oats'), SharedFoodService.keyFor('goatlife oats'));
      expect(SharedFoodService.keyFor("Haldiram's bhujia"), SharedFoodService.keyFor('haldirams bhujia'));
      expect(SharedFoodService.keyFor('milk'), isNot(SharedFoodService.keyFor('milkshake')));
      expect(SharedFoodService.keyFor('dal'), isNot(SharedFoodService.keyFor('dal makhani')));
    });

    test('units pool like the server and only fitting units are used', () {
      expect(SharedFoodService.unitKey('Slices'), 'slice');
      expect(SharedFoodService.unitKey('kg'), 'g');
      expect(SharedFoodService.unitKey('litre'), 'ml');
      expect(SharedFoodService.unitKey('pcs'), 'piece');
      expect(SharedFoodService.unitKey(''), 'serving');
      expect(SharedFoodService.unitKey('glass'), 'glass');
      expect(SharedFoodService.unitsMatch('g', 'g'), isTrue);
      expect(SharedFoodService.unitsMatch('serving', 'piece'), isTrue);
      expect(SharedFoodService.unitsMatch('slice', 'slices'), isTrue);
      expect(SharedFoodService.unitsMatch('scoop', 'tbsp'), isFalse);
      expect(SharedFoodService.unitsMatch('serving', 'g'), isFalse);
      expect(SharedFoodService.unitsMatch('g', 'ml'), isFalse);
      expect(SharedFoodService.unitsMatch('serving', 'slice'), isFalse);
    });

    test('server rows that are unusable are dropped', () {
      expect(SharedFood.fromRow({'food_key': 'x1', 'unit': 'g', 'kcal': 0, 'protein': 0}), isNull);
      expect(SharedFood.fromRow({'food_key': 'x1', 'unit': 'g', 'kcal': -5, 'protein': 1}), isNull);
      expect(SharedFood.fromRow({'food_key': 'x1', 'unit': 'g', 'kcal': double.nan, 'protein': 1}), isNull);
      expect(SharedFood.fromRow({'food_key': '', 'unit': 'g', 'kcal': 5, 'protein': 1}), isNull);
      expect(SharedFood.fromRow({'food_key': 'x1', 'unit': 'g', 'kcal': 5}), isNull);
      final ok = SharedFood.fromRow({'food_key': 'x1', 'unit': 'Slices', 'kcal': 66, 'protein': 2, 'carbs': -1, 'contributors': 3})!;
      expect(ok.unit, 'slice');
      expect(ok.carbs, isNull);
      expect(ok.contributors, 3);
    });
  });

  group('cache and fetch', () {
    SharedFood food(String name, {String unit = 'serving', double kcal = 100, int n = 1}) =>
        SharedFood(key: SharedFoodService.keyFor(name), unit: unit, kcal: kcal, protein: 5, contributors: n);

    test('asks once for unknown foods, then answers from the cache', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) async {
        _calls++;
        _asked.addAll(keys);
        return [food('goatlife oats', kcal: 334)];
      };
      await s.prefetch(['goatlife oats', 'Goat Life Oats', 'unknown thing']);
      expect(_calls, 1);
      expect(_asked, unorderedEquals(['goatlifeoat', 'unknownthing']));
      expect(s.lookup('goat life oats', 'serving')!.kcal, 334);
      expect(s.lookup('unknown thing', 'serving'), isNull);

      await s.prefetch(['goatlife oats', 'unknown thing']);
      expect(_calls, 1, reason: 'fresh answers and fresh misses are not asked again');
    });

    test('stale answers and old misses are asked again', () async {
      final s = SharedFoodService.instance;
      var now = DateTime(2026, 12, 20, 9);
      s.clock = () => now;
      s.fetcherOverride = (keys) async {
        _calls++;
        return const [];
      };
      await s.prefetch(['bread']);
      now = now.add(const Duration(hours: 11));
      await s.prefetch(['bread']);
      expect(_calls, 1);
      now = now.add(const Duration(hours: 2));
      await s.prefetch(['bread']);
      expect(_calls, 2, reason: 'a miss is kept for 12 hours');

      s.fetcherOverride = (keys) async {
        _calls++;
        return [food('bread', unit: 'slice', kcal: 66)];
      };
      now = now.add(const Duration(days: 1));
      await s.prefetch(['bread']);
      expect(_calls, 3);
      now = now.add(const Duration(days: 6));
      await s.prefetch(['bread']);
      expect(_calls, 3);
      now = now.add(const Duration(days: 2));
      await s.prefetch(['bread']);
      expect(_calls, 4, reason: 'an answer is refreshed after a week');
    });

    test('an answer stays usable offline for 60 days, not longer', () async {
      final s = SharedFoodService.instance;
      final t0 = DateTime(2026, 1, 1);
      s.clock = () => t0;
      s.seedForTesting('bread', [food('bread', unit: 'slice', kcal: 66)], at: t0);
      s.clock = () => t0.add(const Duration(days: 59));
      expect(s.lookup('bread', 'slice'), isNotNull);
      s.clock = () => t0.add(const Duration(days: 61));
      expect(s.lookup('bread', 'slice'), isNull);
    });

    test('a failed call caches nothing and the next meal asks again', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) async {
        _calls++;
        throw const SocketException('offline');
      };
      await s.prefetch(['goatlife oats']);
      await s.prefetch(['goatlife oats']);
      expect(_calls, 2);
      expect(s.lookup('goatlife oats', 'serving'), isNull);
    });

    test('a slow server never holds the meal past the timeout', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) => Future.delayed(const Duration(seconds: 30), () => const <SharedFood>[]);
      final sw = Stopwatch()..start();
      await s.prefetch(['goatlife oats'], timeout: const Duration(milliseconds: 200));
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(s.lookup('goatlife oats', 'serving'), isNull);
    });

    test('at most 50 foods per call, and two meals at once share one call', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) async {
        _calls++;
        _asked.addAll(keys);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return const [];
      };
      await s.prefetch([for (var i = 0; i < 80; i++) 'food number $i']);
      expect(_calls, 1);
      expect(_asked.length, 50);

      _calls = 0;
      await Future.wait([s.prefetch(['paneer pasanda']), s.prefetch(['paneer pasanda'])]);
      expect(_calls, 1);
    });

    test('the same unit beats a merely fitting one, then more accounts', () {
      final s = SharedFoodService.instance;
      s.seedForTesting('jalebi', [
        food('jalebi', unit: 'piece', kcal: 150, n: 5),
        food('jalebi', unit: 'serving', kcal: 140, n: 1),
        food('jalebi', unit: 'g', kcal: 4.2, n: 2),
      ]);
      expect(s.lookup('jalebi', 'serving')!.kcal, 140);
      expect(s.lookup('jalebi', 'piece')!.kcal, 150);
      expect(s.lookup('jalebi', 'g')!.kcal, 4.2);
      expect(s.lookup('jalebi', 'ml'), isNull);
      expect(s.lookup('jalebi', 'katori'), isNull);
    });

    test('the cache survives a restart and is wiped at sign-out', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) async => [food('goatlife oats', kcal: 334)];
      await s.prefetch(['goatlife oats']);
      await Future<void>.delayed(const Duration(milliseconds: 10)); // the save
      s.resetForTesting(); // a cold start: memory gone, disk kept
      s.fetcherOverride = (keys) async {
        _calls++;
        return const [];
      };
      await s.prefetch(['goatlife oats']);
      expect(_calls, 0, reason: 'read back from the device cache');
      expect(s.lookup('goatlife oats', 'serving')!.kcal, 334);

      await UserSessionCoordinator.instance.clearAllUserServices();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(s.lookup('goatlife oats', 'serving'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(SharedFoodService.prefsKey), isNull);
    });

    test('answers cached under older rules are thrown away', () async {
      // v1 and v2 served medians of people's saved numbers.
      final stale = jsonEncode({
        'goatlifeoat': {
          'at': DateTime.now().toIso8601String(),
          'foods': [food('goatlife oats', kcal: 165).toJson()],
        },
      });
      SharedPreferences.setMockInitialValues({
        'shared_food_numbers_cache_v1': stale,
        'shared_food_numbers_cache_v2': stale,
      });
      final s = SharedFoodService.instance;
      s.resetForTesting();
      s.fetcherOverride = (keys) async {
        _calls++;
        return [food('goatlife oats', kcal: 334)];
      };
      await s.prefetch(['goatlife oats']);
      expect(_calls, 1, reason: 'the old answer is not trusted');
      expect(s.lookup('goatlife oats', 'serving')!.kcal, 334);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('shared_food_numbers_cache_v1'), isFalse);
      expect(prefs.containsKey('shared_food_numbers_cache_v2'), isFalse);
    });

    test('an answer that lands after sign-out is dropped', () async {
      final s = SharedFoodService.instance;
      s.fetcherOverride = (keys) => Future.delayed(const Duration(milliseconds: 50), () => [food('goatlife oats', kcal: 334)]);
      final pending = s.prefetch(['goatlife oats']);
      await s.clearCache();
      await pending;
      expect(s.lookup('goatlife oats', 'serving'), isNull);
    });
  });

  group('one global list: everyone gets the macros, nobody gets someone else\'s meals', () {
    late SharedPreferences prefs;

    /// The owner's account: their foods were put on the list (seeded from
    /// their saved foods), and they logged "goatlife oats with 250 ml milk".
    Future<void> ownerLogsOats() async {
      await _signIn(_owner, prefs);
      await UserNutritionMemory.instance.saveOverride('goatlife oats', 334, 20,
          carbohydratesPerUnit: 47, fatPerUnit: 6, fiberPerUnit: 6);
      _globalAdd('goatlife oats', 334, 20, carbs: 47, fat: 6, fiber: 6);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats with 250 ml milk');
      await _logAndRemember('goatlife oats with 250 ml milk', r, DateTime(2026, 12, 18, 8));
      expect(SavedMealService.instance.search('goatlife').map((m) => m.rawInput), contains('goatlife oats with 250 ml milk'));
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      _profile(PortionAnchor.balanced);
    });

    test('a new account gets the owner\'s goatlife oats, but not the meal as a suggestion', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);

      for (final q in ['goatlife', 'goatlife oats', 'goatlife oats with', 'oats', 'goat']) {
        expect(SavedMealService.instance.search(q), isEmpty, reason: q);
      }
      expect(SavedMealService.instance.topMeals(), isEmpty);

      final oats = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(oats.calories.mid, closeTo(334, 0.01));
      expect(oats.protein.mid, closeTo(20, 0.01));
      expect(oats.carbohydrates!.mid, closeTo(47, 0.01));
      expect(oats.source, 'shared');
      expect(NutritionPipeline.usedSharedNumbers(oats, 'goatlife oats'), isTrue);
      expect((await NutritionPipeline.instance.estimateMeal('2 goatlife oats')).calories.mid, closeTo(668, 0.01));
      expect((await NutritionPipeline.instance.estimateMeal('goat life oats')).calories.mid, closeTo(334, 0.01));
    });

    test('the same meal typed by the new account is priced food by food, in typed order', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      final milkAlone = await NutritionPipeline.instance.estimateMeal('250 ml milk');
      final meal = await NutritionPipeline.instance.estimateMeal('goatlife oats with 250 ml milk');
      expect(meal.items.map((i) => i.name), ['goatlife oats', 'milk']);
      expect(_item(meal, 'goatlife').calories.mid, closeTo(334, 0.01));
      expect(meal.calories.mid, closeTo(334 + milkAlone.calories.mid, 0.01));
      final mixed = await NutritionPipeline.instance.estimateMeal('2 roti with goatlife oats with zorblax crunch with 1 ladle rice');
      expect(mixed.items.map((i) => i.name.split(' ').first), ['roti', 'goatlife', 'zorblax', 'rice']);
    });

    test('a curated food beats the list: one account\'s special-atta roti never reaches others', () async {
      // The list's first "roti" came from an account that makes roti with
      // high-protein atta. Everyone else must still get a plain roti.
      await _signIn(_b, prefs);
      SharedFoodService.instance.seedForTesting('roti', const [
        SharedFood(key: 'roti', unit: 'serving', kcal: 130, protein: 15, carbs: 15, fat: 0.8),
      ]);
      expect(SharedFoodService.instance.lookup('roti', 'serving')?.kcal, 130, reason: 'the list really holds it');
      for (final q in ['2 roti', '2 chapati', '2 phulka', '2 roti with 1 ladle rice']) {
        final r = await NutritionPipeline.instance.estimateMeal(q);
        final roti = r.items.first;
        expect(roti.calories.mid, closeTo(200, 0.5), reason: q);
        expect(roti.protein.mid, closeTo(6, 0.5), reason: q);
        expect(NutritionPipeline.usedSharedNumbers(r, 'roti'), isFalse, reason: q);
      }
    });

    test('once the new account logs it, it is in their own suggestions', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats with 250 ml milk');
      await _logAndRemember('goatlife oats with 250 ml milk', r, DateTime(2026, 12, 19, 8));
      expect(SavedMealService.instance.search('goatlife').map((m) => m.rawInput), contains('goatlife oats with 250 ml milk'));
    });

    test('a food someone logs first goes on the list for everyone', () async {
      await _signIn(_b, prefs);
      final first = await NutritionPipeline.instance.estimateMeal('zorblax crunch');
      final logged = _edited(first, 'zorblax crunch', 240, 9); // B's numbers, their first log
      await _logAndRemember('zorblax crunch', logged, DateTime(2026, 12, 20, 9));

      await _signIn(_c, prefs);
      expect(SavedMealService.instance.search('zorblax'), isEmpty, reason: 'B\'s meal is not C\'s suggestion');
      final r = await NutritionPipeline.instance.estimateMeal('zorblax crunch');
      expect(r.calories.mid, closeTo(240, 0.01));
      expect(r.source, 'shared');
    });

    test('an edit of a food on the list stays with the person who made it', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      await _logAndRemember('goatlife oats', _edited(r, 'goatlife oats', 300, 18), DateTime(2026, 12, 20, 8));
      // B sees their own number from now on.
      final again = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(again.calories.mid, closeTo(300, 0.01));
      expect(again.source, 'user_override');

      // Everyone else still gets the list's number.
      await _signIn(_c, prefs);
      expect((await NutritionPipeline.instance.estimateMeal('goatlife oats')).calories.mid, closeTo(334, 0.01));
      expect(_global[SharedFoodService.keyFor('goatlife oats')]!['serving']!.kcal, 334);
    });

    test('the phone\'s memory prices a food only while a logged meal backs it', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      final at = DateTime(2026, 12, 20, 8);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      // B's own numbers, remembered by this phone only (no saved food).
      final entry = await _logOnPhone('goatlife oats', _edited(r, 'goatlife oats', 265, 9), at, saveFoods: false);
      Future<NutritionResult> oats() => NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect((await oats()).calories.mid, closeTo(265, 0.01));
      expect(NutritionPipeline.usedOwnNumbers(await oats(), 'goatlife oats'), isTrue);

      // Deleted from the log (here or on another device): the list again.
      logFor(at).remove(MealSection.breakfast, entry);
      final after = await oats();
      expect(after.calories.mid, closeTo(334, 0.01), reason: 'not the deleted meal\'s 265');
      expect(NutritionPipeline.usedSharedNumbers(after, 'goatlife oats'), isTrue);
      expect(NutritionPipeline.usedOwnNumbers(after, 'goatlife oats'), isFalse);
      expect(MealMemory.instance.recurringMeals.map((m) => m.rawInput), isNot(contains('goatlife oats')));

      // Undo puts the meal back, and its numbers with it.
      logFor(at).add(MealSection.breakfast, entry);
      expect((await oats()).calories.mid, closeTo(265, 0.01));
    });

    test('removing a food from Your foods forgets every copy of the person\'s numbers', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      await _logOnPhone('goatlife oats', _edited(r, 'goatlife oats', 265, 9), DateTime(2026, 12, 20, 8));
      final meal = await NutritionPipeline.instance.estimateMeal('goatlife oats with 250 ml milk');
      await _logOnPhone('goatlife oats with 250 ml milk', meal, DateTime(2026, 12, 20, 13), saveFoods: false);
      expect((await NutritionPipeline.instance.estimateMeal('goatlife oats')).calories.mid, closeTo(265, 0.01));

      await UserNutritionMemory.instance.deleteOverride('goatlife oats');
      final after = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(after.calories.mid, closeTo(334, 0.01), reason: 'not the forgotten 265 kept on the phone');
      expect(NutritionPipeline.usedSharedNumbers(after, 'goatlife oats'), isTrue);
      // The meal that contains it is still the person's own suggestion.
      expect(SavedMealService.instance.search('goatlife').map((m) => m.rawInput),
          contains('goatlife oats with 250 ml milk'));
    });

    test('the first logger\'s own later edits do not change the list either', () async {
      await _signIn(_b, prefs);
      final r = await NutritionPipeline.instance.estimateMeal('zorblax crunch');
      await _logAndRemember('zorblax crunch', _edited(r, 'zorblax crunch', 240, 9), DateTime(2026, 12, 20, 9));
      await _logAndRemember('zorblax crunch', _edited(r, 'zorblax crunch', 400, 15), DateTime(2026, 12, 20, 13));
      expect((await NutritionPipeline.instance.estimateMeal('zorblax crunch')).calories.mid, closeTo(400, 0.01),
          reason: 'B keeps their edit');
      await _signIn(_c, prefs);
      expect((await NutritionPipeline.instance.estimateMeal('zorblax crunch')).calories.mid, closeTo(240, 0.01));
    });

    test('an untouched offline guess never defines a food; one the person fixed does', () async {
      await _signIn(_b, prefs);
      // No Kyno in tests: an unknown food comes back as the offline guess.
      final guess = await NutritionPipeline.instance.estimateMeal('blorptastic crisps');
      expect(guess.items.single.offlineGuess, isTrue);
      await _logAndRemember('blorptastic crisps', guess, DateTime(2026, 12, 20, 9));
      expect(_global[SharedFoodService.keyFor('blorptastic crisps')], isNull);

      final fixed = await NutritionPipeline.instance.estimateMeal('zindo puffs');
      await _logAndRemember('zindo puffs', _edited(fixed, 'zindo puffs', 130, 2), DateTime(2026, 12, 20, 10));
      expect(_global[SharedFoodService.keyFor('zindo puffs')]!['serving']!.kcal, 130);
    });

    test('the person\'s own numbers always beat the list', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      await UserNutritionMemory.instance.saveOverride('goatlife oats', 300, 18);
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(r.calories.mid, closeTo(300, 0.01));
      expect(r.source, 'user_override');
      expect(NutritionPipeline.usedSharedNumbers(r, 'goatlife oats'), isFalse);
      await _signIn(_owner, prefs);
      expect((await NutritionPipeline.instance.estimateMeal('goatlife oats')).source, 'user_override');
    });

    test('whole meals and meal words never go on the list', () async {
      await _signIn(_b, prefs);
      _shareLogged([
        for (final n in ['dal with rice', 'roti + sabzi', 'dinner', '2 roti'])
          NutritionItem(name: n, quantity: 1, unit: 'serving', estimated: false,
              mode: EstimationMode.directQuantity,
              calories: const NutrientRange(min: 500, max: 500),
              protein: const NutrientRange(min: 10, max: 10)),
      ]);
      expect(_global, isEmpty);
    });

    test('nobody logged it yet: Kyno estimates as before', () async {
      await _signIn(_b, prefs);
      final r = await NutritionPipeline.instance.estimateMeal('zorblax crunch');
      expect(r.source, isNot('shared'));
      expect(NutritionPipeline.usedSharedNumbers(r, 'zorblax crunch'), isFalse);
      expect(_asked, contains('zorblaxcrunch'));
    });

    test('offline: the meal is still estimated, nothing breaks', () async {
      await ownerLogsOats();
      await _signIn(_b, prefs);
      SharedFoodService.instance.fetcherOverride = (keys) async => throw const SocketException('offline');
      final r = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(r.calories.mid.isFinite, isTrue);
      expect(r.source, isNot('shared'));
    });

    test('foods the phone already knows never wait for the server', () async {
      await _signIn(_b, prefs);
      for (final meal in ['2 roti with dal', '1 ladle rice', '250 ml milk', '2 roti with 1 ladle rice with rajma']) {
        await NutritionPipeline.instance.estimateMeal(meal);
      }
      expect(_calls, 0);
    });
  });

  group('curated numbers and units come first', () {
    late SharedPreferences prefs;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      _profile(PortionAnchor.balanced);
    });

    test('the food library and the curry table beat the list', () async {
      _globalAdd('rice', 500, 5, unit: 'ladle');
      _globalAdd('dal', 900, 40);
      await _signIn(_b, prefs);
      final rice = await NutritionPipeline.instance.estimateMeal('1 ladle rice');
      expect(rice.calories.mid, lessThan(300));
      expect(rice.source, isNot('shared'));
      final dal = await NutritionPipeline.instance.estimateMeal('2 roti with dal');
      expect(_item(dal, 'dal').calories.mid, lessThan(300));
      expect(_calls, 0);
    });

    test('per gram numbers scale to grams; per scoop numbers are not used for tbsp', () async {
      _globalAdd('goatlife oats', 3.8, 0.22, unit: 'g');
      _globalAdd('nakpro whey', 120, 24, unit: 'scoop');
      await _signIn(_b, prefs);
      final grams = await NutritionPipeline.instance.estimateMeal('150 g goatlife oats');
      expect(grams.calories.mid, closeTo(570, 0.01));
      expect(grams.source, 'shared');
      expect((await NutritionPipeline.instance.estimateMeal('2 scoop nakpro whey')).calories.mid, closeTo(240, 0.01));
      final tbsp = await NutritionPipeline.instance.estimateMeal('2 tbsp nakpro whey');
      expect(NutritionPipeline.usedSharedNumbers(tbsp, 'nakpro whey'), isFalse);
      final serving = await NutritionPipeline.instance.estimateMeal('goatlife oats');
      expect(NutritionPipeline.usedSharedNumbers(serving, 'goatlife oats'), isFalse,
          reason: 'per gram numbers say nothing about a serving');
    });
  });

  group('a curry from the list is sized by the carbs and the eater type', () {
    late SharedPreferences prefs;
    const curry = 'methi malai matar';

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      _globalAdd(curry, 210, 6, carbs: 12, fat: 15, fiber: 3);
      await _signIn(_b, prefs);
    });

    test('the test curry is one the curry table does not know', () {
      expect(IndianCurryTable.match(curry), isNull);
      expect(FoodRoleClassifier.classify(curry), FoodRole.accompaniment);
    });

    test('2 roti < 2 roti + 1 ladle rice, and carb first < balanced < curry first', () async {
      final byAnchor = <PortionAnchor, (double, double)>{};
      for (final anchor in [PortionAnchor.carbAnchored, PortionAnchor.balanced, PortionAnchor.curryAnchored]) {
        _profile(anchor);
        final roti = _item(await NutritionPipeline.instance.estimateMeal('2 roti with $curry'), 'methi');
        final rice = _item(await NutritionPipeline.instance.estimateMeal('2 roti with 1 ladle rice with $curry'), 'methi');
        expect(_grams(rice), greaterThan(_grams(roti)), reason: '$anchor');
        expect(roti.calories.mid / _grams(roti), closeTo(210 / 150, 0.01), reason: '$anchor density');
        byAnchor[anchor] = (_grams(roti), _grams(rice));
      }
      expect(byAnchor[PortionAnchor.carbAnchored]!.$1, lessThan(byAnchor[PortionAnchor.balanced]!.$1));
      expect(byAnchor[PortionAnchor.balanced]!.$1, lessThan(byAnchor[PortionAnchor.curryAnchored]!.$1));
      expect(byAnchor[PortionAnchor.carbAnchored]!.$2, lessThan(byAnchor[PortionAnchor.balanced]!.$2));
      expect(byAnchor[PortionAnchor.balanced]!.$2, lessThan(byAnchor[PortionAnchor.curryAnchored]!.$2));
    });

    test('a typed amount is logged exactly', () async {
      _profile(PortionAnchor.curryAnchored);
      final it = _item(await NutritionPipeline.instance.estimateMeal('2 roti with 1 katori $curry'), 'methi');
      expect(_grams(it), 150);
      expect(it.calories.mid, closeTo(210, 0.5));
    });
  });

  group('the offline-guess mark', () {
    test('survives saving, copying and scaling; old JSON has none', () {
      final i = NutritionItem(name: 'x', quantity: 1, unit: 'serving', estimated: true,
          mode: EstimationMode.directQuantity,
          calories: const NutrientRange(min: 100, max: 100),
          protein: const NutrientRange(min: 5, max: 5)).markedOfflineGuess();
      expect(NutritionItem.fromJson(jsonDecode(jsonEncode(i.toJson())) as Map<String, dynamic>).offlineGuess, isTrue);
      expect(i.withScalar(2).offlineGuess, isTrue);
      expect(i.withMicros(null).offlineGuess, isTrue);
      expect(i.markedOfflineGuess(false).toJson().containsKey('offlineGuess'), isFalse);
      expect(NutritionItem.fromJson({'name': 'old', 'quantity': 1, 'unit': 'serving'}).offlineGuess, isFalse);
    });

    test('only an estimate made without Kyno is marked', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      _globalAdd('zqx listed bar', 206, 10);
      await _signIn(_b, prefs);
      expect((await NutritionPipeline.instance.estimateMeal('blorptastic crisps')).items.single.offlineGuess, isTrue);
      expect((await NutritionPipeline.instance.estimateMeal('zqx listed bar')).items.single.offlineGuess, isFalse);
      expect((await NutritionPipeline.instance.estimateMeal('2 roti')).items.single.offlineGuess, isFalse);
    });
  });

  group('stress', () {
    test('2000 random meals: foods on the list priced from it, one call per new food', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final rnd = math.Random(20261220);
      const listed = {
        'goatlife oats': 334.0, 'ritebite protein bar': 206.0, 'uncle chips': 258.0,
        'phab protein bar': 247.0, 'beyond snack chips': 380.0, 'munch max': 164.0,
      };
      listed.forEach((name, kcal) => _globalAdd(name, kcal, 8));
      await _signIn(_b, prefs);
      const known = ['roti', 'dal', '1 ladle rice', '250 ml milk', 'curd'];
      final sw = Stopwatch()..start();
      for (var i = 0; i < 2000; i++) {
        final name = listed.keys.elementAt(rnd.nextInt(listed.length));
        final qty = 1 + rnd.nextInt(3);
        final extra = known[rnd.nextInt(known.length)];
        final meal = rnd.nextBool() ? '$qty $name' : '$qty $name with $extra';
        final r = await NutritionPipeline.instance.estimateMeal(meal);
        expect(_item(r, name.split(' ').first).calories.mid, closeTo(listed[name]! * qty, 0.01), reason: meal);
        expect(r.calories.mid.isFinite && r.calories.mid >= 0, isTrue, reason: meal);
      }
      expect(_calls, lessThanOrEqualTo(listed.length), reason: 'answers are cached, not asked per meal');
      expect(sw.elapsed, lessThan(const Duration(seconds: 60)));
    });

    test('keyFor is cheap', () {
      final sw = Stopwatch()..start();
      for (var i = 0; i < 100000; i++) {
        SharedFoodService.keyFor('Haldiram\'s Aloo Bhujia Masala $i Pack');
      }
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    });
  });
}
