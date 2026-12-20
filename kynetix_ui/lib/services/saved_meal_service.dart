import 'dart:math' as math;

import '../models/nutrition_result.dart';
import '../models/day_log.dart';
import 'meal_memory.dart';

import '../services/mock_estimation_service.dart' show NutrientRange;
import 'nutrition_hydration_guard.dart';
import 'user_nutrition_memory.dart';
import 'unit_normalizer.dart';
import 'saved_meal_canonicalizer.dart';
import 'food_link_service.dart';

/// Categories of meals and foods the person logged or saved themselves.
enum SavedMealType {
  savedMeal,
  recurringMeal,
  rememberedFood,
  oneOffMeal,
}

/// Represents a matched saved meal ready for 1-tap reuse.
class SavedMealMatch {
  final String title;
  final String rawInput;
  final double calories;
  final double protein;
  final double carbohydrates;
  final double fat;
  final double fiber;
  final List<String> ingredientNames;
  final int timesUsed;
  final NutritionResult result;
  final String emoji;
  final double matchScore;
  final SavedMealType mealType;

  /// When the person last logged or saved it (null when unknown).
  final DateTime? lastUsed;

  const SavedMealMatch({
    required this.title,
    required this.rawInput,
    required this.calories,
    required this.protein,
    required this.carbohydrates,
    required this.fat,
    required this.fiber,
    required this.ingredientNames,
    required this.timesUsed,
    required this.result,
    required this.emoji,
    required this.matchScore,
    this.mealType = SavedMealType.savedMeal,
    this.lastUsed,
  });

  /// Restores the exact underlying NutritionResult for zero-AI logging.
  NutritionResult toNutritionResult() => result;
}

/// The "remembered" suggestions under the meal composer.
///
/// Built ONLY from the signed-in person's own history: meals they logged,
/// meals and foods they saved or corrected, and packs they scanned. Nothing
/// from other accounts and nothing compiled into the app is suggested here
/// (the food library and global defaults still give macros to the
/// estimator, they are just not offered as "your meals").
///
/// Every source is per account and FAILS CLOSED: until the person's own data
/// is loaded ([NutritionHydrationGuard]), there are no suggestions at all.
///
/// Ranking: how well the text matches, then how often and how recently the
/// person ate it, so the meal they keep logging comes first. Zero network,
/// synchronous, a few milliseconds even with years of history.
class SavedMealService {
  SavedMealService._();
  static final SavedMealService instance = SavedMealService._();

  static final RegExp _punctRegex = RegExp(r'[^\w\s]');
  static final RegExp _spaceRegex = RegExp(r'\s+');
  static final RegExp _digitRegex = RegExp(r'\d');

  /// Normalizes a string for matching by lowercasing, removing punctuation,
  /// and collapsing whitespace.
  static String normalize(String s) {
    return s.toLowerCase().replaceAll(_punctRegex, ' ').replaceAll(_spaceRegex, ' ').trim();
  }

  /// Splits normalized string into tokens, dropping 1-letter non-numeric tokens.
  static List<String> tokenize(String s) {
    final norm = normalize(s);
    if (norm.isEmpty) return const [];
    return norm.split(' ').where((t) => t.isNotEmpty && (t.length > 1 || _digitRegex.hasMatch(t))).toList();
  }

  /// Kept for API compatibility. Search no longer caches: a cache keyed only
  /// by query text returned stale results after an override was saved and
  /// could carry one account's results into another account's search.
  /// Searching the in-memory stores is cheap, so results are always live.
  void clearCache() {}

  /// The person's own meals and foods matching [query], best first.
  List<SavedMealMatch> search(String query, {int limit = 5, DateTime? now}) {
    final cleanQuery = normalize(query);
    if (cleanQuery.length < 2) return const [];
    final queryTokens = tokenize(query);
    if (queryTokens.isEmpty) return const [];
    return _rank(
      (titleNorm, inputNorm, items, timesUsed) =>
          _calculateScore(cleanQuery, queryTokens, titleNorm, inputNorm, items, timesUsed),
      limit: limit,
      now: now ?? DateTime.now(),
    );
  }

