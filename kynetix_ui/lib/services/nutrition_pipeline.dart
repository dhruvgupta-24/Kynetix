import '../data/micronutrient_library.dart';
import 'package:flutter/foundation.dart';
import '../models/nutrition_result.dart';
import '../services/meal_memory.dart';
import '../services/personal_nutrition_memory.dart';
import '../services/user_nutrition_memory.dart';
import '../services/global_food_service.dart';
import '../services/ai_nutrition_service.dart';
import '../services/meal_classifier.dart';
import '../services/nutrition_guardrails.dart';
import '../services/mock_estimation_service.dart'
  show
    analyzeLocalEstimation,
    LocalEstimationAnalysis,
    NutrientRange;
import '../services/item_parser.dart';
import '../services/food_link_service.dart';
import '../services/unit_normalizer.dart';
import '../services/food_role_classifier.dart';
import '../services/eating_pattern_service.dart';
import '../services/cloud_sync_service.dart';
import '../data/indian_curry_table.dart';
import 'accompaniment_portion_resolver.dart';
import 'user_curry_density.dart';
import 'curry_portion_learner.dart';
import 'shared_food_service.dart';
import '../models/user_profile.dart';
import 'profile_service.dart';

export '../services/mock_estimation_service.dart' show NutrientRange;

// Logging in this file is debug-only: release builds skip the console I/O.
void _debugLog(String? message, {int? wrapWidth}) {
  if (kDebugMode) debugPrint(message, wrapWidth: wrapWidth);
}


// ─── Nutrition Pipeline ───────────────────────────────────────────────────────
//
// Priority order (highest → lowest):
//
//  1. PersonalNutritionMemory.lookupExact()
//     Exact personal food defaults, meal templates, milk interpolation.
//     These are user-specific, validated values. Confidence ~0.97.
//     Skip AI entirely when matched.
//
//  2. PersonalNutritionMemory.lookupTemplate()
//     Keyword-based partial match against personal templates.
//     Only fires when ALL keywords present — conservative by design.
//
//  3. MealMemory.lookupExactKnownFood()
//     App-wide exact known foods (whey, tofu, bread) stored in MealMemory.
//     Kept for backward compatibility with previously saved known foods.
//
//  4. MealMemory.lookupRecurring()
//     Previously AI-estimated meals that were confirmed / cached.
//
//  5. Curated knowledge: the Indian curry table, global defaults, the
//     food library.
//
//  6. The global food list (SharedFoodService)
//     Numbers for exactly this single food as the first person to log it
//     logged them (an edit never changes a food on the list). No
//     identities, and macros only: suggestions never come from other
//     people.
//
//  7. AI estimation (OpenRouter / DeepSeek)
//     Full AI call. Result is guardrail-corrected then cached.
//
//  8. Local fallback
//     Mock engine + guardrails when AI is unavailable.

class NutritionPipeline {
  NutritionPipeline._();
  static final NutritionPipeline instance = NutritionPipeline._();

  static const _minOverallLocalConfidence = 0.93;
  static const _minCoverageConfidence = 0.90;
  static const _minMatchConfidence = 0.88;

