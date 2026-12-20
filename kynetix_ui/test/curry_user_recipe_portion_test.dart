import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/data/indian_curry_table.dart' show CurryFamily;
import 'package:kynetix/services/accompaniment_portion_resolver.dart';
import 'package:kynetix/services/curry_portion_learner.dart';
import 'package:kynetix/services/nutrition_hydration_guard.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/user_curry_density.dart';
import 'package:kynetix/services/user_nutrition_memory.dart';

// How much curry a meal logs depends on what it was eaten with (roti, rice)
// and the person's eater type, for ANY curry, dal, sabzi or gravy. A curry the
// person saved their own numbers for keeps their recipe (macros per gram) and
// is sized the same way; eaten on its own it logs exactly their number.

const _user = 'curry-user';

void _profile(PortionAnchor anchor) {
  ProfileService.instance.currentUserProfile = UserProfile(
    name: 'T', age: 25, gender: 'male', height: 175, weight: 70,
    workoutDaysMin: 3, workoutDaysMax: 4, goal: 'muscle', portionAnchor: anchor);
}

Future<NutritionItem> _curry(String meal, String curryWord) async {
  final r = await NutritionPipeline.instance.estimateMeal(meal);
  return r.items.firstWhere((i) => i.name.contains(curryWord));
}

double _gramsOf(NutritionItem i) {
  final g = AccompanimentPortionResolver.gramsPerUnit(i.unit);
  return g == null ? i.quantity : i.quantity * g;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({'cached_owner_user_id_v1': _user});
    NutritionHydrationGuard.instance.reset();
    NutritionHydrationGuard.instance.currentUserIdOverride = _user;
    NutritionHydrationGuard.instance.markComplete(_user);
    await UserNutritionMemory.instance.clearAll();
    await UserNutritionMemory.instance.init();
    await CurryPortionLearner.instance.initForUser(_user);
    _profile(PortionAnchor.balanced);
  });

  group('curry amount follows the carbs and the eater type (no saved recipe)', () {
    const curries = ['dal', 'aloo gobi', 'paneer butter masala', 'lauki sabzi', 'rajma', 'kadhi'];

    for (final curry in curries) {
      test('$curry: 2 roti < 2 roti + 1 ladle rice, for every eater type', () async {
        for (final anchor in PortionAnchor.values) {
          _profile(anchor);
          final withRoti = await _curry('2 roti with $curry', curry.split(' ').first);
          final withRice = await _curry('2 roti with 1 ladle rice with $curry', curry.split(' ').first);
          expect(_gramsOf(withRice), greaterThan(_gramsOf(withRoti)), reason: '$curry $anchor grams');
          expect(withRice.calories.mid, greaterThan(withRoti.calories.mid), reason: '$curry $anchor kcal');
        }
      });

      test('$curry: carb first < balanced < curry first', () async {
        final grams = <double>[];
        for (final anchor in [PortionAnchor.carbAnchored, PortionAnchor.balanced, PortionAnchor.curryAnchored]) {
          _profile(anchor);
          grams.add(_gramsOf(await _curry('2 roti with $curry', curry.split(' ').first)));
        }
        expect(grams[0], lessThan(grams[1]));
        expect(grams[1], lessThan(grams[2]));
      });
    }

    test('dal grams per eater type match the curry family table', () async {
      const expected = {
        PortionAnchor.carbAnchored: (70.0, 130.0),
        PortionAnchor.balanced: (100.0, 185.0),
        PortionAnchor.curryAnchored: (150.0, 270.0),
      };
      for (final e in expected.entries) {
        _profile(e.key);
        expect(_gramsOf(await _curry('2 roti with dal', 'dal')), e.value.$1, reason: '${e.key}');
        expect(_gramsOf(await _curry('2 roti with 1 ladle rice with dal', 'dal')), e.value.$2, reason: '${e.key}');
      }
    });

    test('an amount the person typed is logged exactly, whatever the carbs', () async {
      for (final anchor in PortionAnchor.values) {
        _profile(anchor);
        expect(_gramsOf(await _curry('2 roti with 1 katori dal', 'dal')), 150, reason: '$anchor katori');
        expect(_gramsOf(await _curry('2 roti with 150 g dal', 'dal')), 150, reason: '$anchor grams');
        expect(_gramsOf(await _curry('3 roti with 1 ladle rice with 2 katori rajma', 'rajma')), 300, reason: '$anchor 2 katori');
      }
    });

    test('a curry with no roti or rice is one katori per serving', () async {
      expect(_gramsOf(await _curry('dal', 'dal')), 150);
      expect(_gramsOf(await _curry('aloo gobi', 'aloo')), 150);
    });
  });

  group('a saved recipe keeps the person\'s numbers and is still sized', () {
    test('per gram recipe (saved from a sized curry): their density, carb sized amount', () async {
      await UserNutritionMemory.instance.saveOverride('dal', 1.2, 0.06,
          carbohydratesPerUnit: 0.12, fatPerUnit: 0.04, fiberPerUnit: 0.02, referenceQuantity: 70, referenceUnit: 'g');
      for (final anchor in PortionAnchor.values) {
        _profile(anchor);
        final withRoti = await _curry('2 roti with dal', 'dal');
        final withRice = await _curry('2 roti with 1 ladle rice with dal', 'dal');
        // Their recipe: 1.2 kcal and 0.06 g protein per gram.
        expect(withRoti.calories.mid / _gramsOf(withRoti), closeTo(1.2, 0.01));
        expect(withRice.calories.mid / _gramsOf(withRice), closeTo(1.2, 0.01));
        expect(withRoti.protein.mid / _gramsOf(withRoti), closeTo(0.06, 0.001));
        expect(_gramsOf(withRice), greaterThan(_gramsOf(withRoti)), reason: '$anchor');
      }
    });

    test('per serving number: exact on its own, sized with carbs', () async {
      await UserNutritionMemory.instance.saveOverride('butter chicken', 815, 45, referenceUnit: 'serving');
      _profile(PortionAnchor.curryAnchored);
      final alone = await NutritionPipeline.instance.estimateMeal('butter chicken');
      expect(alone.calories.mid, 815);
      final half = await NutritionPipeline.instance.estimateMeal('0.5 butter chicken');
      expect(half.calories.mid, 407.5);

      _profile(PortionAnchor.carbAnchored);
      final two = await _curry('2 roti with butter chicken', 'chicken');
      final twoRice = await _curry('2 roti with 1 ladle rice with butter chicken', 'chicken');
      expect(twoRice.calories.mid, greaterThan(two.calories.mid));
      expect(two.calories.mid, lessThan(815));
    });

    test('works for any sabzi or gravy, not only dal', () async {
      await UserNutritionMemory.instance.saveOverride('bhindi masala', 1.6, 0.03, referenceQuantity: 100, referenceUnit: 'g');
      _profile(PortionAnchor.balanced);
      final a = await _curry('2 roti with bhindi masala', 'bhindi');
      final b = await _curry('3 roti with 1 ladle rice with bhindi masala', 'bhindi');
      expect(a.calories.mid / _gramsOf(a), closeTo(1.6, 0.01));
      expect(b.calories.mid / _gramsOf(b), closeTo(1.6, 0.01));
      expect(_gramsOf(b), greaterThan(_gramsOf(a)));
    });

    test('typed amount uses the saved recipe', () async {
      await UserNutritionMemory.instance.saveOverride('dal', 1.2, 0.06, referenceQuantity: 70, referenceUnit: 'g');
      final d = await _curry('2 roti with 150 g dal', 'dal');
      expect(_gramsOf(d), 150);
      expect(d.calories.mid, closeTo(180, 0.5));
    });

    test('another account never gets this person\'s recipe', () async {
      await UserNutritionMemory.instance.saveOverride('dal', 1.2, 0.06, referenceQuantity: 70, referenceUnit: 'g');
      expect(UserCurryDensity.dishFor('dal'), isNotNull);
      NutritionHydrationGuard.instance.currentUserIdOverride = 'someone-else';
      NutritionHydrationGuard.instance.markComplete('someone-else');
      expect(UserCurryDensity.dishFor('dal'), isNull);
      final d = await _curry('2 roti with dal', 'dal');
      expect(d.calories.mid / _gramsOf(d), closeTo(0.75, 0.01), reason: 'table dal, not the other account\'s');
    });

    test('non curries are never turned into recipes', () async {
      await UserNutritionMemory.instance.saveOverride('roti', 120, 4, referenceUnit: 'piece');
      expect(UserCurryDensity.dishFor('roti'), isNull);
      final r = await NutritionPipeline.instance.estimateMeal('2 roti');
      expect(r.calories.mid, 240);
    });
  });

  group('dishFromPerUnit guards', () {
    test('unit that is not a curry measure gives no recipe', () {
      expect(AccompanimentPortionResolver.dishFromPerUnit(name: 'dal', unit: 'piece', kcalPerUnit: 100, proteinPerUnit: 4), isNull);
      expect(AccompanimentPortionResolver.dishFromPerUnit(name: 'dal', unit: 'g', kcalPerUnit: 0, proteinPerUnit: 0), isNull);
      expect(AccompanimentPortionResolver.dishFromPerUnit(name: 'dal', unit: 'g', kcalPerUnit: double.nan, proteinPerUnit: 0), isNull);
    });

    test('implausible energy is capped, proportions kept', () {
      final d = AccompanimentPortionResolver.dishFromPerUnit(name: 'dal', unit: 'serving', kcalPerUnit: 5000, proteinPerUnit: 200)!;
      expect(d.kcal, lessThanOrEqualTo(450));
      final raw = 5000 * 100 / 150, rawP = 200 * 100 / 150;
      expect(d.protein / d.kcal, closeTo(rawP / raw, 1e-9));
    });

    test('missing macros follow the usual dish at the person\'s energy', () {
      final d = AccompanimentPortionResolver.dishFromPerUnit(name: 'rajma', unit: 'g', kcalPerUnit: 1.4, proteinPerUnit: 0.06)!;
      expect(d.kcal, closeTo(140, 1e-9));
      expect(d.carbs, greaterThan(0));
      expect(d.fat, greaterThan(0));
    });

    test('family is read from any curry name', () {
      expect(AccompanimentPortionResolver.familyOf('moong dal tadka').name, 'liquid');
      expect(AccompanimentPortionResolver.familyOf('pumpkin sabzi').name, 'vegGravy');
      expect(AccompanimentPortionResolver.familyOf('arbi fry').name, 'dry');
      expect(AccompanimentPortionResolver.familyOf('boondi raita').name, 'raita');
    });
  });

  group('learns how much curry this person really eats', () {
    test('one correction changes nothing; two start to apply', () async {
      _profile(PortionAnchor.carbAnchored);
      expect(_gramsOf(await _curry('2 roti with dal', 'dal')), 70);
      await CurryPortionLearner.instance.record(CurryFamily.liquid, sizedGrams: 70, typedGrams: 120);
      expect(CurryPortionLearner.instance.scales, isEmpty);
      expect(_gramsOf(await _curry('2 roti with dal', 'dal')), 70);
      await CurryPortionLearner.instance.record(CurryFamily.liquid, sizedGrams: 130, typedGrams: 220);
      final scale = CurryPortionLearner.instance.scales[CurryFamily.liquid]!;
      expect(scale, greaterThan(1.4));
      final dal = _gramsOf(await _curry('2 roti with dal', 'dal'));
      expect(dal, greaterThan(70));
      // Kadhi is in the same family (eaten the same way), sabzi is not.
      expect(_gramsOf(await _curry('2 roti with kadhi', 'kadhi')), greaterThan(70));
      expect(_gramsOf(await _curry('2 roti with aloo gobi', 'aloo')), 60);
      // Typed amounts are never scaled.
      expect(_gramsOf(await _curry('2 roti with 1 katori dal', 'dal')), 150);
    });

    test('a typo cannot swing it and it stays bounded', () async {
      for (var i = 0; i < 10; i++) {
        await CurryPortionLearner.instance.record(CurryFamily.dry, sizedGrams: 60, typedGrams: 6000);
      }
      expect(CurryPortionLearner.instance.scales[CurryFamily.dry], lessThanOrEqualTo(CurryPortionLearner.maxScale));
      for (var i = 0; i < 10; i++) {
        await CurryPortionLearner.instance.record(CurryFamily.dry, sizedGrams: 60, typedGrams: 1);
      }
      expect(CurryPortionLearner.instance.scales[CurryFamily.dry], greaterThanOrEqualTo(CurryPortionLearner.minScale));
      await CurryPortionLearner.instance.record(CurryFamily.dry, sizedGrams: 0, typedGrams: 50);
      await CurryPortionLearner.instance.record(CurryFamily.dry, sizedGrams: double.nan, typedGrams: 50);
      expect(CurryPortionLearner.instance.samplesFor(CurryFamily.dry), 20);
    });

    test('learned per account, survives a reload, never shared', () async {
      await CurryPortionLearner.instance.record(CurryFamily.legume, sizedGrams: 100, typedGrams: 150);
      await CurryPortionLearner.instance.record(CurryFamily.legume, sizedGrams: 100, typedGrams: 150);
      expect(CurryPortionLearner.instance.scales, contains(CurryFamily.legume));

      await CurryPortionLearner.instance.initForUser(_user);
      expect(CurryPortionLearner.instance.scales[CurryFamily.legume], closeTo(1.5, 1e-9));

      NutritionHydrationGuard.instance.currentUserIdOverride = 'other-user';
      NutritionHydrationGuard.instance.markComplete('other-user');
      expect(CurryPortionLearner.instance.scales, isEmpty, reason: 'not loaded for this account');
      await CurryPortionLearner.instance.initForUser('other-user');
      expect(CurryPortionLearner.instance.scales, isEmpty);
    });
  });

  test('stress: 2000 random meals stay finite, positive and grow with carbs', () async {
    final rnd = math.Random(42);
    const curries = ['dal', 'chole', 'aloo matar', 'paneer tikka masala', 'bhindi', 'kadhi', 'egg curry', 'mix veg', 'sambar'];
    const breads = ['roti', 'paratha', 'naan', 'puri'];
    final start = DateTime.now();
    for (var n = 0; n < 2000; n++) {
      final anchor = PortionAnchor.values[rnd.nextInt(3)];
      final curry = curries[rnd.nextInt(curries.length)];
      final bread = breads[rnd.nextInt(breads.length)];
      final count = 1 + rnd.nextInt(5);
      final ladles = rnd.nextInt(3);
      final items = <NutritionItem>[
        NutritionItem(name: bread, quantity: count.toDouble(), unit: 'serving', estimated: false, mode: EstimationMode.directQuantity,
            calories: NutrientRange(min: 100.0 * count, max: 100.0 * count), protein: NutrientRange(min: 3.0 * count, max: 3.0 * count)),
        if (ladles > 0)
          NutritionItem(name: 'rice', quantity: ladles.toDouble(), unit: 'ladle', estimated: false, mode: EstimationMode.directQuantity,
              calories: NutrientRange(min: 130.0 * ladles, max: 130.0 * ladles), protein: NutrientRange(min: 2.7 * ladles, max: 2.7 * ladles)),
        NutritionItem(name: curry, quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake,
            calories: const NutrientRange(min: 0, max: 0), protein: const NutrientRange(min: 0, max: 0)),
      ];
      final out = AccompanimentPortionResolver.resolve(items, anchor: anchor);
      final more = AccompanimentPortionResolver.resolve([
        items.first, if (ladles > 0) items[1],
        NutritionItem(name: 'rice', quantity: 1, unit: 'ladle', estimated: false, mode: EstimationMode.directQuantity,
            calories: const NutrientRange(min: 130, max: 130), protein: const NutrientRange(min: 2.7, max: 2.7)),
        items.last,
      ], anchor: anchor);
      final c = out.last, c2 = more.last;
      for (final v in [c.calories.mid, c.protein.mid, c.quantity, c2.calories.mid]) {
        expect(v.isFinite && v > 0, isTrue, reason: '$bread x$count + $ladles ladle + $curry ($anchor): $v');
      }
      expect(c2.quantity, greaterThanOrEqualTo(c.quantity), reason: 'more rice never means less $curry');
    }
    // 4,000 resolves: about 4 to 6 s on the dev laptop, so this only catches
    // runaway (e.g. quadratic) work, with room for slower CI machines.
    expect(DateTime.now().difference(start).inMilliseconds, lessThan(20000));
  });
}