  /// The person's most eaten meals (frequency and recency), for context such
  /// as Kyno's brief. Same sources and guards as [search].
  List<SavedMealMatch> topMeals({int limit = 5, DateTime? now}) {
    return _rank((titleNorm, inputNorm, items, timesUsed) => 100.0, limit: limit, now: now ?? DateTime.now());
  }

  /// [textScore] gets the NORMALIZED title and typed text, and the item
  /// names only on demand (most candidates are decided without them).
  List<SavedMealMatch> _rank(
    double Function(String titleNorm, String inputNorm, List<String> Function() items, int timesUsed) textScore, {
    required int limit,
    required DateTime now,
  }) {
    if (limit <= 0) return const [];
    // FAIL CLOSED: nothing is offered before this account's data is loaded.
    if (!NutritionHydrationGuard.instance.isReadyForCurrentUser) return const [];

    // Candidates are scored first and only the best few become full
    // matches: a broad query over years of history stays cheap.
    final candidates = <String, _Cand>{};
    void offer(String title, double score, int timesUsed, DateTime? lastUsed, SavedMealMatch Function(double score) build) {
      final key = normalize(title);
      if (key.isEmpty) return;
      final existing = candidates[key];
      if (existing == null) {
        candidates[key] = _Cand(score, timesUsed, lastUsed, build);
        return;
      }
      // Keep the strongest entry but carry the larger use count and the
      // latest date across sources (a saved meal that is also in history).
      existing.absorb(score, timesUsed, lastUsed, build);
    }

    final links = FoodLinkService.instance.links;
    bool isLinked(String a, [String? b]) =>
        links.isNotEmpty &&
        (FoodLinkService.instance.linkFor(a) != null ||
            (b != null && FoodLinkService.instance.linkFor(b) != null));

    // 1. Packs the person scanned and linked (their own barcode foods).
    for (final link in links) {
      final title = link.name;
      final base = textScore(normalize(title), normalize(link.aliases.join(' ')), () => [title, ...link.aliases], 5);
      if (base <= _minTextScore) continue;
      offer(title, base + _boost(_Source.link, 5, link.linkedAt, now), 5, link.linkedAt, (score) {
        final grams = link.portionGrams;
        return _match(
          title: title,
          rawInput: link.product.entryText(grams),
          result: link.product.resultForAmount(grams),
          items: [title],
          timesUsed: 5,
          score: score,
          type: SavedMealType.rememberedFood,
          lastUsed: link.linkedAt,
        );
      });
    }

    // 2. Meals the person logged and the app remembered for them, while a
    // logged meal still uses those words: a meal deleted from the log (here
    // or on another device) is no longer their history, so it is not offered.
    // The memory itself is kept, so Undo or logging it again brings it back.
    // One pass over the log per search: the index and both key sets.
    final history = _historyIndex();
    final logged = _loggedKeysCache;
    for (final entry in MealMemory.instance.allEntries) {
      if (!logged.contains(entry.normalizedInput)) continue;
      final title = entry.result.canonicalMeal.isNotEmpty ? entry.result.canonicalMeal : entry.rawInput;
      if (isLinked(title, entry.rawInput)) continue;
      List<String> items() => entry.result.items.map((i) => i.name).toList();
      final base = textScore(normalize(title), normalize(entry.rawInput), items, entry.timesUsed);
      if (base <= _minTextScore) continue;
      offer(title, base + _boost(_Source.savedMeal, entry.timesUsed, entry.updatedAt, now), entry.timesUsed, entry.updatedAt,
          (score) => _match(
                title: title,
                rawInput: entry.rawInput.isNotEmpty ? entry.rawInput : title,
                result: entry.result,
                items: items(),
                timesUsed: entry.timesUsed,
                score: score,
                type: entry.timesUsed >= 3 ? SavedMealType.recurringMeal : SavedMealType.savedMeal,
                lastUsed: entry.updatedAt,
              ));
    }

    // 3. Foods the person saved with their own numbers, while a logged meal
    // still has that food (saved foods are kept for pricing after a delete,
    // but only the log decides what is offered as the person's history).
    final overrides = UserNutritionMemory.instance.allOverrides;
    final loggedFoods = overrides.isEmpty ? const <String>{} : _loggedFoods();
    for (final override in overrides) {
      final name = override.canonicalMeal;
      if (!loggedFoods.contains(FoodNameNormalizer.normalize(name))) continue;
      if (isLinked(name)) continue;
      // Shown and offered with its saved amount ("2 roti", "150 g paneer"),
      // so the card's name and its numbers always agree.
      final title = _overrideEntryText(override);
      final norm = normalize(name);
      final base = textScore(norm, normalize(title), () => [name], override.correctionCount);
      if (base <= _minTextScore) continue;
      offer(title, base + _boost(_Source.override, override.correctionCount, override.savedAt, now), override.correctionCount,
          override.savedAt,
          (score) => _match(
                title: title,
                rawInput: title,
                result: _overrideResult(override),
                items: [name],
                timesUsed: override.correctionCount,
                score: score,
                type: SavedMealType.rememberedFood,
                lastUsed: override.savedAt,
              ));
    }

    // 4. Everything the person logged, grouped by what they typed: how many
    // times and when last decide the order; the latest log's numbers are
    // reused so a repeat logs exactly what they logged last time.
    for (final agg in history) {
      final entry = agg.latest;
      if (isLinked(agg.title, entry.rawInput)) continue;
      final base = textScore(agg.key, agg.inputNorm, agg.itemNames, agg.count);
      if (base <= _minTextScore) continue;
      offer(agg.title, base + _boost(_Source.history, agg.count, entry.addedAt, now), agg.count, entry.addedAt,
          (score) => _match(
                title: agg.title,
                rawInput: entry.rawInput.isNotEmpty ? entry.rawInput : agg.title,
                result: entry.result,
                items: agg.itemNames(),
                timesUsed: agg.count,
                score: score,
                type: agg.count >= 3 ? SavedMealType.recurringMeal : SavedMealType.oneOffMeal,
                lastUsed: entry.addedAt,
              ));
    }

    // 5. Foods the person taught the app (never the compiled-in defaults).
    for (final e in MealMemory.instance.userKnownFoods.entries) {
      final title = e.value.canonicalMeal.isNotEmpty ? e.value.canonicalMeal : e.key;
      if (isLinked(title, e.key)) continue;
      List<String> items() => e.value.items.map((i) => i.name).toList();
      final base = textScore(normalize(title), normalize(e.key), items, 1);
      if (base <= _minTextScore) continue;
      offer(title, base + _boost(_Source.knownFood, 1, e.value.createdAt, now), 1, e.value.createdAt,
          (score) => _match(
                title: title,
                rawInput: e.key,
                result: e.value,
                items: items(),
                timesUsed: 1,
                score: score,
                type: SavedMealType.savedMeal,
                lastUsed: e.value.createdAt,
              ));
    }

    int byRank(_Cand a, _Cand b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final usedCmp = b.timesUsed.compareTo(a.timesUsed);
      if (usedCmp != 0) return usedCmp;
      return (b.lastUsed ?? DateTime(0)).compareTo(a.lastUsed ?? DateTime(0));
    }

    // Build a few more than asked: collapsing "2 roti dal" / "3 roti dal"
    // style duplicates can merge some of them.
    final ranked = candidates.values.toList()..sort(byRank);
    final built = [for (final c in ranked.take(limit * 4 + 4)) c.toMatch()];
    final results = SavedMealCanonicalizer.collapseConservativeDuplicates(built);
    results.sort((a, b) {
      final scoreCmp = b.matchScore.compareTo(a.matchScore);
      if (scoreCmp != 0) return scoreCmp;
      final usedCmp = b.timesUsed.compareTo(a.timesUsed);
      if (usedCmp != 0) return usedCmp;
      return (b.lastUsed ?? DateTime(0)).compareTo(a.lastUsed ?? DateTime(0));
    });
    return results.take(limit).toList();
  }

