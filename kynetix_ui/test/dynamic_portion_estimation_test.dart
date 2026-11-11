import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/services/accompaniment_portion_resolver.dart';
import 'package:kynetix/services/consumed_portion_engine.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Dynamic Accompaniment & Kadhi Portion Tests', () {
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
}
