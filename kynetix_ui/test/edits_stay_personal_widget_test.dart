import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/screens/add_meal_screen.dart';
import 'package:kynetix/services/ai_nutrition_service.dart';
import 'package:kynetix/services/meal_memory.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/nutrition_hydration_guard.dart';
import 'package:kynetix/services/personal_nutrition_memory.dart';
import 'package:kynetix/services/shared_food_service.dart';
import 'package:kynetix/services/user_nutrition_memory.dart';
import 'package:kynetix/services/curry_portion_learner.dart';
import 'package:kynetix/services/eating_pattern_service.dart';
import 'package:kynetix/services/food_role_classifier.dart';
import 'package:kynetix/data/indian_curry_table.dart' show CurryFamily;

import 'support/open_numbers.dart';

// What the edit screen saves. The person's numbers, edits included, go to
// their own food memory (theirs alone) and their day log. The global food
// list is filled on the server from logged meals and never changed by an
// edit; the screen's part is to mark an untouched offline guess so it never
// defines a food for everyone.

const _user = 'edits-stay-personal';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'cached_owner_user_id_v1': _user});
    NutritionHydrationGuard.instance.reset();
    NutritionHydrationGuard.instance.currentUserIdOverride = _user;
    NutritionHydrationGuard.instance.markComplete(_user);
    await UserNutritionMemory.instance.clearAll();
    await UserNutritionMemory.instance.init();
    await PersonalNutritionMemory.instance.clearAll();
    await PersonalNutritionMemory.instance.init();
    await MealMemory.instance.clearAll();
    await MealMemory.instance.init();
    dayLogStore.clear();
    SharedFoodService.instance.resetForTesting();
    await CurryPortionLearner.instance.initForUser(_user);
    EatingPatternService.instance.clearMemory();
    FoodSharingPreference.instance.enabled.value = true;
    // Kyno's estimate for a food the phone does not know.
    AiNutritionService.instance.mockEstimate = (raw, {context}) async => NutritionResult(
          canonicalMeal: raw,
          items: [
            NutritionItem(
              name: 'zqx crunch',
              quantity: 1,
              unit: 'serving',
              estimated: true,
              mode: EstimationMode.directQuantity,
              calories: const NutrientRange(min: 250, max: 250),
              protein: const NutrientRange(min: 10, max: 10),
              carbohydrates: const NutrientRange(min: 30, max: 30),
              fat: const NutrientRange(min: 10, max: 10),
              fiber: const NutrientRange(min: 2, max: 2),
            ),
          ],
          calories: const NutrientRange(min: 250, max: 250),
          protein: const NutrientRange(min: 10, max: 10),
          confidence: 0.9,
          warnings: const [],
          source: 'ai',
          createdAt: DateTime(2026, 12, 20),
        );
  });

  tearDown(() {
    FoodSharingPreference.instance.enabled.value = true;
    EatingPatternService.instance.clearMemory();
    AiNutritionService.instance.mockEstimate = null;
    SharedFoodService.instance.resetForTesting();
  });

  Future<void> frames(WidgetTester tester, [int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, String text) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // A fresh key each time: a second open must be a new screen, not the
    // one already logged from.
    await tester.pumpWidget(MaterialApp(
      key: UniqueKey(),
      home: AddMealScreen(section: MealSection.lunch, date: DateTime(2026, 12, 20), initialText: text),
    ));
    await frames(tester);
    await openNumbers(tester);
  }

  Finder field(String text) => find.byWidgetPredicate(
      (w) => w is TextField && w.controller != null && w.controller!.text == text);

  Future<void> logMeal(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Log meal'));
    await tester.tap(find.text('Log meal'));
    await frames(tester);
  }

  UserMealOverride saved(String name) =>
      UserNutritionMemory.instance.allOverrides.firstWhere((o) => o.canonicalMeal == name);

  List<NutritionItem> loggedItems() => [
        for (final e in logFor(DateTime(2026, 12, 20)).entriesFor(MealSection.lunch)) ...e.result.items,
      ];

  testWidgets('an edit is saved as the person\'s own numbers, in memory and the log', (tester) async {
    await open(tester, 'zqx crunch');
    expect(field('250'), findsOneWidget);
    await tester.enterText(field('250'), '400');
    // Protein (fat also reads 10.0; protein comes first).
    await tester.enterText(field('10.0').first, '25');
    await tester.pump();
    await logMeal(tester);

    final o = saved('zqx crunch');
    expect(o.caloriesPerUnit, 400);
    expect(o.proteinPerUnit, 25);
    final item = loggedItems().single;
    expect(item.calories.mid, 400);
    expect(item.offlineGuess, isFalse, reason: 'Kyno estimated it');
  });

  testWidgets('an untouched offline guess is logged marked; a fixed one is not', (tester) async {
    AiNutritionService.instance.mockEstimate = (raw, {context}) async => throw Exception('Kyno unreachable');
    await open(tester, 'zqx crunch');
    await logMeal(tester);
    expect(loggedItems().single.offlineGuess, isTrue);
    expect(loggedItems().single.share, isFalse, reason: 'a rough guess never defines a food');

    dayLogStore.clear();
    await open(tester, 'zqx crunch');
    // The offline guess for a food the phone does not know is 0 kcal (the
    // calorie field; protein and the rest read 0.0).
    await tester.enterText(field('0'), '321');
    await tester.pump();
    await logMeal(tester);
    final fixed = loggedItems().single;
    expect(fixed.calories.mid, 321);
    expect(fixed.offlineGuess, isFalse, reason: 'the person\'s own numbers');
    expect(fixed.share, isTrue, reason: 'numbers the person set are theirs to share');
  });

  testWidgets('a logged food is marked for the list, unless sharing is switched off', (tester) async {
    await open(tester, 'zqx crunch');
    await logMeal(tester);
    expect(loggedItems().single.share, isTrue);

    dayLogStore.clear();
    FoodSharingPreference.instance.enabled.value = false;
    await open(tester, 'zqx crunch');
    await logMeal(tester);
    expect(loggedItems().single.share, isFalse);
  });

  testWidgets('numbers resized to the person\'s eating style are never marked for the list', (tester) async {
    AiNutritionService.instance.mockEstimate = (raw, {context}) async => NutritionResult(
          canonicalMeal: raw,
          items: [
            NutritionItem(
              name: raw.trim(), quantity: 1, unit: 'serving', estimated: true,
              mode: EstimationMode.directQuantity,
              calories: const NutrientRange(min: 200, max: 200),
              protein: const NutrientRange(min: 4, max: 4),
              carbohydrates: const NutrientRange(min: 30, max: 30),
              fat: const NutrientRange(min: 7, max: 7),
              fiber: const NutrientRange(min: 1, max: 1),
            ),
          ],
          calories: const NutrientRange(min: 200, max: 200),
          protein: const NutrientRange(min: 4, max: 4),
          confidence: 0.9, warnings: const [], source: 'ai', createdAt: DateTime(2026, 12, 20),
        );
    // This person always eats about 60% of an add-on's usual serving.
    for (var i = 0; i < 4; i++) {
      EatingPatternService.instance.recordIngredientCorrection(
          correctedItemRole: FoodRole.addOn, mealHasPrimary: false, pipelineCalEstimate: 100, userCorrectedCal: 60);
    }
    expect(FoodRoleClassifier.classify('zqx jam'), FoodRole.addOn);
    await open(tester, 'zqx jam');
    expect(field('200'), findsNothing, reason: 'resized to this person\'s habit');
    await logMeal(tester);
    final item = loggedItems().single;
    expect(item.calories.mid, lessThan(200));
    expect(item.share, isFalse, reason: 'per unit these numbers are this person\'s alone');
  });

  testWidgets('changing only the amount is not an edit', (tester) async {
    AiNutritionService.instance.mockEstimate = (raw, {context}) async => NutritionResult(
          canonicalMeal: raw,
          items: [
            NutritionItem(
              name: 'zqx crunch', quantity: 1, unit: 'serving', estimated: true,
              mode: EstimationMode.directQuantity,
              calories: const NutrientRange(min: 250.4, max: 250.4),
              protein: const NutrientRange(min: 10.24, max: 10.24),
              carbohydrates: const NutrientRange(min: 30.26, max: 30.26),
              fat: const NutrientRange(min: 10.04, max: 10.04),
              fiber: const NutrientRange(min: 2.04, max: 2.04),
            ),
          ],
          calories: const NutrientRange(min: 250.4, max: 250.4),
          protein: const NutrientRange(min: 10.24, max: 10.24),
          confidence: 0.9, warnings: const [], source: 'ai', createdAt: DateTime(2026, 12, 20),
        );
    await open(tester, 'zqx crunch');
    await tester.enterText(field('zqx crunch').last, '3 zqx crunch');
    FocusManager.instance.primaryFocus?.unfocus();
    await frames(tester, 4);
    expect(field('751'), findsOneWidget, reason: '3 x 250.4');
    expect(find.text('Your numbers'), findsNothing);
    expect(find.text("Kyno's estimate"), findsOneWidget);
    await logMeal(tester);
    expect(loggedItems().single.share, isTrue);
  });

  testWidgets('deleting from the editor needs no confirmation: the day screen offers Undo', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final at = DateTime(2026, 12, 20, 13);
    final entry = MealEntry(
      rawInput: 'zqx crunch',
      result: NutritionResult.createCustom(canonicalMeal: 'zqx crunch', calories: 250, protein: 10, source: 'test'),
      addedAt: at, section: MealSection.lunch, dayOfWeek: at.weekday, parsedFoods: const [], finalSavedInput: 'zqx crunch');
    Object? popped;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<Object?>(MaterialPageRoute<Object?>(
                builder: (_) => AddMealScreen(section: MealSection.lunch, date: DateTime(2026, 12, 20), initialEntry: entry)));
          },
          child: const Text('edit'),
        ),
      ),
    ));
    await tester.tap(find.text('edit'));
    await frames(tester);
    await tester.tap(find.byTooltip('Delete meal'));
    await frames(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(popped, isA<DeleteSentinel>());
  });

  testWidgets('a curry changed into another food teaches the curry learner nothing', (tester) async {
    await open(tester, '2 roti with dal');
    final dalRow = find.byWidgetPredicate((w) =>
        w is TextField && w.controller != null && RegExp(r'^\d+(\.\d+)? g dal$').hasMatch(w.controller!.text));
    expect(dalRow, findsOneWidget);
    await tester.enterText(dalRow, '250 g paneer');
    FocusManager.instance.primaryFocus?.unfocus();
    await frames(tester, 6);
    await logMeal(tester);
    for (final f in CurryFamily.values) {
      expect(CurryPortionLearner.instance.samplesFor(f), 0, reason: f.name);
    }
  });

  testWidgets('Reset to estimate undoes every macro, not only calories', (tester) async {
    await open(tester, 'zqx crunch');
    await tester.enterText(field('250'), '400');
    // Protein (fat also reads 10.0; protein comes first).
    await tester.enterText(field('10.0').first, '25');
    await tester.enterText(field('30.0'), '1');
    await tester.pump();
    await tester.ensureVisible(find.text('Reset to estimate'));
    await tester.tap(find.text('Reset to estimate'));
    await tester.pump();
    expect(field('250'), findsOneWidget);
    expect(field('10.0'), findsNWidgets(2), reason: 'protein and fat');
    expect(field('30.0'), findsOneWidget);
    expect(field('400'), findsNothing);
  });

  testWidgets('a new amount keeps the estimate per unit right', (tester) async {
    await open(tester, 'zqx crunch');
    final rowText = field('zqx crunch').last;
    await tester.enterText(rowText, '2 zqx crunch');
    FocusManager.instance.primaryFocus?.unfocus();
    await frames(tester, 4);
    expect(field('500'), findsOneWidget, reason: 'twice the amount, twice the numbers');
    await logMeal(tester);

    final o = saved('zqx crunch');
    expect(o.caloriesPerUnit, 250);
    expect(o.proteinPerUnit, 10);
    expect(o.referenceQuantity, 2);
  });

  testWidgets('their own food comes back with their numbers, and an edit replaces them', (tester) async {
    await UserNutritionMemory.instance.saveOverride('zqx crunch', 400, 25);
    await open(tester, 'zqx crunch');
    expect(field('400'), findsOneWidget, reason: 'their own numbers come first');
    await tester.enterText(field('400'), '420');
    await tester.pump();
    await logMeal(tester);
    expect(saved('zqx crunch').caloriesPerUnit, 420);
  });

  testWidgets('a food from the global list is labelled, and logging it keeps a copy for the person', (tester) async {
    SharedFoodService.instance.seedForTesting('zqx pooled bar', [
      SharedFood(key: SharedFoodService.keyFor('zqx pooled bar'), unit: 'serving', kcal: 206, protein: 10, contributors: 3),
    ]);
    // Seeded answers are fresh: the screen's lookup never calls the server.
    SharedFoodService.instance.fetcherOverride = (keys) async => const [];
    await open(tester, 'zqx pooled bar');
    expect(field('206'), findsOneWidget);
    expect(find.text("Others' numbers"), findsOneWidget);
    await logMeal(tester);

    expect(saved('zqx pooled bar').caloriesPerUnit, 206);
    expect(loggedItems().single.offlineGuess, isFalse);
  });

  // Once the person changes a number it is no longer other people's: the
  // label must say so, and Reset brings the list's numbers and label back.
  testWidgets('an edited global-list food is labelled as the person\'s own, Reset restores the label', (tester) async {
    SharedFoodService.instance.seedForTesting('zqx pooled bar', [
      SharedFood(key: SharedFoodService.keyFor('zqx pooled bar'), unit: 'serving', kcal: 206, protein: 10, contributors: 1),
    ]);
    SharedFoodService.instance.fetcherOverride = (keys) async => const [];
    await open(tester, 'zqx pooled bar');
    expect(find.text("Others' numbers"), findsOneWidget);
    expect(find.text('Your numbers'), findsNothing);

    await tester.enterText(field('206'), '300');
    await tester.pump();
    expect(find.text("Others' numbers"), findsNothing);
    expect(find.text('Your numbers'), findsOneWidget);
    expect(find.bySemanticsLabel('Numbers you changed for this food'), findsOneWidget);

    await tester.ensureVisible(find.text('Reset to estimate'));
    await tester.tap(find.text('Reset to estimate'));
    await tester.pump();
    expect(field('206'), findsOneWidget);
    expect(find.text("Others' numbers"), findsOneWidget);
    expect(find.text('Your numbers'), findsNothing);
  });

  testWidgets('numbers from the person\'s own earlier log are labelled as theirs', (tester) async {
    final at = DateTime(2026, 12, 19, 9);
    final past = NutritionResult.createCustom(canonicalMeal: 'zqx memory bar', calories: 180, protein: 12, source: 'test');
    logFor(at).add(MealSection.breakfast, MealEntry(
      rawInput: 'zqx memory bar', result: past, addedAt: at, section: MealSection.breakfast,
      dayOfWeek: at.weekday, parsedFoods: const [], finalSavedInput: 'zqx memory bar'));
    await MealMemory.instance.store('zqx memory bar', past, finalSavedInput: 'zqx memory bar', canonicalMeal: 'zqx memory bar');
    await open(tester, 'zqx memory bar');
    expect(field('180'), findsOneWidget);
    expect(find.text("Kyno's estimate"), findsNothing);
    expect(find.text('Your numbers'), findsOneWidget);
    expect(find.bySemanticsLabel('Numbers from your earlier logs of this food'), findsOneWidget);
  });

  testWidgets('an edited estimate is labelled as the person\'s own', (tester) async {
    await open(tester, 'zqx crunch');
    expect(find.text("Kyno's estimate"), findsOneWidget);
    await tester.enterText(field('250'), '400');
    await tester.pump();
    expect(find.text("Kyno's estimate"), findsNothing);
    expect(find.text('Your numbers'), findsOneWidget);
  });
}