  static const double _minTextScore = 25.0;

  // The person's history grouped by typed meal, rebuilt only when the
  // history (or the signed-in account) changes, so typing stays instant even
  // with years of logs.
  List<_HistoryAgg> _historyCache = const [];
  Set<String> _loggedKeysCache = const {};
  Set<String>? _loggedFoodsCache;
  int _historySig = 0;
  int _historyCount = -1;
  String? _historyUser;

  List<_HistoryAgg> _historyIndex() {
    final user = NutritionHydrationGuard.instance.currentUserId;
    var count = 0;
    var sig = 17;
    for (final day in dayLogStore.values) {
      for (final e in day.allEntries) {
        count++;
        sig = (sig * 31 + Object.hash(e.rawInput, e.finalSavedInput, e.addedAt, e.updatedAt)) & 0x3fffffff;
      }
    }
    if (user == _historyUser && count == _historyCount && sig == _historySig) return _historyCache;

    final byKey = <String, _HistoryAgg>{};
    final loggedKeys = <String>{};
    for (final day in dayLogStore.values) {
      for (final entry in day.allEntries) {
        // The same keys MealMemory.store files a logged meal under.
        for (final words in [entry.rawInput, entry.finalSavedInput, entry.result.canonicalMeal]) {
          final k = MealMemory.normalize(words);
          if (k.isNotEmpty) loggedKeys.add(k);
        }

        final title = entry.finalSavedInput.isNotEmpty ? entry.finalSavedInput : entry.rawInput;
        final key = normalize(title);
        if (key.isEmpty) continue;
        final agg = byKey[key];
        if (agg == null) {
          byKey[key] = _HistoryAgg(key, title, entry);
        } else {
          agg.add(title, entry);
        }
      }
    }
    _historyCache = byKey.values.toList(growable: false);
    _loggedKeysCache = loggedKeys;
    _loggedFoodsCache = null; // built on first use
    _historyUser = user;
    _historyCount = count;
    _historySig = sig;
    return _historyCache;
  }