  /// Estimates a typed meal.
  ///
  /// A photo log passes the foods Kyno saw as [preParsed] (so the parser
  /// never re-splits a name like "bread and butter") and Kyno's own numbers
  /// for each as [photoEstimates], keyed by lowercase food name. Every food
  /// still goes through the same lookups as a typed meal first (the
  /// person's saved numbers, the curry table, the food library), so a photo
  /// and a typed "2 roti, 1 katori dal" log the same numbers. Kyno's photo
  /// numbers are used only for foods the app does not know, in place of a
  /// second AI call.
  Future<NutritionResult> estimateMeal(
    String rawInput, {
    List<ParsedFoodItem>? preParsed,
    Map<String, NutritionItem>? photoEstimates,
  }) async {
    final trimmed = rawInput.trim();
    final classification = MealClassifier.instance.classify(trimmed);

    _debugLog('\n══════════════════════════════════════');
    _debugLog('[Pipeline] estimateMeal: "$trimmed"');
    _debugLog('[Pipeline] classification: ${classification.category.name} '
               '(${classification.reason})');

    if (trimmed.isEmpty && (preParsed == null || preParsed.isEmpty)) return _empty();

    // ── 0. LINKED SCANNED FOOD ───────────────────────────────────────────────
    // A name the person linked to a scanned pack (its own name or an older
    // one) logs the pack's label numbers, exactly like the scanner does.
    final linked = preParsed == null ? FoodLinkService.instance.resolveMeal(trimmed) : null;
    if (linked != null) {
      _debugLog('[Pipeline] ✅ Linked scanned food: ${linked.canonicalMeal}');
      return linked;
    }

    // ── 1. SPLIT & PARSE INTO ATOMIC ITEMS ─────────────────────────────────
    final parsedItems = preParsed ?? ItemParser.parse(trimmed);
    _debugLog('[Pipeline] Extracted ${parsedItems.length} items:');
    for (final p in parsedItems) {
      _debugLog('  -> ${p.normalizedName} (qty: ${p.quantity}, unit: ${p.unit})');
    }

    var finalItems = <NutritionItem>[];
    double sumCalMin = 0, sumCalMax = 0;
    double sumProMin = 0, sumProMax = 0;
    final allWarnings = <String>[];
    bool aiUsed = false;
    bool localHybridUsed = false;
    
    final needsEstimation = <ParsedFoodItem>[];
    // Foods nobody on this phone knows: asked of the shared pool (one call
    // for the whole meal) before AI.
    final needsShared = <ParsedFoodItem>[];

    final matchesUsed = <String>[];
    final priorityLevels = <String>{};
    final uncertaintyFactors = <String>[];

    // Names whose values the person set themselves (their override, their
    // saved food, a scanned pack): the portion resolver leaves these alone.
    final pinned = <String>{};
    // Curries the person saved their own recipe for: their macros per gram,
    // sized by this meal's roti and rice like any other curry.
    final userDishes = <String, CurryDish>{};
    final userExact = <String>{};

    // Foods priced after the lookup loop (shared numbers, AI) go back to the
    // place they were typed, so the rows read in the order of the meal.
    final typedIndex = Map<ParsedFoodItem, int>.identity();
    final laterItems = <int, NutritionItem>{};

    // ── 2. ITEM-LEVEL MEMORY LOOKUP ─────────────────────────────────────────
    for (var pi = 0; pi < parsedItems.length; pi++) {
      final parsed = parsedItems[pi];
      // Normalize quantity and unit to base units (g, ml, or count).
      // This ensures 0.15 kg == 150 g when matching saved memories.
      final normParsed = _normalizeParsed(parsed);
      final name = normParsed.normalizedName;
      final itemStr = _constructItemString(normParsed);

      _debugLog('[Pipeline] --- Lookup for item: "$itemStr" (normalized: "$name") ---');

      // ── LINKED SCANNED FOOD ─────────────────────────────────────────────────
      final linkedItem = FoodLinkService.instance
          .resolveItem(name, normParsed.quantity, normParsed.unit);
      if (linkedItem != null) {
        finalItems.add(linkedItem);
        pinned.add(linkedItem.name.toLowerCase().trim());
        matchesUsed.add('linked_barcode: $name');
        priorityLevels.add('Branded Food');
        continue;
      }

      // ── USER OVERRIDE ───────────────────────────────────────────────────────────
      // Source: stores PER-UNIT-1 values. MUST scale by normParsed.quantity.
      // Hard blocks AI when matched. Unit-category guard applied.
      _debugLog('[Pipeline]   [1/5] Checking UserNutritionMemory...');
      // A curry with the person's own numbers: keep their recipe, but let the
      // resolver size the amount by the carbs and eater type (a saved dal
      // must not log the same grams with 2 roti as with 2 roti and rice).
      final userDish = UserCurryDensity.dishFor(name);
      if (userDish != null) {
        finalItems.add(_userCurryItem(normParsed, name, userDish, userExact));
        userDishes[name.toLowerCase().trim()] = userDish;
        matchesUsed.add('user_override: $name');
        priorityLevels.add('User Memory');
        continue;
      }
      final userOverride = UserNutritionMemory.instance.lookup(name);
      if (userOverride != null) {
        final storedUnit = UserNutritionMemory.instance.storedUnit(name);
        if (storedUnit != null &&
            !UnitNormalizer.sameCategory(storedUnit, normParsed.unit)) {
          _debugLog('[Pipeline]     ⚠️  unit mismatch: stored=$storedUnit input=${normParsed.unit}, skipping UserNutritionMemory');
        } else {
          final candidate = _itemFromPerUnitMemory(normParsed, userOverride);
          if (_isSane(candidate, name)) {
            _debugLog('[Pipeline]     ✅ Match in UserNutritionMemory: ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
            finalItems.add(candidate);
            pinned.add(candidate.name.toLowerCase().trim());
            matchesUsed.add('user_override: $name');
            priorityLevels.add('User Memory');
            continue;
          } else {
            _debugLog('[Pipeline]     🚨 Matched but insane values, skipping UserNutritionMemory');
          }
        }
      } else {
        _debugLog('[Pipeline]     No match in UserNutritionMemory');
      }

      // ── PERSONAL EXACT / TEMPLATE ──────────────────────────────────────────────
      _debugLog('[Pipeline]   [2/5] Checking PersonalNutritionMemory...');
      final personalExact = PersonalNutritionMemory.instance.lookupExact(itemStr);
      if (personalExact != null) {
        final candidate = _itemFromPortionMemory(normParsed, personalExact);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in PersonalNutritionMemory (exact): ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          finalItems.add(candidate);
          pinned.add(candidate.name.toLowerCase().trim());
          matchesUsed.add('personal_exact: $itemStr');
          matchesUsed.add('$ownMatchPrefix${candidate.name}');
          priorityLevels.add('Saved Meal');
          continue;
        }
      }
      final personalTemplate = PersonalNutritionMemory.instance.lookupTemplate(itemStr);
      if (personalTemplate != null) {
        final candidate = _itemFromPortionMemory(normParsed, personalTemplate);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in PersonalNutritionMemory (template): ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          finalItems.add(candidate);
          pinned.add(candidate.name.toLowerCase().trim());
          matchesUsed.add('personal_template: $itemStr');
          matchesUsed.add('$ownMatchPrefix${candidate.name}');
          priorityLevels.add('Saved Meal');
          continue;
        }
      }
      _debugLog('[Pipeline]     No match in PersonalNutritionMemory');

      // ── EXACT KNOWN FOOD / RECURRING MEMORY ──────────────────────────────────────
      _debugLog('[Pipeline]   [3/5] Checking MealMemory (known/recurring)...');
      final exactKnown = MealMemory.instance.lookupExactKnownFood(itemStr);
      if (exactKnown != null) {
        final candidate = _itemFromPortionMemory(normParsed, exactKnown);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in MealMemory (exact known): ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          finalItems.add(candidate);
          matchesUsed.add('exact_known: $itemStr');
          final isBoot = MealMemory.instance.allKnownFoods.containsKey(name) &&
                         !UserNutritionMemory.instance.allOverrides.any((o) => o.canonicalMeal == name);
          priorityLevels.add(isBoot ? 'Branded Food' : 'User Memory');
          if (!isBoot) matchesUsed.add('$ownMatchPrefix${candidate.name}');
          continue;
        }
      }
      final cached = MealMemory.instance.lookupRecurring(itemStr);
      if (cached != null) {
        final candidate = _itemFromPortionMemory(normParsed, cached);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in MealMemory (recurring cache): ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          finalItems.add(candidate);
          matchesUsed.add('recurring_memory: $itemStr');
          matchesUsed.add('$ownMatchPrefix${candidate.name}');
          priorityLevels.add('User Memory');
          continue;
        }
      }
      _debugLog('[Pipeline]     No match in MealMemory');

      // ── INDIAN CURRY TABLE ──────────────────────────────────────────────────────
      // Dal, sabzi, chole, paneer and meat gravies: cited per 100 g values. The
      // portion resolver below sizes them by the roti and rice in the meal.
      final curry = IndianCurryTable.match(name);
      if (curry != null) {
        finalItems.add(_curryPlaceholder(normParsed, curry));
        matchesUsed.add('curry_table: $name');
        priorityLevels.add('Food Library');
        continue;
      }

      // ── GLOBAL FOOD DEFAULTS (KYNETIX CURATED) ──────────────────────────────────
      _debugLog('[Pipeline]   Checking GlobalFoodService...');
      final globalResult = GlobalFoodService.instance.lookup(name, quantity: normParsed.quantity);
      if (globalResult != null) {
        final candidate = _pullBestItem(globalResult, normParsed);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in GlobalFoodService: ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          finalItems.add(candidate.withScalar(1.0));
          matchesUsed.add('global_default: $name');
          priorityLevels.add('Global Default');
          continue;
        }
      }
      _debugLog('[Pipeline]     No match in GlobalFoodService');

      // ── FOOD LIBRARY (LOCAL DATABASE) ───────────────────────────────────────────
      _debugLog('[Pipeline]   [4/5] Checking Food Library (local database)...');
      final localAnalysis = analyzeLocalEstimation(itemStr);
      if (localAnalysis.coverageConfidence >= 0.9 && localAnalysis.estimation.items.isNotEmpty) {
        final localResult = NutritionResult.fromEstimationResult(localAnalysis.estimation, itemStr)
            .copyWith(source: 'local_hybrid');
        final candidate = _pullBestItem(localResult, normParsed);
        if (_isSane(candidate, name)) {
          _debugLog('[Pipeline]     ✅ Match in Food Library: ${candidate.calories.mid.toStringAsFixed(1)} kcal, ${candidate.protein.mid.toStringAsFixed(1)}g protein, AI BLOCKED');
          // Important: mark it true so portion anchor pass doesn't scale it!
          finalItems.add(candidate.withScalar(1.0));
          matchesUsed.add('food_library: $name');
          priorityLevels.add('Branded Food');
          continue;
        }
      }
      _debugLog('[Pipeline]     No match in Food Library');

      // ── AI ESTIMATE ESCALATION GATED ─────────────────────────────────────────────
      _debugLog('[Pipeline]   [5/5] All memory and database lookups failed for "$name". Trying shared food numbers, then AI.');
      typedIndex[normParsed] = pi;
      needsShared.add(normParsed);
    }

    // ── THE GLOBAL FOOD LIST ─────────────────────────────────────────────────
    // Foods other people logged first (numbers per unit, on the server).
    // Only macros: the person's suggestions stay their own.
    if (needsShared.isNotEmpty) {
      await SharedFoodService.instance.prefetch(needsShared.map((p) => p.normalizedName));
      for (final p in needsShared) {
        final item = _sharedItem(p, userDishes);
        if (item != null) {
          _debugLog('[Pipeline] ✅ Shared food numbers for "${p.normalizedName}": ${item.calories.mid.toStringAsFixed(1)} kcal, AI BLOCKED');
          laterItems[typedIndex[p]!] = item;
          matchesUsed.add('$sharedMatchPrefix${p.normalizedName}');
          priorityLevels.add('Shared Food');
        } else {
          needsEstimation.add(p);
        }
      }
    }

    // ── 3. AI / MOCK ESTIMATION PER ATOMIC ITEM ──────────────────────────────
    for (final parsed in needsEstimation) {
      // Re-stitch item specific string for the estimator engine. 
      // It relies on qty + unit + name context. e.g "1 scoop whey"
      final itemStr = _constructItemString(parsed);
      _debugLog('[Pipeline] Estimating unknown atomic item: "$itemStr"');

      final localAnalysis = analyzeLocalEstimation(itemStr);
      final complexity = _assessComplexity(itemStr, localAnalysis);
      final localGate = _buildGate(localAnalysis, complexity);

      final fromPhoto = localGate.shouldFinalizeLocal
          ? null
          : _photoEstimateFor(parsed, photoEstimates);
      if (fromPhoto != null) {
        // Kyno already saw this food on the plate: no second AI call.
        _debugLog('[Pipeline] 📷 Photo estimate for "$itemStr"');
        laterItems[typedIndex[parsed]!] = fromPhoto;
        aiUsed = true;
        matchesUsed.add('photo_estimate: $itemStr');
        priorityLevels.add('AI Estimate');
        uncertaintyFactors.add('estimated from a photo');
      } else if (localGate.shouldFinalizeLocal) {
        _debugLog('[Pipeline] ✅ LOCAL FINALIZED for "$itemStr"');
        final localResult = _finalizeLocal(itemStr, localAnalysis, classification: classification, fallbackReason: 'Local passed');
        final item = _pullBestItem(localResult, parsed);
        laterItems[typedIndex[parsed]!] = item;
        localHybridUsed = true;
        matchesUsed.add('local_fallback: $itemStr');
        priorityLevels.add('AI Estimate');
        uncertaintyFactors.add('local fallback');
      } else {
        if (AiNutritionService.instance.isConfigured) {
          _debugLog('[Pipeline] 🚀 calling AI for item: "$itemStr"...');
          try {
            final raw = await AiNutritionService.instance.estimateWithContext(
              itemStr,
              context: AiEscalationContext(
                localInterpretation: _localInterpretation(localAnalysis),
                localMatchConfidence: localGate.matchConfidence,
                localCoverageConfidence: localGate.coverageConfidence,
                overallLocalConfidence: localGate.overallConfidence,
                flags: complexity.flags,
                mealContext: parsedItems.length > 1 ? trimmed : null,
              ),
            );
            final aiResult = NutritionGuardrails.apply(raw, itemStr, classification: classification).normalizedUncertainty();
            // Kyno saw the whole meal and the eater type, so its amount is
            // already sized to the roti and rice: the eater-type pass must
            // not shrink it a second time.
            final pulled = _pullBestItem(_onlyAskedItem(aiResult, parsed, parsedItems), parsed);
            final item = parsedItems.length > 1 ? pulled.withScalar(1.0) : pulled;
            laterItems[typedIndex[parsed]!] = item;
            aiUsed = true;
            matchesUsed.add('ai_estimate: $itemStr');
            priorityLevels.add('AI Estimate');
            if (classification.category != MealDensityCategory.light) {
              uncertaintyFactors.add('mixed meal components');
            }
          } catch (e) {
            _debugLog('[Pipeline] ❌ AI failed for item "$itemStr": $e');
            final localResult = _finalizeLocal(itemStr, localAnalysis, classification: classification, fallbackReason: 'AI escalation required; AI failed for item');
            // Kyno could not be reached: a rough guess, kept off the global
            // food list unless the person changes it.
            final item = _pullBestItem(localResult, parsed).markedOfflineGuess();
            laterItems[typedIndex[parsed]!] = item;
            localHybridUsed = true;
            matchesUsed.add('local_fallback: $itemStr');
            priorityLevels.add('AI Estimate');
            uncertaintyFactors.add('local fallback (AI failed)');
          }
        } else {
          final localResult = _finalizeLocal(itemStr, localAnalysis, classification: classification, fallbackReason: 'AI escalation required; No AI key');
          final item = _pullBestItem(localResult, parsed).markedOfflineGuess();
          laterItems[typedIndex[parsed]!] = item;
          localHybridUsed = true;
          matchesUsed.add('local_fallback: $itemStr');
          priorityLevels.add('AI Estimate');
          uncertaintyFactors.add('local fallback (AI unavailable)');
        }
      }
    }

    // Size dal / sabzi / chole by the roti and rice they were eaten with, then
    // apply eating pattern scalars and Portion Anchor meal-level adjustments.
    // Every typed food gave exactly one row: those priced in the loop are in
    // order already; slot the later ones back where they were typed.
    if (laterItems.isNotEmpty) {
      final inLoop = finalItems;
      var next = 0;
      finalItems = [
        for (var i = 0; i < parsedItems.length; i++)
          if (laterItems[i] case final later?) later
          else if (next < inLoop.length) inLoop[next++],
        // Defensive: anything left over keeps its place at the end.
        ...inLoop.skip(next),
      ];
    }

    finalItems = AccompanimentPortionResolver.resolve(
      finalItems,
      anchor: ProfileService.instance.activePortionAnchor,
      pinned: pinned,
      userDishes: userDishes,
      userExact: userExact,
      familyScale: CurryPortionLearner.instance.scales,
    );
    // Foods the eating-style pass resized to this person's habits: their
    // numbers per unit are personal, so they never define a shared food.
    final beforeStyle = finalItems;
    finalItems = _applyMealLevelPortionAnchorPass(finalItems);
    for (var i = 0; i < finalItems.length && i < beforeStyle.length; i++) {
      if ((finalItems[i].calories.mid - beforeStyle[i].calories.mid).abs() > 0.5) {
        matchesUsed.add('$styledMatchPrefix${finalItems[i].name}');
      }
    }
    finalItems = _withMicros(finalItems);

    // ── 4. AGGREGATION ───────────────────────────────────────────────────────
    double? carbMin, carbMax, fatMin, fatMax, fibMin, fibMax, sugMin, sugMax, satMin, satMax, sodMin, sodMax;
    for (final item in finalItems) {
      sumCalMin += item.calories.min;
      sumCalMax += item.calories.max;
      sumProMin += item.protein.min;
      sumProMax += item.protein.max;

      if (item.carbohydrates != null) {
        carbMin = (carbMin ?? 0) + item.carbohydrates!.min;
        carbMax = (carbMax ?? 0) + item.carbohydrates!.max;
      }
      if (item.fat != null) {
        fatMin = (fatMin ?? 0) + item.fat!.min;
        fatMax = (fatMax ?? 0) + item.fat!.max;
      }
      if (item.fiber != null) {
        fibMin = (fibMin ?? 0) + item.fiber!.min;
        fibMax = (fibMax ?? 0) + item.fiber!.max;
      }
      if (item.sugar != null) {
        sugMin = (sugMin ?? 0) + item.sugar!.min;
        sugMax = (sugMax ?? 0) + item.sugar!.max;
      }
      if (item.saturatedFat != null) {
        satMin = (satMin ?? 0) + item.saturatedFat!.min;
        satMax = (satMax ?? 0) + item.saturatedFat!.max;
      }
      if (item.sodium != null) {
        sodMin = (sodMin ?? 0) + item.sodium!.min;
        sodMax = (sodMax ?? 0) + item.sodium!.max;
      }
    }

    // Numbers from the food library, curry table or global defaults are not
    // the person's own: only a match in their memory is 'user_override'.
    String source = 'local_library';
    if (aiUsed) {
      source = 'ai';
    } else if (localHybridUsed) {
      source = 'local_hybrid';
    } else if (matchesUsed.isNotEmpty) {
      if (matchesUsed.any((m) => m.startsWith('personal_exact:'))) {
        source = 'personal_exact';
      } else if (matchesUsed.any((m) => m.startsWith('personal_template:'))) {
        source = 'personal_template';
      } else if (matchesUsed.any((m) => m.startsWith('exact_known:'))) {
        source = 'memory_exact';
      } else if (matchesUsed.any((m) => m.startsWith('recurring_memory:'))) {
        source = 'cache';
      } else if (matchesUsed.any((m) => m.startsWith('user_override:') || m.startsWith('linked_barcode:'))) {
        // Their corrected numbers, or a pack they scanned and linked.
        source = 'user_override';
      } else if (matchesUsed.any((m) => m.startsWith(sharedMatchPrefix))) {
        // Numbers other people saved for these foods.
        source = 'shared';
      }
    }

    final midCal = (sumCalMin + sumCalMax) / 2;
    final midPro = (sumProMin + sumProMax) / 2;
    final quality = NutritionResult.assessItems(
      midCal,
      midPro,
      trimmed,
      finalItems,
      fat: fatMin != null && fatMax != null ? (fatMin + fatMax) / 2 : null,
      fiber: fibMin != null && fibMax != null ? (fibMin + fibMax) / 2 : null,
    );

    // Record meal context for pattern learning and sync to cloud
    EatingPatternService.instance.recordMealContext(
        FoodRoleClassifier.classifyAll(parsedItems));
    // Fire-and-forget: upload new contexts to Supabase so they survive device wipes
    CloudSyncService.instance.syncMealContextsBackground().ignore();
    CloudSyncService.instance.syncEatingPatternsBackground().ignore();

    String memoryPriorityLevel = 'AI Estimate';
    if (priorityLevels.contains('User Memory')) {
      memoryPriorityLevel = 'User Memory';
    } else if (priorityLevels.contains('Saved Meal')) {
      memoryPriorityLevel = 'Saved Meal';
    } else if (priorityLevels.contains('Branded Food')) {
      memoryPriorityLevel = 'Branded Food';
    } else if (priorityLevels.contains('Shared Food')) {
      memoryPriorityLevel = 'Shared Food';
    }

    final audit = EstimationAudit(
      memoryMatchUsed: matchesUsed.isNotEmpty ? matchesUsed.join('; ') : 'none, AI fallback',
      portionAssumption: ProfileService.instance.currentUserProfile?.portionAnchor?.toString() ?? 'PortionAnchor.balanced',
      environmentAssumption: 'behavior-based (default)',
      finalChoiceReason: aiUsed ? 'AI estimation successful' : (localHybridUsed ? 'local pipeline fallback' : 'memory exact match'),
      uncertaintyFactors: uncertaintyFactors,
      pipelineConfidence: aiUsed ? 0.95 : 0.90,
      memoryPriorityLevel: memoryPriorityLevel,
    );

    return NutritionResult(
      canonicalMeal: trimmed,
      items: finalItems,
      calories: NutrientRange(min: sumCalMin, max: sumCalMax),
      protein: NutrientRange(min: sumProMin, max: sumProMax),
      confidence: aiUsed ? 0.95 : 0.90, // simplify for aggregate
      warnings: allWarnings,
      source: source,
      createdAt: DateTime.now(),
      carbohydrates: carbMin != null ? NutrientRange(min: carbMin, max: carbMax!) : null,
      fat: fatMin != null ? NutrientRange(min: fatMin, max: fatMax!) : null,
      fiber: fibMin != null ? NutrientRange(min: fibMin, max: fibMax!) : null,
      sugar: sugMin != null ? NutrientRange(min: sugMin, max: sugMax!) : null,
      saturatedFat: satMin != null ? NutrientRange(min: satMin, max: satMax!) : null,
      sodium: sodMin != null ? NutrientRange(min: sodMin, max: sodMax!) : null,
      mealQualityScore: quality.score,
      mealQualityExplanation: quality.explanation,
      mealQualityPositive: quality.positive,
      mealQualityImprovement: quality.improvement,
      estimationAudit: audit,
    );
  }

  /// Kyno's photo numbers for [parsed], sized to the amount in [parsed]
  /// when it differs (same unit only), or null when the photo had no entry
  /// for this food. Marked as already portion-adjusted: the plate showed
  /// what was eaten, so the eating-style pass must not shrink it again.
  NutritionItem? _photoEstimateFor(ParsedFoodItem parsed, Map<String, NutritionItem>? estimates) {
    if (estimates == null || estimates.isEmpty) return null;
    final hit = estimates[parsed.normalizedName.toLowerCase().trim()];
    if (hit == null) return null;
    double scale = 1.0;
    if (hit.unit == parsed.unit && hit.quantity > 0 && parsed.quantity > 0 &&
        (hit.quantity - parsed.quantity).abs() > 1e-6) {
      scale = parsed.quantity / hit.quantity;
    }
    final sized = hit.withScalar(scale);
    return NutritionItem(
      name: parsed.normalizedName,
      quantity: parsed.quantity,
      unit: parsed.unit,
      estimated: true,
      mode: EstimationMode.directQuantity,
      calories: sized.calories,
      protein: sized.protein,
      carbohydrates: sized.carbohydrates,
      fat: sized.fat,
      fiber: sized.fiber,
      sugar: sized.sugar,
      saturatedFat: sized.saturatedFat,
      sodium: sized.sodium,
      eatingPatternScalarApplied: true,
      micros: sized.micros,
    );
  }

  // ── Normalization helper ───────────────────────────────────────────────────

  /// Returns a copy of [parsed] with quantity and unit normalized to base
  /// SI units (g or ml).  Non-metric units (scoop, serving, etc.) pass through
  /// unchanged.  The normalizedName is also cleaned through FoodNameNormalizer.
  ParsedFoodItem _normalizeParsed(ParsedFoodItem parsed) {
    final normQty  = UnitNormalizer.normalizeQuantity(parsed.quantity, parsed.unit);
    final normUnit = UnitNormalizer.normalizeUnit(parsed.unit);
    final normName = FoodNameNormalizer.normalize(parsed.normalizedName);
    if (normQty == parsed.quantity && normUnit == parsed.unit && normName == parsed.normalizedName) {
      return parsed; // already canonical, avoid allocation
    }
    return ParsedFoodItem(
      rawChunk:       parsed.rawChunk,
      normalizedName: normName,
      quantity:       normQty,
      unit:           normUnit,
    );
  }

  String _constructItemString(ParsedFoodItem parsed) {
    if (parsed.quantity == 1.0 && parsed.unit == 'serving') return parsed.normalizedName;
    if (parsed.quantity == 1.0) return '${parsed.unit} ${parsed.normalizedName}'.trim();
    String formattedQty = parsed.quantity == parsed.quantity.toInt() ? '${parsed.quantity.toInt()}' : '${parsed.quantity}';
    return '$formattedQty ${parsed.unit} ${parsed.normalizedName}'.trim();
  }

  // ── Memory helpers ───────────────────────────────────────────────────

  /// FOR USER OVERRIDE MEMORY ONLY.
  /// Memory stores PER-UNIT-1 values (e.g. 2 kcal per gram).
  /// Result is scaled by normParsed.quantity to get total for this portion.
  /// e.g. 2 kcal/g × 150 g = 300 kcal.
  NutritionItem _itemFromPerUnitMemory(
      ParsedFoodItem parsed, NutritionResult mem) {
    final scale = parsed.quantity.clamp(0.0, double.infinity);
    if (scale == 0) {
      // Guard: avoid zero-scale resulting in 0 kcal misleadingly.
      return _itemFromPortionMemory(parsed, mem);
    }
    
    final calVal = mem.calories.min * scale;
    final proVal = mem.protein.min * scale;
    final fallbackCarbs = NutritionResult.estimateCarbsLocally(calVal, proVal, parsed.normalizedName);
    final fallbackFat = NutritionResult.estimateFatLocally(calVal, proVal, parsed.normalizedName);
    final fallbackFiber = NutritionResult.estimateFiberLocally(calVal, parsed.normalizedName);

    return NutritionItem(
      name:      parsed.normalizedName,
      quantity:  parsed.quantity,
      unit:      parsed.unit,
      estimated: true,
      mode: mem.items.isNotEmpty
          ? mem.items.first.mode
          : EstimationMode.packagedKnown,
      calories: NutrientRange(
          min: mem.calories.min * scale, max: mem.calories.max * scale),
      protein: NutrientRange(
          min: mem.protein.min * scale, max: mem.protein.max * scale),
      carbohydrates: mem.carbohydrates != null
          ? NutrientRange(min: mem.carbohydrates!.min * scale, max: mem.carbohydrates!.max * scale)
          : fallbackCarbs,
      fat: mem.fat != null
          ? NutrientRange(min: mem.fat!.min * scale, max: mem.fat!.max * scale)
          : fallbackFat,
      fiber: mem.fiber != null
          ? NutrientRange(min: mem.fiber!.min * scale, max: mem.fiber!.max * scale)
          : fallbackFiber,
      sugar: mem.sugar != null
          ? NutrientRange(min: mem.sugar!.min * scale, max: mem.sugar!.max * scale)
          : null,
      saturatedFat: mem.saturatedFat != null
          ? NutrientRange(min: mem.saturatedFat!.min * scale, max: mem.saturatedFat!.max * scale)
          : null,
      sodium: mem.sodium != null
          ? NutrientRange(min: mem.sodium!.min * scale, max: mem.sodium!.max * scale)
          : null,
      eatingPatternScalarApplied: true,
    );
  }

  /// FOR PersonalNutritionMemory, MealMemory.lookupExactKnownFood,
  /// and MealMemory.lookupRecurring.
  /// These sources return TOTAL calories for the full queried portion
  /// (they already include quantity in their stored value).
  /// MUST NOT scale by quantity — use the result directly.
  NutritionItem _itemFromPortionMemory(
      ParsedFoodItem parsed, NutritionResult mem) {
    // Sum items if present, otherwise use top-level totals.
    double cMin = 0, cMax = 0, pMin = 0, pMax = 0;
    double? carbMin, carbMax, fatMin, fatMax, fibMin, fibMax, sugMin, sugMax, satMin, satMax, sodMin, sodMax;

    if (mem.items.isNotEmpty) {
      for (final i in mem.items) {
        cMin += i.calories.min; cMax += i.calories.max;
        pMin += i.protein.min;  pMax += i.protein.max;
        if (i.carbohydrates != null) {
          carbMin = (carbMin ?? 0) + i.carbohydrates!.min;
          carbMax = (carbMax ?? 0) + i.carbohydrates!.max;
        }
        if (i.fat != null) {
          fatMin = (fatMin ?? 0) + i.fat!.min;
          fatMax = (fatMax ?? 0) + i.fat!.max;
        }
        if (i.fiber != null) {
          fibMin = (fibMin ?? 0) + i.fiber!.min;
          fibMax = (fibMax ?? 0) + i.fiber!.max;
        }
        if (i.sugar != null) {
          sugMin = (sugMin ?? 0) + i.sugar!.min;
          sugMax = (sugMax ?? 0) + i.sugar!.max;
        }
        if (i.saturatedFat != null) {
          satMin = (satMin ?? 0) + i.saturatedFat!.min;
          satMax = (satMax ?? 0) + i.saturatedFat!.max;
        }
        if (i.sodium != null) {
          sodMin = (sodMin ?? 0) + i.sodium!.min;
          sodMax = (sodMax ?? 0) + i.sodium!.max;
        }
      }
    } else {
      cMin = mem.calories.min; cMax = mem.calories.max;
      pMin = mem.protein.min;  pMax = mem.protein.max;
      if (mem.carbohydrates != null) {
        carbMin = mem.carbohydrates!.min;
        carbMax = mem.carbohydrates!.max;
      }
      if (mem.fat != null) {
        fatMin = mem.fat!.min;
        fatMax = mem.fat!.max;
      }
      if (mem.fiber != null) {
        fibMin = mem.fiber!.min;
        fibMax = mem.fiber!.max;
      }
      if (mem.sugar != null) {
        sugMin = mem.sugar!.min;
        sugMax = mem.sugar!.max;
      }
      if (mem.saturatedFat != null) {
        satMin = mem.saturatedFat!.min;
        satMax = mem.saturatedFat!.max;
      }
      if (mem.sodium != null) {
        sodMin = mem.sodium!.min;
        sodMax = mem.sodium!.max;
      }
    }

    final midCal = (cMin + cMax) / 2;
    final midPro = (pMin + pMax) / 2;
    final fallbackCarbs = NutritionResult.estimateCarbsLocally(midCal, midPro, parsed.normalizedName);
    final fallbackFat = NutritionResult.estimateFatLocally(midCal, midPro, parsed.normalizedName);
    final fallbackFiber = NutritionResult.estimateFiberLocally(midCal, parsed.normalizedName);

    return NutritionItem(
      name:      parsed.normalizedName,
      quantity:  parsed.quantity,
      unit:      parsed.unit,
      estimated: true,
      mode: mem.items.isNotEmpty
          ? mem.items.first.mode
          : EstimationMode.directQuantity,
      calories: NutrientRange(min: cMin, max: cMax),
      protein:  NutrientRange(min: pMin, max: pMax),
      carbohydrates: carbMin != null ? NutrientRange(min: carbMin, max: carbMax!) : fallbackCarbs,
      fat: fatMin != null ? NutrientRange(min: fatMin, max: fatMax!) : fallbackFat,
      fiber: fibMin != null ? NutrientRange(min: fibMin, max: fibMax!) : fallbackFiber,
      sugar: sugMin != null ? NutrientRange(min: sugMin, max: sugMax!) : const NutrientRange(min: 0, max: 0),
      saturatedFat: satMin != null ? NutrientRange(min: satMin, max: satMax!) : const NutrientRange(min: 0, max: 0),
      sodium: sodMin != null ? NutrientRange(min: sodMin, max: sodMax!) : const NutrientRange(min: 0, max: 0),
      eatingPatternScalarApplied: true,
    );
  }

  /// Hard sanity check on a single NutritionItem.
  /// Rejects any result that exceeds physically impossible bounds for a
  /// single food item in a single meal. These bounds are intentionally
  /// very permissive — they only catch clear corruption, not edge cases.
  ///
  /// Max calories per item: 3 000 kcal  (realistic upper bound: large pizza slice)
  /// Max protein per item: 300 g        (more than any real single-item portion)
  ///
  /// If a category hint is available (liquid item), the calorie cap is tighter:
  /// liquids: max 1 500 kcal (e.g. highest-calorie smoothies)
  bool _isSane(NutritionItem item, String foodName) {
    final cal = item.calories.max;
    final pro = item.protein.max;

    // Absolute maximums (physics-level)
    if (cal > 3000 || pro > 300) {
      _debugLog('[Pipeline] 🚨 SANITY FAIL absolute: '
          '"$foodName" cal=$cal pro=$pro');
      return false;
    }

    // Liquid heuristic: if unit is ml and quantity > 100ml, cap at 1 500 kcal
    if (item.unit == 'ml' && item.quantity > 100 && cal > 1500) {
      _debugLog('[Pipeline] 🚨 SANITY FAIL liquid: '
          '"$foodName" ${item.quantity}ml = $cal kcal');
      return false;
    }

    // Weight heuristic: if unit is g and quantity < 1000g, kcal cannot exceed
    // ~9 kcal/g × quantity (pure fat is 9 kcal/g — nothing is denser).
    if (item.unit == 'g' && item.quantity > 0 && cal > item.quantity * 9.5) {
      _debugLog('[Pipeline] 🚨 SANITY FAIL density: '
          '"$foodName" ${item.quantity}g = $cal kcal '
          '(>${(item.quantity * 9.5).toStringAsFixed(0)} max)');
      return false;
    }

    return true;
  }

  /// When Kyno was shown the whole meal for one item, keep only what it
  /// returned for that item: a stray roti or rice row must not be added into
  /// the sabzi's numbers.
  NutritionResult _onlyAskedItem(NutritionResult r, ParsedFoodItem asked, List<ParsedFoodItem> meal) {
    if (meal.length < 2 || r.items.length < 2) return r;
    final others = [for (final p in meal) if (!identical(p, asked)) p.normalizedName.toLowerCase()];
    Set<String> words(String s) => s.toLowerCase().split(RegExp(r'[^a-z]+')).where((w) => w.length > 2).toSet();
    final askedWords = words(asked.normalizedName);
    final keep = [
      for (final i in r.items)
        if (words(i.name).intersection(askedWords).isNotEmpty ||
            !others.any((o) => words(o).intersection(words(i.name)).isNotEmpty))
          i,
    ];
    if (keep.isEmpty || keep.length == r.items.length) return r;
    final cal = keep.fold<NutrientRange>(const NutrientRange(min: 0, max: 0), (a, i) => a + i.calories);
    final pro = keep.fold<NutrientRange>(const NutrientRange(min: 0, max: 0), (a, i) => a + i.protein);
    return r.copyWith(items: keep, calories: cal, protein: pro);
  }

  /// A curry from [IndianCurryTable] at one katori per serving (or the amount
  /// typed), keeping the typed quantity and unit so that
  /// [AccompanimentPortionResolver] can size it against the meal's carbs.
  NutritionItem _curryPlaceholder(ParsedFoodItem parsed, CurryDish dish) {
    final asTyped = NutritionItem(
      name: parsed.normalizedName,
      quantity: parsed.quantity,
      unit: parsed.unit,
      estimated: true,
      mode: EstimationMode.directQuantity,
      calories: const NutrientRange(min: 0, max: 0),
      protein: const NutrientRange(min: 0, max: 0),
    );
    final typedGrams = AccompanimentPortionResolver.explicitGramsOf(asTyped);
    final grams = typedGrams ??
        AccompanimentPortionResolver.katoriGrams * (parsed.quantity > 0 ? parsed.quantity : 1);
    // A typed amount ("1 katori dal", "150 g rajma") is direct quantity, so
    // the resolver logs exactly that; a bare name is sized by the carbs.
    return AccompanimentPortionResolver.itemFor(dish, grams,
        name: parsed.normalizedName,
        mode: typedGrams != null ? EstimationMode.directQuantity : EstimationMode.contextualIntake,
        keepMode: typedGrams != null,
        quantity: parsed.quantity,
        unit: parsed.unit);
  }

  /// A curry the person saved their own numbers for. When the amount they
  /// typed is in the unit they saved ("butter chicken", "0.5 butter
  /// chicken" for a per-serving number) the item is exactly their number
  /// times the amount, recorded in [userExact] so the resolver keeps it when
  /// no roti or rice is eaten. Otherwise it is their recipe at the typed
  /// amount (or one katori), sized by the resolver like any curry.
  NutritionItem _userCurryItem(ParsedFoodItem parsed, String name, CurryDish dish, Set<String> userExact) {
    final storedUnit = UserNutritionMemory.instance.storedUnit(name);
    final override = UserNutritionMemory.instance.lookup(name);
    if (override != null &&
        (storedUnit == null || UnitNormalizer.sameCategory(storedUnit, parsed.unit))) {
      final exact = _itemFromPerUnitMemory(parsed, override);
      if (_isSane(exact, name)) {
        userExact.add(name.toLowerCase().trim());
        return exact;
      }
    }
    return _curryPlaceholder(parsed, dish);
  }

  /// Marks a food priced from shared food numbers in
  /// [EstimationAudit.memoryMatchUsed] (see [usedSharedNumbers]).
  static const sharedMatchPrefix = 'shared: ';

  /// Whether [itemName] in [result] was priced from numbers other people
  /// saved (the edit screen labels those rows).
  static bool usedSharedNumbers(NutritionResult result, String itemName) {
    final used = result.estimationAudit?.memoryMatchUsed;
    if (used == null || used.isEmpty) return false;
    return used.split('; ').contains('$sharedMatchPrefix$itemName');
  }

  /// Marks a food resized by the eating-style pass to this person's habits
  /// in [EstimationAudit.memoryMatchUsed] (see [usedStyleScaling]).
  static const styledMatchPrefix = 'styled: ';

  /// Whether [itemName] in [result] was resized to the person's own eating
  /// style: its numbers per unit are personal (never put on the shared list).
  static bool usedStyleScaling(NutritionResult result, String itemName) {
    final used = result.estimationAudit?.memoryMatchUsed;
    if (used == null || used.isEmpty) return false;
    return used.split('; ').contains('$styledMatchPrefix$itemName');
  }

  /// Marks a food priced from the person's own earlier logs (this phone's
  /// memory of meals still in their log) in [EstimationAudit.memoryMatchUsed].
  static const ownMatchPrefix = 'own: ';

  /// Whether [itemName] in [result] was priced from the person's own earlier
  /// logs (the edit screen labels those rows as theirs).
  static bool usedOwnNumbers(NutritionResult result, String itemName) {
    final used = result.estimationAudit?.memoryMatchUsed;
    if (used == null || used.isEmpty) return false;
    return used.split('; ').contains('$ownMatchPrefix$itemName');
  }

  /// The numbers other people saved for exactly this food
  /// ([SharedFoodService], read from its cache), at the amount typed, or
  /// null when nobody saved it in a unit that fits. A curry becomes a recipe
  /// (macros per 100 g, recorded in [dishes]) sized by the meal's roti and
  /// rice and the person's eater type, like any other curry.
  NutritionItem? _sharedItem(ParsedFoodItem parsed, Map<String, CurryDish> dishes) {
    final name = parsed.normalizedName;
    if (UserCurryDensity.isCurry(name)) {
      // A curry's numbers in any curry measure (grams, a katori, a serving)
      // become its recipe, so "1 katori" and a bare name both work from a
      // per-serving number: most accounts first, grams on a tie.
      SharedFood? recipe;
      for (final f in SharedFoodService.instance.foodsFor(name)) {
        if (AccompanimentPortionResolver.gramsPerUnit(f.unit) == null) continue;
        if (recipe == null ||
            f.contributors > recipe.contributors ||
            (f.contributors == recipe.contributors && f.unit == 'g')) {
          recipe = f;
        }
      }
      final dish = recipe == null
          ? null
          : AccompanimentPortionResolver.dishFromPerUnit(
              name: name,
              unit: recipe.unit,
              kcalPerUnit: recipe.kcal,
              proteinPerUnit: recipe.protein,
              carbsPerUnit: recipe.carbs,
              fatPerUnit: recipe.fat,
              fiberPerUnit: recipe.fiber,
            );
      if (dish != null) {
        dishes[name.toLowerCase().trim()] = dish;
        return _curryPlaceholder(parsed, dish);
      }
    }
    final f = SharedFoodService.instance.lookup(name, parsed.unit);
    if (f == null) return null;
    final q = parsed.quantity > 0 ? parsed.quantity : 1.0;
    final kcal = f.kcal * q;
    final pro = f.protein * q;
    NutrientRange exact(double v) => NutrientRange(min: v, max: v);
    final item = NutritionItem(
      name: name,
      quantity: parsed.quantity,
      unit: parsed.unit,
      estimated: false,
      mode: EstimationMode.directQuantity,
      calories: exact(kcal),
      protein: exact(pro),
      carbohydrates: f.carbs != null ? exact(f.carbs! * q) : NutritionResult.estimateCarbsLocally(kcal, pro, name),
      fat: f.fat != null ? exact(f.fat! * q) : NutritionResult.estimateFatLocally(kcal, pro, name),
      fiber: f.fiber != null ? exact(f.fiber! * q) : NutritionResult.estimateFiberLocally(kcal, name),
      // Already the amount eaten: the eating-style pass must not shrink it.
      eatingPatternScalarApplied: true,
    );
    return _isSane(item, name) ? item : null;
  }

  NutritionItem _pullBestItem(NutritionResult result, ParsedFoodItem parsed) {
    if (result.items.isEmpty) {
      final calMid = result.calories.mid;
      final proMid = result.protein.mid;
      return NutritionItem(
        name: parsed.normalizedName,
        quantity: parsed.quantity,
        unit: parsed.unit,
        estimated: true,
        mode: EstimationMode.directQuantity,
        calories: result.calories,
        protein: result.protein,
        carbohydrates: result.carbohydrates ?? NutritionResult.estimateCarbsLocally(calMid, proMid, parsed.normalizedName),
        fat: result.fat ?? NutritionResult.estimateFatLocally(calMid, proMid, parsed.normalizedName),
        fiber: result.fiber ?? NutritionResult.estimateFiberLocally(calMid, parsed.normalizedName),
        sugar: result.sugar,
        saturatedFat: result.saturatedFat,
        sodium: result.sodium,
      );
    }

    // Micros carry over only when every part had them; a partial sum would
    // read as a complete (and too low) value.
    Micronutrients? micros;
    if (result.items.every((i) => i.micros != null)) {
      micros = result.items.fold<Micronutrients>(Micronutrients.empty, (a, i) => a + i.micros!);
    }
    
    // Bundle mock-separated logic pieces logically tracking atomic components
    double cMin = 0, cMax = 0, pMin = 0, pMax = 0;
    double? carbMin, carbMax, fatMin, fatMax, fibMin, fibMax, sugMin, sugMax, satMin, satMax, sodMin, sodMax;
    for (final i in result.items) {
      cMin += i.calories.min; cMax += i.calories.max;
      pMin += i.protein.min; pMax += i.protein.max;
      if (i.carbohydrates != null) {
        carbMin = (carbMin ?? 0) + i.carbohydrates!.min;
        carbMax = (carbMax ?? 0) + i.carbohydrates!.max;
      }
      if (i.fat != null) {
        fatMin = (fatMin ?? 0) + i.fat!.min;
        fatMax = (fatMax ?? 0) + i.fat!.max;
      }
      if (i.fiber != null) {
        fibMin = (fibMin ?? 0) + i.fiber!.min;
        fibMax = (fibMax ?? 0) + i.fiber!.max;
      }
      if (i.sugar != null) {
        sugMin = (sugMin ?? 0) + i.sugar!.min;
        sugMax = (sugMax ?? 0) + i.sugar!.max;
      }
      if (i.saturatedFat != null) {
        satMin = (satMin ?? 0) + i.saturatedFat!.min;
        satMax = (satMax ?? 0) + i.saturatedFat!.max;
      }
      if (i.sodium != null) {
        sodMin = (sodMin ?? 0) + i.sodium!.min;
        sodMax = (sodMax ?? 0) + i.sodium!.max;
      }
    }

    final double midC = (cMin + cMax) / 2;
    final double midP = (pMin + pMax) / 2;
    final fallbackCarbs = result.carbohydrates ?? NutritionResult.estimateCarbsLocally(midC, midP, parsed.normalizedName);
    final fallbackFat = result.fat ?? NutritionResult.estimateFatLocally(midC, midP, parsed.normalizedName);
    final fallbackFiber = result.fiber ?? NutritionResult.estimateFiberLocally(midC, parsed.normalizedName);

    return NutritionItem(
      name: parsed.normalizedName,
      quantity: parsed.quantity,
      unit: parsed.unit,
      estimated: true,
      mode: result.items.first.mode,
      calories: NutrientRange(min: cMin, max: cMax),
      protein: NutrientRange(min: pMin, max: pMax),
      carbohydrates: carbMin != null ? NutrientRange(min: carbMin, max: carbMax!) : fallbackCarbs,
      fat: fatMin != null ? NutrientRange(min: fatMin, max: fatMax!) : fallbackFat,
      fiber: fibMin != null ? NutrientRange(min: fibMin, max: fibMax!) : fallbackFiber,
      sugar: sugMin != null ? NutrientRange(min: sugMin, max: sugMax!) : null,
      saturatedFat: satMin != null ? NutrientRange(min: satMin, max: satMax!) : null,
      sodium: sodMin != null ? NutrientRange(min: sodMin, max: sodMax!) : null,
      micros: micros == null || micros.isEmpty ? null : micros,
    );
  }

  NutritionResult _finalizeLocal(
    String rawInput,
    LocalEstimationAnalysis analysis, {
    required MealClassification classification,
    required String fallbackReason,
  }) {
    _debugLog('[Pipeline] 📦 LOCAL RESULT, reason: $fallbackReason');
    final base = NutritionResult.fromEstimationResult(analysis.estimation, rawInput)
        .copyWith(source: 'local_hybrid', fallbackReason: fallbackReason);
    return NutritionGuardrails.apply(base, rawInput,
            classification: classification)
        .normalizedUncertainty();
  }

  _LocalGate _buildGate(
    LocalEstimationAnalysis analysis,
    _ComplexityAssessment complexity,
  ) {
    final rawMatch = analysis.estimation.confidence.clamp(0.0, 1.0);
    final match = ((0.58 + rawMatch * 0.42) +
            (analysis.estimation.items.isNotEmpty ? 0.02 : 0.0))
        .clamp(0.0, 1.0);
    final coverage = analysis.coverageConfidence;
    final complexityPenalty = (complexity.score * 0.03).clamp(0.0, 0.18);

    final overall =
        (match * 0.58) + (coverage * 0.42) - complexityPenalty;

    final lowCoverage = coverage < _minCoverageConfidence;
    final minMatch = (coverage >= 1.0) ? 0.85 : _minMatchConfidence;
    final lowMatch = match < minMatch;
    final minOverall = (coverage >= 1.0) ? 0.90 : _minOverallLocalConfidence;
    final lowOverall = overall < minOverall;
    final noItems = analysis.estimation.items.isEmpty;
    final collapseRisk = complexity.multiItem && analysis.estimation.items.length <= 1;

    return _LocalGate(
      matchConfidence: match,
      coverageConfidence: coverage,
      overallConfidence: overall.clamp(0.0, 1.0),
      shouldFinalizeLocal:
          !(lowCoverage || lowMatch || lowOverall || noItems || complexity.forceAi || collapseRisk),
    );
  }

  _ComplexityAssessment _assessComplexity(
    String rawInput,
    LocalEstimationAnalysis analysis,
  ) {
    final lc = rawInput.toLowerCase();
    final flags = <String>[];
    int score = 0;

    final halfAndHalf = RegExp(r'half\s+[^,]+\s+and\s+half\s+').hasMatch(lc);
    if (halfAndHalf) {
      flags.add('half_and_half_structure');
      score += 3;
    }

    final separators = RegExp(r'\b(and|with|plus)\b|[,+/&]').allMatches(lc).length;
    if (separators >= 2) {
      flags.add('multi_item_meal');
      score += 2;
    }

    final hasComboWord = RegExp(
      r'\b(combo|meal|platter|thali|burger|fries|sandwich|roll|wrap)\b',
    ).hasMatch(lc);
    if (hasComboWord) {
      flags.add('composite_or_combo_food');
      score += 2;
    }

    final hasRestaurant = RegExp(
      r'\b(outside|restaurant|hotel|dhaba|zomato|swiggy|kfc|mcd)\b',
    ).hasMatch(lc);
    if (hasRestaurant) {
      flags.add('restaurant_context');
      score += 2;
    }

    final hasBeverage = RegExp(
      r'\b(coke|cola|pepsi|sprite|fanta|drink|soda|juice|shake|tea|coffee)\b',
    ).hasMatch(lc);
    if (hasBeverage) {
      flags.add('beverage_present');
      score += 1;
    }

    final quantityAmbiguity = RegExp(
      r'\b(some|little|thoda|thodi|approx|around|about|few)\b',
    ).hasMatch(lc);
    if (quantityAmbiguity) {
      flags.add('quantity_ambiguity');
      score += 1;
    }

    if (analysis.coverageConfidence < 0.75 && analysis.meaningfulTokenCount >= 3) {
      flags.add('poor_local_coverage');
      score += 2;
    }

    return _ComplexityAssessment(
      flags: flags,
      score: score,
      multiItem: separators >= 1 || analysis.estimation.items.length >= 2,
      forceAi: halfAndHalf || hasComboWord || hasRestaurant || analysis.coverageConfidence < 0.6,
    );
  }

  String _localInterpretation(LocalEstimationAnalysis analysis) {
    if (analysis.estimation.items.isEmpty) return 'No local items recognized.';

    final items = analysis.estimation.items
        .map((i) => '${i.name}: '
            '${i.calories.min.toStringAsFixed(0)}-${i.calories.max.toStringAsFixed(0)} kcal, '
            '${i.protein.min.toStringAsFixed(1)}-${i.protein.max.toStringAsFixed(1)} g')
        .join(' | ');

    return 'items=[$items]; '
        'total=${analysis.estimation.calories.min.toStringAsFixed(0)}-'
        '${analysis.estimation.calories.max.toStringAsFixed(0)} kcal; '
        'local_conf=${analysis.estimation.confidence.toStringAsFixed(3)}; '
        'local_coverage=${analysis.coverageConfidence.toStringAsFixed(3)}; '
        'matched_keywords=${analysis.matchedKeywords.join(', ')}';
  }

  NutritionResult _empty() {
    final score = NutritionResult.calculateLocalQualityScore(0, 0, '');
    return NutritionResult(
      canonicalMeal:  '',
      items:          const [],
      calories:       const NutrientRange(min: 0, max: 0),
      protein:        const NutrientRange(min: 0, max: 0),
      confidence:     0,
      warnings:       const ['No input provided.'],
      source:         'local_fallback',
      fallbackReason: 'Empty input',
      createdAt:      DateTime.now(),
      mealQualityScore: score,
      mealQualityExplanation: NutritionResult.getLocalQualityExplanation(score, ''),
      mealQualityPositive: NutritionResult.getLocalQualityPositive(score, ''),
      mealQualityImprovement: NutritionResult.getLocalQualityImprovement(score, ''),
    );
  }

  /// Micronutrients: cited food-library values for foods it knows (scaled by
  /// each item's calories); Kyno's estimate fills the rest. Unknown foods stay
  /// untracked rather than zero.
  static List<NutritionItem> _withMicros(List<NutritionItem> items) => [
        for (final i in items)
          i.withMicros(MicronutrientLibrary.instance.enrich(i.name, i.calories.mid, i.micros)),
      ];

  List<NutritionItem> _applyMealLevelPortionAnchorPass(List<NutritionItem> items) {
    if (items.isEmpty) return items;

    // Check if the pass has already been applied to prevent double application
    if (items.isNotEmpty && items.every((item) => item.eatingPatternScalarApplied)) {
      if (kDebugMode) {
        _debugLog('[Pipeline Pass] ⚠️  Skipping Portion Anchor pass: already applied to all.');
      }
      return items;
    }

    // Source of truth: ProfileService.activePortionAnchor.
    //
    // EatingPatternService._seededAnchor is intentionally NOT used here.
    // That field exists only to bootstrap the learning/scalar engine with
    // synthetic correction records. It is not guaranteed to be in sync with
    // the user's current profile preference (the user may change eating style
    // after a seed without triggering a reseed).
    //
    // Reading from ProfileService ensures that a profile change is immediately
    // visible to the pipeline on the very next estimation call, regardless of
    // whether EatingPatternService has been reseeded yet.
    final anchor = ProfileService.instance.activePortionAnchor;

    // 1. Detect roles and compile base metrics
    final roles = <NutritionItem, FoodRole>{};
    double totalPrimaryCalories = 0;
    double totalAccompanimentCalories = 0;

    for (final item in items) {
      final role = FoodRoleClassifier.classify(item.name);
      roles[item] = role;
      if (role == FoodRole.primary) {
        totalPrimaryCalories += item.calories.mid;
      } else if (role == FoodRole.accompaniment) {
        totalAccompanimentCalories += item.calories.mid;
      }
    }

    final hasPrimary = totalPrimaryCalories > 0;
    final hasAccompaniment = totalAccompanimentCalories > 0;

    // 2. Compute unscaled serving equivalents
    double baseCarbServings = 0;
    double baseAccServings = 0;
    for (final item in items) {
      final role = roles[item]!;
      if (role == FoodRole.primary) {
        baseCarbServings += FoodRoleClassifier.estimateServingCount(item.name, FoodRole.primary, item.quantity, item.calories.mid);
      } else if (role == FoodRole.accompaniment) {
        baseAccServings += FoodRoleClassifier.estimateServingCount(item.name, FoodRole.accompaniment, item.quantity, item.calories.mid);
      }
    }

    // Safeguards against extreme scaling / pathological inputs
    baseCarbServings = baseCarbServings.clamp(0.1, 10.0);
    baseAccServings = baseAccServings.clamp(0.1, 10.0);

    final result = <NutritionItem>[];

    // Helper to safely retrieve user-specific learned/seeded pattern scalars
    double? getPatternScalar(FoodRole role, FoodRole? context) {
      return EatingPatternService.instance.getScalar(role, contextRole: context);
    }

    for (final item in items) {
      if (item.eatingPatternScalarApplied) {
        if (kDebugMode) {
          _debugLog('[Pipeline Pass] 🔒 Skipping Portion Anchor scalar for memory-matched item: "${item.name}"');
        }
        result.add(item);
        continue;
      }

      final role = roles[item]!;
      double? finalScalar;

      if (anchor == PortionAnchor.carbAnchored && hasPrimary && hasAccompaniment) {
        if (role == FoodRole.accompaniment) {
          // Expected accompaniment servings scaled based on carb servings
          final expectedAccServings = baseCarbServings * 0.5;
          final baseScale = (expectedAccServings / baseAccServings).clamp(0.3, 3.0);
          final patternScalar = getPatternScalar(FoodRole.accompaniment, FoodRole.primary) ?? 0.55;
          finalScalar = (baseScale * patternScalar).clamp(0.3, 2.5);
        } else {
          finalScalar = getPatternScalar(role, hasAccompaniment ? FoodRole.accompaniment : null);
        }
      } else if (anchor == PortionAnchor.curryAnchored && hasPrimary && hasAccompaniment) {
        if (role == FoodRole.primary) {
          // Carbs portion scales to finish accompaniment curries.
          // Scaled curries are used to calculate the accompanimentServings.
          final accPatternScalar = getPatternScalar(FoodRole.accompaniment, FoodRole.primary) ?? 1.40;
          final scaledAccServings = baseAccServings * accPatternScalar;

          final expectedCarbServings = scaledAccServings * 1.5;
          final baseScale = (expectedCarbServings / baseCarbServings).clamp(0.3, 3.0);
          final patternScalar = getPatternScalar(FoodRole.primary, FoodRole.accompaniment) ?? 0.60;
          finalScalar = (baseScale * patternScalar).clamp(0.3, 2.5);
        } else if (role == FoodRole.accompaniment) {
          finalScalar = getPatternScalar(FoodRole.accompaniment, FoodRole.primary) ?? 1.40;
        } else {
          finalScalar = getPatternScalar(role, hasPrimary ? FoodRole.primary : null);
        }
      } else {
        // Balanced / Solo / No-profile: standard scalar logic
        final context = (role == FoodRole.primary)
            ? (hasAccompaniment ? FoodRole.accompaniment : null)
            : (role == FoodRole.accompaniment)
                ? (hasPrimary ? FoodRole.primary : null)
                : null;
        finalScalar = getPatternScalar(role, context);
      }

      if (finalScalar != null) {
        result.add(item.withScalar(finalScalar));
        if (kDebugMode) {
          _debugLog('[Pipeline Pass] 🧠 Scalar ${finalScalar.toStringAsFixed(2)}× applied to "${item.name}" ($role)');
        }
      } else {
        // Mark as processed/scalar-applied even if 1.0 to protect against double application
        result.add(item.withScalar(1.0));
      }
    }

    return result;
  }
}

class _ComplexityAssessment {
  final List<String> flags;
  final int score;
  final bool multiItem;
  final bool forceAi;

  const _ComplexityAssessment({
    required this.flags,
    required this.score,
    required this.multiItem,
    required this.forceAi,
  });
}

class _LocalGate {
  final double matchConfidence;
  final double coverageConfidence;
  final double overallConfidence;
  final bool shouldFinalizeLocal;

  const _LocalGate({
    required this.matchConfidence,
    required this.coverageConfidence,
    required this.overallConfidence,
    required this.shouldFinalizeLocal,
  });
}
