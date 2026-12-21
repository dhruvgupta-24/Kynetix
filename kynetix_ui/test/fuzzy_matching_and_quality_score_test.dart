import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/services/item_parser.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/meal_memory.dart';
import 'package:kynetix/services/user_nutrition_memory.dart';
import 'package:kynetix/services/personal_nutrition_memory.dart';
import 'package:kynetix/services/nutrition_hydration_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://mock.supabase.co',
      publishableKey: 'mock-anon-key',
    );
    // Enable hydration guards so memory looks up correctly
    NutritionHydrationGuard.instance.currentUserIdOverride = 'user-1234';
    NutritionHydrationGuard.instance.markComplete('user-1234');
    await UserNutritionMemory.instance.init();
    await PersonalNutritionMemory.instance.init();
    await MealMemory.instance.init();
  });

  group('Fuzzy spelling corrections', () {
    setUp(() async {
      // Register custom food to test custom food protection
      await UserNutritionMemory.instance.saveOverride(
        'customfoodxyz',
        100.0,
        20.0,
      );
      // Register a very long food name to test >95% high confidence auto-correct
      await UserNutritionMemory.instance.saveOverride(
        'supercalifragilisticexpialidocious',
        200.0,
        15.0,
      );
    });

    test('Medium confidence suggestions (80% - 95%)', () {
      final srouts = ItemParser.getSpellingSuggestion('srouts');
      expect(srouts, isNotNull);
      expect(srouts!.suggested, equals('sprouts'));
      expect(srouts.confidence, inInclusiveRange(0.80, 0.95));

      final bannana = ItemParser.getSpellingSuggestion('bannana');
      expect(bannana, isNotNull);
      expect(bannana!.suggested, equals('banana'));
      expect(bannana.confidence, inInclusiveRange(0.80, 0.95));

      final paner = ItemParser.getSpellingSuggestion('paner');
      expect(paner, isNotNull);
      expect(paner!.suggested, equals('paneer'));
      expect(paner.confidence, inInclusiveRange(0.80, 0.95));

      final oatz = ItemParser.getSpellingSuggestion('oatz');
      expect(oatz, isNotNull);
      expect(oatz!.suggested, equals('oats'));
      // short-word rule match (maxLen <= 4, dist <= 1)
      expect(oatz.confidence, inInclusiveRange(0.80, 0.95));
    });

    test('Medium confidence are NOT silently auto-corrected', () {
      expect(ItemParser.correctSpelling('srouts'), equals('srouts'));
      expect(ItemParser.correctSpelling('bannana'), equals('bannana'));
      expect(ItemParser.correctSpelling('paner'), equals('paner'));
      expect(ItemParser.correctSpelling('oatz'), equals('oatz'));
    });

    test('Protected brands and custom foods suggestions are blocked', () {
      // goatlife (protected brand)
      final goatlifeTypo = ItemParser.getSpellingSuggestion('goatlif');
      expect(goatlifeTypo, isNull);

      // troovy (protected brand)
      final troovyTypo = ItemParser.getSpellingSuggestion('troov');
      expect(troovyTypo, isNull);

      // myprotein (protected brand)
      final myproteinTypo = ItemParser.getSpellingSuggestion('myprotei');
      expect(myproteinTypo, isNull);

      // customfoodxyz (user custom food)
      final customfoodTypo = ItemParser.getSpellingSuggestion('customfoodxy');
      expect(customfoodTypo, isNull);
    });

    test('High confidence (>95%) are silently auto-corrected', () {
      final input = 'supercalifragilisticexpialidociou'; // length 33, dist 1
      expect(ItemParser.correctSpelling(input), equals('supercalifragilisticexpialidocious'));
    });

    test('Multi-word spelling suggestions', () {
      final peenut = ItemParser.getSpellingSuggestion('peenut butter');
      expect(peenut, isNotNull);
      expect(peenut!.suggested, equals('peanut butter'));

      final protien = ItemParser.getSpellingSuggestion('protien shake');
      expect(protien, isNotNull);
      expect(protien!.suggested, equals('protein shake'));

      final chickn = ItemParser.getSpellingSuggestion('chickn breast');
      expect(chickn, isNotNull);
      expect(chickn!.suggested, equals('chicken breast'));
    });

    test('Custom food protection: user-created foods never replaced', () async {
      await UserNutritionMemory.instance.saveOverride('massgainerx', 800, 50);
      
      // Since it is in UserNutritionMemory, it is protected and must not suggest replacing it
      final massgainer = ItemParser.getSpellingSuggestion('massgainerx');
      expect(massgainer, isNull);
    });

    test('Ranking priority tie-breaker (User > Saved > Template > Database)', () async {
      // Create saved food "browniex" (Priority 2)
      final dummyResult = NutritionResult(
        canonicalMeal: 'browniex',
        items: const [],
        calories: const NutrientRange(min: 180, max: 180),
        protein: const NutrientRange(min: 2, max: 2),
        confidence: 0.98,
        warnings: const [],
        source: 'test_stub',
        createdAt: DateTime.now(),
      );
      await MealMemory.instance.store('1 serving browniex', dummyResult);

      // Now query "browniez" which is distance 1 from both "browniex" (Saved food, Priority 2) 
      // and "brownie" (built-in template, Priority 3)
      final sug = ItemParser.getSpellingSuggestion('browniez');
      expect(sug, isNotNull);
      // Priority 2 (browniex) wins over Priority 3 (brownie)
      expect(sug!.suggested, equals('browniex'));
    });

    test('Negative corrections (standard/correct foods stay unchanged)', () {
      expect(ItemParser.correctSpelling('rice'), equals('rice'));
      expect(ItemParser.correctSpelling('milk'), equals('milk'));
      expect(ItemParser.correctSpelling('bread'), equals('bread'));
      expect(ItemParser.correctSpelling('chips'), equals('chips'));
      expect(ItemParser.correctSpelling('goatlife'), equals('goatlife'));
      expect(ItemParser.correctSpelling('troovy'), equals('troovy'));
      expect(ItemParser.correctSpelling('myprotein'), equals('myprotein'));
      expect(ItemParser.correctSpelling('customfoodxyz'), equals('customfoodxyz'));
    });

    test('Layered spelling correction regression test cases', () {
      // Typo corrections
      expect(ItemParser.correctSpelling('xhaat'), equals('chaat'));
      expect(ItemParser.correctSpelling('xaat'), equals('chaat'));
      expect(ItemParser.correctSpelling('pnner'), equals('paneer'));
      expect(ItemParser.correctSpelling('panner'), equals('paneer'));
      expect(ItemParser.correctSpelling('chiken'), equals('chicken'));
      expect(ItemParser.correctSpelling('chkien'), equals('chicken'));
      expect(ItemParser.correctSpelling('pratha'), equals('paratha'));
      expect(ItemParser.correctSpelling('biryni'), equals('biryani'));
      expect(ItemParser.correctSpelling('rajmah'), equals('rajma'));

      // Multi-word / compound corrections
      expect(ItemParser.correctSpelling('aloo pratha'), equals('aloo paratha'));
      expect(ItemParser.correctSpelling('sprouts xhaat'), equals('sprouts chaat'));

      final parsed = ItemParser.parse('190 sprouts xhaat');
      expect(parsed, hasLength(1));
      expect(parsed.first.normalizedName, equals('sprouts chaat'));
      expect(parsed.first.quantity, equals(190.0));

      // Negative corrections: correct inputs preserved
      expect(ItemParser.correctSpelling('paneer'), equals('paneer'));
      expect(ItemParser.correctSpelling('chicken'), equals('chicken'));
      expect(ItemParser.correctSpelling('biryani'), equals('biryani'));
      expect(ItemParser.correctSpelling('rajma'), equals('rajma'));
      expect(ItemParser.correctSpelling('chaat'), equals('chaat'));
      expect(ItemParser.correctSpelling('sprouts chaat'), equals('sprouts chaat'));
      expect(ItemParser.correctSpelling('paneer butter masala'), equals('paneer butter masala'));
    });
  });

  group('Food Quality Score calculations', () {
    test('Dynamic calculation of quality scores for chips/snack items', () async {
      final pipeline = NutritionPipeline.instance;
      final result = await pipeline.estimateMeal('chips');
      
      expect(result.mealQualityScore, isNotNull);
      expect(result.mealQualityScore, greaterThan(0));
      expect(result.mealQualityExplanation, isNotNull);
      expect(result.mealQualityPositive, isNotNull);
      expect(result.mealQualityImprovement, isNotNull);
    });

    test('Quality score is set for items returned from memory defaults', () {
      // MealMemory default known foods (like whey/tofu)
      final wheyResult = MealMemory.instance.lookupExactKnownFood('1 scoop whey');
      expect(wheyResult, isNotNull);
      expect(wheyResult!.mealQualityScore, isNotNull);
      expect(wheyResult.mealQualityScore, greaterThan(0));

      final tofuResult = MealMemory.instance.lookupExactKnownFood('150 g tofu');
      expect(tofuResult, isNotNull);
      expect(tofuResult!.mealQualityScore, isNotNull);
      expect(tofuResult.mealQualityScore, greaterThan(0));
    });

    test('Quality score is set for items returned from a person\'s own saved food', () async {
      await PersonalNutritionMemory.instance.saveOverride(
          rawInput: 'my whey', label: 'my whey', kcal: 115, protein: 22);
      final result = PersonalNutritionMemory.instance.lookupExact('my whey');
      expect(result, isNotNull);
      expect(result!.mealQualityScore, isNotNull);
      expect(result.mealQualityScore, greaterThan(0));
    });

    test('Source attribution priority routing in pipeline', () async {
      // 1. exact_known (branded food) should set source to memory_exact
      final pipeline = NutritionPipeline.instance;
      final pbResult = await pipeline.estimateMeal('2 tbsp peanut butter');
      expect(pbResult.source, equals('memory_exact'));
      expect(pbResult.estimationAudit?.memoryPriorityLevel, equals('User Memory'));

      // 2. No compiled-in personal template answers for everyone any more:
      // whey is priced locally from the food library, labelled as such.
      final wheyResult = await pipeline.estimateMeal('1 scoop whey');
      expect(wheyResult.source, isNot(equals('personal_template')));
      expect(wheyResult.source, isNot(equals('user_override')));
      expect(wheyResult.protein.mid, greaterThan(15));

      // 3. A person's own saved food is still theirs.
      await PersonalNutritionMemory.instance.saveOverride(
          rawInput: 'protein bar x', label: 'protein bar x', kcal: 210, protein: 20);
      final barResult = await pipeline.estimateMeal('protein bar x');
      expect(barResult.source, equals('personal_exact'));
      expect(barResult.calories.mid, closeTo(210, 0.5));
    });

    test('Low calorie food (e.g. 60 kcal) gets a quality score above the 50 kcal threshold', () {
      final score = NutritionResult.calculateLocalQualityScore(60.0, 5.0, 'low cal high protein snack');
      expect(score, greaterThan(0));
    });
  });

  group('Roti, chapati and egg are foods, not measures', () {
    // These once shrank to "tandoori", "bhurji" and "whites", which priced
    // the wrong food and showed "Tandoori, 1 roti" on the photo result.
    const cases = {
      '1 tandoori roti': (1.0, 'tandoori roti'),
      '2 missi roti': (2.0, 'missi roti'),
      'egg bhurji': (1.0, 'egg bhurji'),
      '4 egg whites': (4.0, 'egg whites'),
      '2 boiled eggs': (2.0, 'boiled eggs'),
      '3 roti': (3.0, 'roti'),
      '2 chapati': (2.0, 'chapati'),
    };
    cases.forEach((input, want) {
      test(input, () {
        final p = ItemParser.parse(input);
        expect(p, hasLength(1));
        expect(p.single.quantity, want.$1);
        expect(p.single.normalizedName, want.$2);
        expect(p.single.unit, 'serving');
      });
    });
  });
}