  /// Foods (see [FoodNameNormalizer.normalize]) in any meal still in the log,
  /// as of the last [_historyIndex] (call that first). Built only when needed
  /// (the person has saved foods) and kept until the log changes.
  Set<String> _loggedFoods() => _loggedFoodsCache ??= {
        for (final day in dayLogStore.values)
          for (final entry in day.allEntries)
            for (final item in entry.result.items)
              if (FoodNameNormalizer.normalize(item.name) case final f when f.isNotEmpty) f,
      };

  /// MealMemory keys (see [MealMemory.normalize]) of every meal still in the
  /// log, rebuilt together with [_historyIndex]. [MealMemory.loggedKeys]
  /// reads it, so pricing and suggestions follow the same log.
  Set<String> loggedMemoryKeys() {
    _historyIndex();
    return _loggedKeysCache;
  }

  /// Source priority plus how often and how recently the person used it.
  /// Frequency grows with the log of the count (10 logs is not 10x one log);
  /// recency halves every 30 days. Text match stays the main signal: an
  /// exact or prefix match (hundreds of points) always outranks a habit.
  static double _boost(_Source source, int timesUsed, DateTime? lastUsed, DateTime now) {
    final priority = switch (source) {
      _Source.link => 70.0,
      _Source.savedMeal => 60.0,
      _Source.override => 40.0,
      _Source.history => 20.0,
      _Source.knownFood => 0.0,
    };
    final freq = 18.0 * math.log(1 + math.max(0, timesUsed));
    var recency = 0.0;
    if (lastUsed != null) {
      final days = now.difference(lastUsed).inHours / 24.0;
      recency = 30.0 * math.pow(0.5, math.max(0.0, days) / 30.0);
    }
    return priority + freq + recency;
  }

  static DateTime? _later(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isAfter(b) ? a : b;
  }

