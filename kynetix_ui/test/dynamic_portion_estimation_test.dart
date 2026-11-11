import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/data/indian_curry_table.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/services/accompaniment_portion_resolver.dart';
import 'package:kynetix/services/consumed_portion_engine.dart';
import 'package:kynetix/services/food_role_classifier.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Tester',
      age: 25,
      gender: 'male',
      height: 175,
      weight: 70,
      workoutDaysMin: 3,
      workoutDaysMax: 4,
      goal: 'muscle',
      portionAnchor: PortionAnchor.carbAnchored,
    );
  });

  group('Kadhi & Table Accompaniments Core Tests', () {
    test('AccompanimentPortionResolver: kadhi scales with roti and rice', () {
      final items2Roti = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'kadhi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res2Roti = AccompanimentPortionResolver.resolve(items2Roti, anchor: PortionAnchor.carbAnchored);
      final kadhi2 = res2Roti.firstWhere((i) => i.name == 'kadhi');

      final items2RotiRice = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'rice', quantity: 1, unit: 'ladle', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 130, max: 130), protein: NutrientRange(min: 2.7, max: 2.7)),
        const NutritionItem(name: 'kadhi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res2RotiRice = AccompanimentPortionResolver.resolve(items2RotiRice, anchor: PortionAnchor.carbAnchored);
      final kadhi2Rice = res2RotiRice.firstWhere((i) => i.name == 'kadhi');

      expect(kadhi2.quantity, 70.0);
      expect(kadhi2Rice.quantity, 130.0);
      expect(kadhi2.calories.mid, closeTo(45.5, 1.0));
      expect(kadhi2Rice.calories.mid, closeTo(84.5, 1.0));
      expect(kadhi2.calories.mid, lessThan(kadhi2Rice.calories.mid));
      expect(kadhi2.protein.mid, lessThan(kadhi2Rice.protein.mid));
    });

    test('Eater habit tiers scale kadhi correctly', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'kadhi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];

      final carbFirst = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored).firstWhere((i) => i.name == 'kadhi');
      final balanced = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.balanced).firstWhere((i) => i.name == 'kadhi');
      final curryFirst = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.curryAnchored).firstWhere((i) => i.name == 'kadhi');

      expect(carbFirst.quantity, 70.0);
      expect(balanced.quantity, 100.0);
      expect(curryFirst.quantity, 150.0);

      expect(carbFirst.calories.mid, lessThan(balanced.calories.mid));
      expect(balanced.calories.mid, lessThan(curryFirst.calories.mid));
    });

    test('End to end NutritionPipeline: 2 roti with kadhi vs 2 roti 1 ladle rice with kadhi', () async {
      final res1 = await NutritionPipeline.instance.estimateMeal('2 roti with kadhi');
      final res2 = await NutritionPipeline.instance.estimateMeal('2 roti 1 ladle rice with kadhi');
      
      final kadhi1 = res1.items.firstWhere((i) => i.name.contains('kadhi'));
      final kadhi2 = res2.items.firstWhere((i) => i.name.contains('kadhi'));
      
      expect(kadhi1.quantity, lessThan(kadhi2.quantity));
      expect(kadhi1.calories.mid, lessThan(kadhi2.calories.mid));
    });

    test('End to end without "with": 2 roti kadhi vs 2 roti 1 ladle rice kadhi', () async {
      final res1 = await NutritionPipeline.instance.estimateMeal('2 roti kadhi');
      final res2 = await NutritionPipeline.instance.estimateMeal('2 roti 1 ladle rice kadhi');
      
      final kadhi1 = res1.items.firstWhere((i) => i.name.contains('kadhi'));
      final kadhi2 = res2.items.firstWhere((i) => i.name.contains('kadhi'));
      
      expect(kadhi1.quantity, lessThan(kadhi2.quantity));
      expect(kadhi1.calories.mid, lessThan(kadhi2.calories.mid));
    });

    test('Re-entrant resolver safety: contextual intake items re-scale dynamically', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'kadhi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final pass1 = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final kadhiPass1 = pass1.firstWhere((i) => i.name == 'kadhi');
      expect(kadhiPass1.quantity, 70.0);
      expect(kadhiPass1.unit, 'g');

      // Now add 1 more roti to the meal list and re-resolve
      final updatedList = [
        const NutritionItem(name: 'roti', quantity: 3, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 300, max: 300), protein: NutrientRange(min: 9, max: 9)),
        kadhiPass1,
      ];
      final pass2 = AccompanimentPortionResolver.resolve(updatedList, anchor: PortionAnchor.carbAnchored);
      final kadhiPass2 = pass2.firstWhere((i) => i.name == 'kadhi');
      // Must dynamically scale to 3 * 35 = 105g, NOT get stuck at 70g
      expect(kadhiPass2.quantity, 105.0);
    });

    test('ConsumedPortionEngine floor clamps without pakoda do not overclamp kadhi', () {
      final floor = ConsumedPortionEngine.instance.estimate('2 roti with kadhi');
      expect(floor, isNotNull);
      expect(floor!.caloriesMin, lessThan(100.0));
    });

    test('ProfileService preserves portionAnchor on null remote field', () {
      final remote = RemoteProfile(
        const UserProfile(
          name: 'RemoteUser',
          age: 26,
          gender: 'male',
          height: 180,
          weight: 75,
          workoutDaysMin: 3,
          workoutDaysMax: 4,
          goal: 'muscle',
          portionAnchor: null,
        ),
        isFullBackup: true,
      );
      const local = UserProfile(
        name: 'LocalUser',
        age: 26,
        gender: 'male',
        height: 180,
        weight: 75,
        workoutDaysMin: 3,
        workoutDaysMax: 4,
        goal: 'muscle',
        portionAnchor: PortionAnchor.carbAnchored,
      );
      final merged = ProfileService.mergeRemoteWithLocal(remote, local);
      expect(merged.portionAnchor, PortionAnchor.carbAnchored);
    });
  });

  group('Generalization Across All Curry Families & Non-Table Accompaniments', () {
    test('Un-tabled dish (e.g. pumpkin curry) dynamically classifies and scales with carbs', () {
      // "pumpkin curry" is NOT in IndianCurryTable
      expect(IndianCurryTable.match('pumpkin curry'), isNull);
      expect(FoodRoleClassifier.classify('pumpkin curry'), FoodRole.accompaniment);

      final items2Roti = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'pumpkin curry', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 120, max: 120), protein: NutrientRange(min: 3, max: 3)),
      ];
      final res2 = AccompanimentPortionResolver.resolve(items2Roti, anchor: PortionAnchor.carbAnchored);
      final pump2 = res2.firstWhere((i) => i.name == 'pumpkin curry');

      final items3Roti1Rice = [
        const NutritionItem(name: 'roti', quantity: 3, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 300, max: 300), protein: NutrientRange(min: 9, max: 9)),
        const NutritionItem(name: 'rice', quantity: 1, unit: 'ladle', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 130, max: 130), protein: NutrientRange(min: 2.7, max: 2.7)),
        const NutritionItem(name: 'pumpkin curry', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 120, max: 120), protein: NutrientRange(min: 3, max: 3)),
      ];
      final res3Rice = AccompanimentPortionResolver.resolve(items3Roti1Rice, anchor: PortionAnchor.carbAnchored);
      final pump3Rice = res3Rice.firstWhere((i) => i.name == 'pumpkin curry');

      // 2 roti * 35 = 70g
      expect(pump2.quantity, 70.0);
      expect(pump2.unit, 'g');
      // 3 roti * 35 + 1 ladle * 45 = 105 + 45 = 150g
      expect(pump3Rice.quantity, 150.0);
      expect(pump3Rice.unit, 'g');
      expect(pump2.calories.mid, lessThan(pump3Rice.calories.mid));
    });

    test('Synthetic dry dish (e.g. arbi fry) correctly detects dry family and scales', () {
      expect(IndianCurryTable.match('arbi fry'), isNull);
      expect(FoodRoleClassifier.classify('arbi fry'), FoodRole.accompaniment);

      final items = [
        const NutritionItem(name: 'roti', quantity: 3, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 300, max: 300), protein: NutrientRange(min: 9, max: 9)),
        const NutritionItem(name: 'arbi fry', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 140, max: 140), protein: NutrientRange(min: 2, max: 2)),
      ];
      // For CurryFamily.dry, carbAnchored = 30g per roti
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final arbi = res.firstWhere((i) => i.name == 'arbi fry');
      expect(arbi.quantity, 90.0); // 3 * 30g = 90g
      expect(arbi.unit, 'g');
    });

    test('Rich protein accompaniment (e.g. mutton curry) detects rich family', () {
      expect(FoodRoleClassifier.classify('mutton curry'), FoodRole.accompaniment);
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'mutton curry', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 220, max: 220), protein: NutrientRange(min: 15, max: 15)),
      ];
      // For CurryFamily.rich, carbAnchored = 30g per roti
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final mutton = res.firstWhere((i) => i.name == 'mutton curry');
      expect(mutton.quantity, 60.0); // 2 * 30g = 60g
      expect(mutton.unit, 'g');
    });

    test('Regional Indian dish suffixes classify as accompaniment', () {
      final sampleDishes = [
        'chicken sukka', 'fish kuzhambu', 'mor kuzhambu', 'avial',
        'cabbage poriyal', 'beans thoran', 'aloo tarkari', 'egg bhurji',
        'tomato saaru', 'rasam', 'macher jhol', 'bhindi bhaji'
      ];
      for (final dish in sampleDishes) {
        expect(FoodRoleClassifier.classify(dish), FoodRole.accompaniment,
            reason: 'Dish "$dish" must classify as FoodRole.accompaniment');
      }
    });
  });

  group('Multi-Accompaniment Sharing & Raita Exemption', () {
    test('Two curries on plate share carbs according to sharing formula', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'dal', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
        const NutritionItem(name: 'bhindi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final dal = res.firstWhere((i) => i.name == 'dal');
      final bhindi = res.firstWhere((i) => i.name == 'bhindi');

      // For 1 curry: dal = 2 * 35 = 70g, bhindi = 2 * 30 = 60g
      // With 2 curries: share = (1 + 0.3 * 1) / 2 = 0.65
      // dal = round(70 * 0.65 to nearest 5) = round(45.5 to 5) = 45g
      // bhindi = round(60 * 0.65 to nearest 5) = round(39.0 to 5) = 40g
      expect(dal.quantity, 45.0);
      expect(bhindi.quantity, 40.0);
    });

    test('Raita does not dilute curries and receives its own side portion', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'dal', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
        const NutritionItem(name: 'dahi', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final dal = res.firstWhere((i) => i.name == 'dal');
      final dahi = res.firstWhere((i) => i.name == 'dahi');

      // Sharing count = 1 (raita excluded from sharing divisor)
      // dal = 2 * 35 = 70g
      // dahi = 2 * 20 = 40g (raita carbAnchored is 20g/roti)
      expect(dal.quantity, 70.0);
      expect(dahi.quantity, 40.0);
    });
  });

  group('All Eating Habit Anchors Scale Universally', () {
    test('All 3 anchors scale synthetic dishes and table dishes strictly in order', () {
      final dishesToTest = [
        'kadhi',
        'chole',
        'palak paneer',
        'aloo gobi',
        'lauki',
        'zucchini curry', // synthetic vegGravy
        'bhindi fry',      // synthetic dry
      ];

      for (final dishName in dishesToTest) {
        final items = [
          const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
          NutritionItem(name: dishName, quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: const NutrientRange(min: 100, max: 100), protein: const NutrientRange(min: 3, max: 3)),
        ];

        final carbFirst = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored).firstWhere((i) => i.name == dishName);
        final balanced = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.balanced).firstWhere((i) => i.name == dishName);
        final curryFirst = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.curryAnchored).firstWhere((i) => i.name == dishName);

        expect(carbFirst.quantity, lessThanOrEqualTo(balanced.quantity),
            reason: '$dishName: carbFirst (${carbFirst.quantity}g) must be <= balanced (${balanced.quantity}g)');
        expect(balanced.quantity, lessThan(curryFirst.quantity),
            reason: '$dishName: balanced (${balanced.quantity}g) must be < curryFirst (${curryFirst.quantity}g)');
        expect(carbFirst.calories.mid, lessThanOrEqualTo(balanced.calories.mid));
        expect(balanced.calories.mid, lessThan(curryFirst.calories.mid));
      }
    });
  });

  group('Staple Breads & Rice Conversions', () {
    test('Different breads scale curry by their specific portion size', () {
      final itemsNaan = [
        const NutritionItem(name: 'naan', quantity: 1, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 260, max: 260), protein: NutrientRange(min: 8, max: 8)),
        const NutritionItem(name: 'paneer butter masala', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final itemsPhulka = [
        const NutritionItem(name: 'phulka', quantity: 1, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 80, max: 80), protein: NutrientRange(min: 2.5, max: 2.5)),
        const NutritionItem(name: 'paneer butter masala', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];

      final resNaan = AccompanimentPortionResolver.resolve(itemsNaan, anchor: PortionAnchor.balanced);
      final resPhulka = AccompanimentPortionResolver.resolve(itemsPhulka, anchor: PortionAnchor.balanced);

      final paneerNaan = resNaan.firstWhere((i) => i.name == 'paneer butter masala');
      final paneerPhulka = resPhulka.firstWhere((i) => i.name == 'paneer butter masala');

      // Naan has factor 1.8; Phulka has factor 0.8
      expect(paneerNaan.quantity, greaterThan(paneerPhulka.quantity));
      expect(paneerNaan.quantity, 80.0); // 1.8 * 45 = 81 -> round to 80g
      expect(paneerPhulka.quantity, 35.0); // 0.8 * 45 = 36 -> round to 35g
    });

    test('Plate of rice scales liquid dal substantially more than 1 ladle', () {
      final items1Ladle = [
        const NutritionItem(name: 'rice', quantity: 1, unit: 'ladle', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 130, max: 130), protein: NutrientRange(min: 2.7, max: 2.7)),
        const NutritionItem(name: 'dal tadka', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final items1Plate = [
        const NutritionItem(name: 'rice', quantity: 1, unit: 'plate', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 325, max: 325), protein: NutrientRange(min: 6.75, max: 6.75)),
        const NutritionItem(name: 'dal tadka', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];

      final resLadle = AccompanimentPortionResolver.resolve(items1Ladle, anchor: PortionAnchor.balanced);
      final resPlate = AccompanimentPortionResolver.resolve(items1Plate, anchor: PortionAnchor.balanced);

      final dalLadle = resLadle.firstWhere((i) => i.name == 'dal tadka');
      final dalPlate = resPlate.firstWhere((i) => i.name == 'dal tadka');

      // 1 ladle = 85g dal tadka in balanced
      // 1 plate = 2.5 ladles = 2.5 * 85 = 212.5 -> 215g
      expect(dalLadle.quantity, 85.0);
      expect(dalPlate.quantity, 215.0);
      expect(dalPlate.quantity, greaterThan(dalLadle.quantity * 2));
    });
  });

  group('Explicit User Quantities Strict Preservation', () {
    test('User typed grams, katori, bowl, or ladle are strictly preserved', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'dal tadka', quantity: 200, unit: 'g', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 210, max: 210), protein: NutrientRange(min: 9, max: 9)),
        const NutritionItem(name: 'chole', quantity: 1, unit: 'katori', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 225, max: 225), protein: NutrientRange(min: 9, max: 9)),
      ];

      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final dal = res.firstWhere((i) => i.name == 'dal tadka');
      final chole = res.firstWhere((i) => i.name == 'chole');

      // Explicit grams: 200g
      expect(dal.quantity, 200.0);
      expect(dal.unit, 'g');
      // Explicit katori: 1 katori = 150g
      expect(chole.quantity, 1.0);
      expect(chole.unit, 'katori');
      expect(chole.calories.mid, closeTo(225.0, 1.0));
    });

    test('Pinned items are completely untouched', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 2, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 200, max: 200), protein: NutrientRange(min: 6, max: 6)),
        const NutritionItem(name: 'kadhi', quantity: 1, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 300, max: 300), protein: NutrientRange(min: 15, max: 15)),
      ];
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored, pinned: {'kadhi'});
      final kadhi = res.firstWhere((i) => i.name == 'kadhi');

      expect(kadhi.calories.mid, 300.0);
      expect(kadhi.protein.mid, 15.0);
      expect(kadhi.unit, 'serving');
    });
  });

  group('Stress & Edge Case Testing', () {
    test('Zero carbs on plate defaults to standard 1 katori (150g)', () {
      final items = [
        const NutritionItem(name: 'chole', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.carbAnchored);
      final chole = res.first;
      expect(chole.quantity, 150.0);
      expect(chole.unit, 'g');
    });

    test('High carb counts scale safely without overflow or infinity', () {
      final items = [
        const NutritionItem(name: 'roti', quantity: 20, unit: 'serving', estimated: false, mode: EstimationMode.directQuantity, calories: NutrientRange(min: 2000, max: 2000), protein: NutrientRange(min: 60, max: 60)),
        const NutritionItem(name: 'dal', quantity: 1, unit: 'serving', estimated: true, mode: EstimationMode.contextualIntake, calories: NutrientRange(min: 0, max: 0), protein: NutrientRange(min: 0, max: 0)),
      ];
      final res = AccompanimentPortionResolver.resolve(items, anchor: PortionAnchor.curryAnchored);
      final dal = res.firstWhere((i) => i.name == 'dal');

      // 20 roti * 75g = 1500g
      expect(dal.quantity, 1500.0);
      expect(dal.calories.mid, greaterThan(1000.0));
      expect(dal.calories.mid.isFinite, isTrue);
      expect(dal.calories.mid.isNaN, isFalse);
    });

    test('100 randomized combinations never crash, produce finite positive macros', () {
      final rng = math.Random(42);
      final staples = ['roti', 'phulka', 'naan', 'paratha', 'rice', 'chawal', 'thepla'];
      final accompaniments = [
        'kadhi', 'dal tadka', 'chole', 'rajma', 'paneer butter masala',
        'palak paneer', 'aloo gobi', 'bhindi', 'mix veg', 'dahi',
        'pumpkin curry', 'arbi fry', 'tori sabzi', 'mutton curry', 'cabbage poriyal'
      ];
      final anchors = [PortionAnchor.carbAnchored, PortionAnchor.balanced, PortionAnchor.curryAnchored];

      for (var iter = 0; iter < 100; iter++) {
        final stapleCount = rng.nextInt(3) + 1; // 1 to 3 staples
        final accCount = rng.nextInt(3) + 1;    // 1 to 3 accompaniments
        final anchor = anchors[rng.nextInt(anchors.length)];

        final items = <NutritionItem>[];
        for (var s = 0; s < stapleCount; s++) {
          final name = staples[rng.nextInt(staples.length)];
          final qty = (rng.nextInt(4) + 1).toDouble();
          final unit = name.contains('rice') || name.contains('chawal') ? 'ladle' : 'serving';
          items.add(NutritionItem(
            name: name,
            quantity: qty,
            unit: unit,
            estimated: false,
            mode: EstimationMode.directQuantity,
            calories: NutrientRange(min: qty * 100, max: qty * 100),
            protein: NutrientRange(min: qty * 3, max: qty * 3),
          ));
        }
        for (var a = 0; a < accCount; a++) {
          final name = accompaniments[rng.nextInt(accompaniments.length)];
          items.add(NutritionItem(
            name: name,
            quantity: 1,
            unit: 'serving',
            estimated: true,
            mode: EstimationMode.contextualIntake,
            calories: const NutrientRange(min: 80, max: 80),
            protein: const NutrientRange(min: 4, max: 4),
          ));
        }

        final resolved = AccompanimentPortionResolver.resolve(items, anchor: anchor);
        expect(resolved.length, items.length);

        for (final item in resolved) {
          expect(item.quantity, greaterThan(0));
          expect(item.calories.mid, greaterThan(0));
          expect(item.protein.mid, greaterThanOrEqualTo(0));
          expect(item.calories.mid.isFinite, isTrue);
          expect(item.calories.mid.isNaN, isFalse);
          expect(item.protein.mid.isFinite, isTrue);
          expect(item.protein.mid.isNaN, isFalse);
        }
      }
    });
  });
}