  static SavedMealMatch _match({
    required String title,
    required String rawInput,
    required NutritionResult result,
    required List<String> items,
    required int timesUsed,
    required double score,
    required SavedMealType type,
    DateTime? lastUsed,
  }) {
    return SavedMealMatch(
      title: title,
      rawInput: rawInput,
      calories: result.calories.mid,
      protein: result.protein.mid,
      carbohydrates: result.carbohydrates?.mid ?? 0.0,
      fat: result.fat?.mid ?? 0.0,
      fiber: result.fiber?.mid ?? 0.0,
      ingredientNames: items,
      timesUsed: timesUsed,
      result: result,
      emoji: _detectEmoji(title),
      matchScore: score,
      mealType: type,
      lastUsed: lastUsed,
    );
  }

  /// What a corrected food reads as in the composer: its saved amount when
  /// that is a real amount ("150 g paneer"), else just its name.
  static String _overrideEntryText(UserMealOverride o) {
    final qty = o.referenceQuantity > 0 ? o.referenceQuantity : 1.0;
    final unit = o.referenceUnit.trim();
    if (unit.isEmpty || unit == 'serving') {
      return qty == 1 ? o.canonicalMeal : '${_fmtQty(qty)} ${o.canonicalMeal}';
    }
    return '${_fmtQty(qty)} $unit ${o.canonicalMeal}';
  }

  static String _fmtQty(double q) => q == q.roundToDouble() ? q.toInt().toString() : q.toStringAsFixed(1);

  static NutritionResult _overrideResult(UserMealOverride override) {
    final qty = override.referenceQuantity > 0 ? override.referenceQuantity : 1.0;
    final cal = override.caloriesPerUnit * qty;
    final pro = override.proteinPerUnit * qty;
    final carb = (override.carbohydratesPerUnit ?? 0.0) * qty;
    final fat = (override.fatPerUnit ?? 0.0) * qty;
    final fib = (override.fiberPerUnit ?? 0.0) * qty;
    final title = override.canonicalMeal;
    return NutritionResult(
      canonicalMeal: title,
      items: [
        NutritionItem(
          name: title,
          quantity: qty,
          unit: override.referenceUnit,
          estimated: false,
          mode: EstimationMode.directQuantity,
          calories: NutrientRange(min: cal, max: cal),
          protein: NutrientRange(min: pro, max: pro),
          carbohydrates: NutrientRange(min: carb, max: carb),
          fat: NutrientRange(min: fat, max: fat),
          fiber: NutrientRange(min: fib, max: fib),
        ),
      ],
      calories: NutrientRange(min: cal, max: cal),
      protein: NutrientRange(min: pro, max: pro),
      carbohydrates: NutrientRange(min: carb, max: carb),
      fat: NutrientRange(min: fat, max: fat),
      fiber: NutrientRange(min: fib, max: fib),
      confidence: 1.0,
      warnings: const [],
      source: 'user_nutrition_memory',
      createdAt: override.savedAt,
      macrosLockedByUser: true,
      userCorrected: true,
    );
  }

  static double _calculateScore(
    String cleanQuery,
    List<String> queryTokens,
    String titleNorm,
    String inputNorm,
    List<String> Function() ingredients,
    int timesUsed,
  ) {

    // Exact full-string match
    if (titleNorm == cleanQuery || inputNorm == cleanQuery) {
      return 1000.0 + (timesUsed * 2.0);
    }

    // What they are typing is how the meal starts ("2 roti w" → "2 roti with
    // dal"): the strongest partial signal while typing.
    if (titleNorm.startsWith(cleanQuery) || inputNorm.startsWith(cleanQuery)) {
      return 600.0 + (cleanQuery.length * 5.0) + (timesUsed * 2.0);
    }

    // Substring contains
    if (titleNorm.contains(cleanQuery) || inputNorm.contains(cleanQuery)) {
      return 500.0 + (cleanQuery.length * 5.0) + (timesUsed * 2.0);
    }

    // Token analysis
    final targetTokens = tokenize('$titleNorm $inputNorm ${ingredients().map(normalize).join(" ")}');
    int matchedCount = 0;
    for (final qToken in queryTokens) {
      for (final tToken in targetTokens) {
        if (tToken == qToken || tToken.startsWith(qToken) || qToken.startsWith(tToken)) {
          matchedCount++;
          break;
        }
      }
    }

    if (matchedCount == 0) return 0.0;

    final tokenRatio = matchedCount / queryTokens.length;

    // All tokens present in target
    if (tokenRatio >= 1.0) {
      return 250.0 + (matchedCount * 25.0) + (timesUsed * 2.0);
    }

    // Partial token overlap (e.g. 1 out of 2 words matched)
    if (tokenRatio >= 0.5) {
      return (tokenRatio * 100.0) + (timesUsed * 1.5);
    }

    return (tokenRatio * 50.0);
  }

  static String _detectEmoji(String name) {
    final lc = name.toLowerCase();
    if (lc.contains('coffee') || lc.contains('shake') || lc.contains('smoothie') || lc.contains('whey')) {
      return '🥤';
    }
    if (lc.contains('egg') || lc.contains('omelette') || lc.contains('bhurji')) {
      return '🍳';
    }
    if (lc.contains('chicken') || lc.contains('meat') || lc.contains('mutton') || lc.contains('fish')) {
      return '🍗';
    }
    if (lc.contains('paneer') || lc.contains('tofu')) {
      return '🧀';
    }
    if (lc.contains('rice') || lc.contains('biryani') || lc.contains('pulao')) {
      return '🍚';
    }
    if (lc.contains('roti') || lc.contains('chapati') || lc.contains('bread') || lc.contains('paratha')) {
      return '🫓';
    }
    if (lc.contains('salad') || lc.contains('vegetable') || lc.contains('sabzi')) {
      return '🥗';
    }
    if (lc.contains('banana') || lc.contains('apple') || lc.contains('fruit') || lc.contains('berry')) {
      return '🍎';
    }
    if (lc.contains('oat') || lc.contains('cereal') || lc.contains('granola')) {
      return '🥣';
    }
    if (lc.contains('peanut') || lc.contains('almond') || lc.contains('nut')) {
      return '🥜';
    }
    return '🍽️';
  }
}

enum _Source { link, savedMeal, override, history, knownFood }

/// A scored suggestion, built into a [SavedMealMatch] only if it ranks.
class _Cand {
  _Cand(this.score, this.timesUsed, this.lastUsed, this.build);

  double score;
  int timesUsed;
  DateTime? lastUsed;
  SavedMealMatch Function(double score) build;

  void absorb(double s, int used, DateTime? last, SavedMealMatch Function(double score) b) {
    if (s > score) {
      score = s;
      build = b;
    }
    if (used > timesUsed) timesUsed = used;
    lastUsed = SavedMealService._later(lastUsed, last);
  }

  SavedMealMatch toMatch() {
    final m = build(score);
    if (m.timesUsed == timesUsed && m.lastUsed == lastUsed) return m;
    return SavedMealMatch(
      title: m.title,
      rawInput: m.rawInput,
      calories: m.calories,
      protein: m.protein,
      carbohydrates: m.carbohydrates,
      fat: m.fat,
      fiber: m.fiber,
      ingredientNames: m.ingredientNames,
      timesUsed: timesUsed,
      result: m.result,
      emoji: m.emoji,
      matchScore: m.matchScore,
      mealType: m.mealType == SavedMealType.oneOffMeal && timesUsed >= 3 ? SavedMealType.recurringMeal : m.mealType,
      lastUsed: lastUsed,
    );
  }
}

/// One typed meal across the person's history.
class _HistoryAgg {
  _HistoryAgg(this.key, this.title, this.latest) : count = 1;

  /// Normalized title (the grouping key).
  final String key;
  String title;
  MealEntry latest;
  int count;
  String? _inputNorm;
  List<String>? _items;

  String get inputNorm => _inputNorm ??= SavedMealService.normalize(latest.rawInput);

  List<String> itemNames() => _items ??= latest.result.items.map((i) => i.name).toList(growable: false);

  void add(String t, MealEntry e) {
    count++;
    if (e.addedAt.isAfter(latest.addedAt)) {
      latest = e;
      title = t;
      _inputNorm = null;
      _items = null;
    }
  }
}
