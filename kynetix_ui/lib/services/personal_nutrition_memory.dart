import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/nutrition_result.dart';
import '../services/mock_estimation_service.dart' show NutrientRange;
import '../services/nutrition_hydration_guard.dart';
import 'internal/scoped_prefs.dart';

// Logging in this file is debug-only: release builds skip the console I/O.
void _debugLog(String? message, {int? wrapWidth}) {
  if (kDebugMode) debugPrint(message, wrapWidth: wrapWidth);
}


// ─── PersonalNutritionMemory ──────────────────────────────────────────────────
//
// A user-specific, persistent layer that stores personal food defaults,
// recurring meal templates, and quantity overrides.
//
// PIPELINE POSITION:
//   1. PersonalNutritionMemory.lookupExact()     ← this file (exact match)
//   2. PersonalNutritionMemory.lookupTemplate()  ← this file (fuzzy match)
//   3. MealMemory (AI-confirmed recurring meals)
//   4. ConsumedPortionEngine (behavior-based floors)
//   5. AI estimation
//   6. NutritionGuardrails (post-AI floors)
//
// DESIGN PRINCIPLES:
//   - Everything here is the signed-in person's own: nothing is compiled in
//     and served to every account. (Older builds shipped one person's meals
//     as "built-in templates" for everyone. They are gone: a food someone
//     saved reaches other accounts only as pooled macros for that single
//     food, through SharedFoodService, and never as a suggested meal.)
//   - Matching is CONSERVATIVE: exact normalized match first, then keyword-based
//     template matching (only when confidence is high).
//   - This system does NOT modify the generalized engine — it only intercepts
//     before the AI call when it has enough confidence to return directly.
//   - Profile-specific isolation is ensured by namespacing prefs by profile ID.
//
// MATCHING PRIORITY:
//   lookupExact:    normalized string equality (like MealMemory exact known foods)
//   lookupTemplate: keyword-based partial match with confidence ≥ 0.88

class PersonalNutritionMemory {
  PersonalNutritionMemory._();
  static final PersonalNutritionMemory instance = PersonalNutritionMemory._();

  static const _prefKey = 'personal_nutrition_memory_v1';

  // User-added custom overrides (editable at runtime)
  final _userOverrides = <String, _PersonalEntry>{};
  bool _initialized = false;
  String? _ownerUserId;

  String get _currentPrefKey => _ownerUserId != null ? '${_prefKey}_$_ownerUserId' : _prefKey;

  // ── Init ──────────────────────────────────────────────────────────────────

  /// Load for specific authenticated user
  Future<void> initForUser(String userId, {SharedPreferences? prefsOverride}) async {
    _ownerUserId = userId;
    _initialized = false;
    // Never carry another account's overrides into this load.
    _userOverrides.clear();
    await init(prefsOverride: prefsOverride);
  }

  /// Flush in-memory state without deleting persisted disk stores
  void clearMemory() {
    _userOverrides.clear();
    _initialized = false;
    _ownerUserId = null;
  }

  Future<void> init({SharedPreferences? prefsOverride}) async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = prefsOverride ?? await SharedPreferences.getInstance();
      final raw   = ScopedPrefs.getString(prefs, _prefKey, _ownerUserId);
      if (raw != null) {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in map.entries) {
          _userOverrides[e.key] = _PersonalEntry.fromJson(
              e.value as Map<String, dynamic>);
        }
      }
      _ownerUserId ??= prefs.getString('cached_owner_user_id_v1');
    } catch (_) {
      _userOverrides.clear();
      _ownerUserId = null;
    }
    _debugLog('[PersonalMemory] initialized, '
               '${_userOverrides.length} user overrides '
               '(owner: $_ownerUserId, key: $_currentPrefKey)');
  }

  /// Internal ownership synchronization method called only by PersistenceService.
  void setOwnerId(String userId) {
    _ownerUserId = userId;
    _debugLog('[PersonalMemory] 🔒 cached owner ID synchronized to: $userId');
  }

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Step 1: exact normalized match against built-in defaults + user overrides.
  NutritionResult? lookupExact(String rawInput) {
    final key = _normalize(rawInput);

    // User overrides: FAIL CLOSED — guard must be ready and own current user
    if (NutritionHydrationGuard.instance.isReadyForCurrentUser) {
      final currentUserId = NutritionHydrationGuard.instance.currentUserId;
      if (_ownerUserId != null && _ownerUserId == currentUserId) {
        final override = _userOverrides[key];
        if (override != null) {
          _debugLog('[PersonalMemory] ✅ EXACT USER OVERRIDE: "$key"');
          return override.toResult(source: 'personal_exact');
        }
      } else {
        _debugLog('[PersonalMemory] ⛔ OWNERSHIP MISMATCH at cache layer: '
            'cache owned by $_ownerUserId, current user is $currentUserId');
      }
    } else {
      _debugLog('[PersonalMemory] 🔒 guard not ready, skipping user overrides for "$key"');
    }

    return null;
  }

  /// Step 2: keyword-based template lookup for partial / phrased matches.
  /// Returns only when confidence is high (≥ 0.88) — cautious by design.
  NutritionResult? lookupTemplate(String rawInput) {
    final lc = rawInput.toLowerCase();

    // User overrides (fuzzy): FAIL CLOSED — guard must be ready and own current user
    if (NutritionHydrationGuard.instance.isReadyForCurrentUser) {
      final currentUserId = NutritionHydrationGuard.instance.currentUserId;
      if (_ownerUserId != null && _ownerUserId == currentUserId) {
        for (final entry in _userOverrides.values) {
          if (entry.keywords.isNotEmpty &&
              _allKeywordsMatch(lc, entry.keywords)) {
            _debugLog('[PersonalMemory] ✅ FUZZY USER OVERRIDE: '
                       '"${entry.label}" (keywords: ${entry.keywords})');
            return entry.toResult(source: 'personal_template');
          }
        }
      } else {
        _debugLog('[PersonalMemory] ⛔ OWNERSHIP MISMATCH at cache layer: '
            'cache owned by $_ownerUserId, current user is $currentUserId');
      }
    } else {
      _debugLog('[PersonalMemory] 🔒 guard not ready, skipping user override fuzzy lookup');
    }

    return null;
  }

  /// Add or update a user-defined food override. Persisted immediately.
  Future<void> saveOverride({
    required String rawInput,
    required String label,
    required double kcal,
    required double protein,
    double? carbohydrates,
    double? fat,
    double? fiber,
    List<String> keywords = const [],
  }) async {
    final key = _normalize(rawInput);
    _userOverrides[key] = _PersonalEntry(
      label:    label,
      kcal:     kcal,
      protein:  protein,
      carbohydrates: carbohydrates,
      fat:      fat,
      fiber:    fiber,
      keywords: keywords,
    );
    _ownerUserId = NutritionHydrationGuard.instance.currentUserId;
    await _persist();
    _debugLog('[PersonalMemory] saved override: "$key" → ${kcal.toInt()} kcal');
  }

  Future<void> deleteOverride(String rawInput) async {
    _userOverrides.remove(_normalize(rawInput));
    await _persist();
  }

  /// This person's own saved foods. FAIL CLOSED like the lookups.
  List<Map<String, dynamic>> get allUserOverrides {
    if (!NutritionHydrationGuard.instance.isReadyForCurrentUser) return const [];
    if (_ownerUserId != NutritionHydrationGuard.instance.currentUserId) return const [];
    return _userOverrides.values.map((e) => e.toJson()).toList(growable: false);
  }

  /// Keys of this person's own saved foods (used as spelling vocabulary).
  /// FAIL CLOSED: empty unless this account's memory is the one loaded.
  List<String> get allTemplateKeys {
    if (!NutritionHydrationGuard.instance.isReadyForCurrentUser) return const [];
    if (_ownerUserId != NutritionHydrationGuard.instance.currentUserId) return const [];
    return _userOverrides.keys.toList();
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────

  /// Wipe all user-added overrides from memory and SharedPreferences.
  /// Called during logout (step 2 of the account switch sequence).
  /// After this call:
  ///   - _userOverrides is empty
  ///   - _initialized is false (next init() re-reads clean prefs)
  ///   - personal_nutrition_memory_v1 pref key is removed
  Future<void> clearAll() async {
    _userOverrides.clear();
    _initialized = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_currentPrefKey);
      await prefs.remove(_prefKey);
    } catch (_) {}
    _ownerUserId = null;
    _debugLog('[PersonalMemory] 🗑️  clearAll() complete, user overrides wiped');
  }

  // ── Internals ─────────────────────────────────────────────────────────────

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = <String, dynamic>{
        for (final e in _userOverrides.entries) e.key: e.value.toJson(),
      };
      await prefs.setString(_currentPrefKey, jsonEncode(data));
      if (_ownerUserId == null) {
        await prefs.setString(_prefKey, jsonEncode(data));
      }
    } catch (_) {}
  }

  static bool _allKeywordsMatch(String rawInput, List<String> keywords) {
    if (keywords.isEmpty) return false;
    
    final lc = rawInput.toLowerCase();
    if (!keywords.every(lc.contains)) return false;

    // F1 fuzzy matching to prevent greedy hijacking
    // (e.g. "1 scoop whey with 150g tofu" matching the "1 scoop whey" template and dropping tofu)
    final inputTokens = _normalize(rawInput).split(' ')..removeWhere((t) => t.isEmpty);
    if (inputTokens.isEmpty) return false;

    int matchCount = 0;
    for (final k in keywords) {
      if (inputTokens.any((t) => t == k || t.contains(k) || k.contains(t))) {
        matchCount++;
      }
    }

    final recall = matchCount / keywords.length;
    final precision = matchCount / inputTokens.length;

    double f1 = 0;
    if (precision + recall > 0) {
      f1 = 2 * (precision * recall) / (precision + recall);
    }
    
    // We require an F1 score >= 0.85
    return f1 >= 0.85;
  }

  static String _normalize(String input) => input
      .toLowerCase()
      .replaceAll(RegExp(r"[',.!?\-+&]"), '')
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty && !_filler.contains(t))
      .join(' ')
      .trim();

  static const _filler = {'and', 'with', 'some', 'a', 'an', 'of', 'the'};

  static NutritionResult _makeResult({
    required String label,
    required double kcal,
    required double protein,
    required String source,
    double? carbohydrates,
    double? fat,
    double? fiber,
  }) {
    final cal = NutrientRange(min: kcal, max: kcal);
    final pro = NutrientRange(min: protein, max: protein);
    final carbs = carbohydrates != null
        ? NutrientRange(min: carbohydrates, max: carbohydrates)
        : NutritionResult.estimateCarbsLocally(kcal, protein, label);
    final f = fat != null
        ? NutrientRange(min: fat, max: fat)
        : NutritionResult.estimateFatLocally(kcal, protein, label);
    final fib = fiber != null
        ? NutrientRange(min: fiber, max: fiber)
        : NutritionResult.estimateFiberLocally(kcal, label);

    final score = NutritionResult.calculateLocalQualityScore(
      kcal,
      protein,
      label,
      fat: f.mid,
      fiber: fib.mid,
    );

    return NutritionResult(
      canonicalMeal: label,
      items: [
        NutritionItem(
          name: label,
          quantity: 1,
          unit: 'serving',
          estimated: false,
          mode: EstimationMode.packagedKnown,
          calories: cal,
          protein: pro,
          carbohydrates: carbs,
          fat: f,
          fiber: fib,
        ),
      ],
      calories: cal,
      protein: pro,
      carbohydrates: carbs,
      fat: f,
      fiber: fib,
      confidence: 0.97,
      warnings: const [],
      source: source,
      createdAt: DateTime.now(),
      mealQualityScore: score,
      mealQualityExplanation: NutritionResult.getLocalQualityExplanation(score, label),
      mealQualityPositive: NutritionResult.getLocalQualityPositive(score, label),
      mealQualityImprovement: NutritionResult.getLocalQualityImprovement(score, label),
    ).normalizedUncertainty();
  }
}

// ─── _PersonalEntry ───────────────────────────────────────────────────────────

class _PersonalEntry {
  final String       label;
  final double       kcal;
  final double       protein;
  final double?      carbohydrates;
  final double?      fat;
  final double?      fiber;
  final List<String> keywords; // all must match for fuzzy lookup

  const _PersonalEntry({
    required this.label,
    required this.kcal,
    required this.protein,
    this.carbohydrates,
    this.fat,
    this.fiber,
    this.keywords = const [],
  });

  NutritionResult toResult({required String source}) =>
      PersonalNutritionMemory._makeResult(
        label: label,
        kcal: kcal,
        protein: protein,
        source: source,
        carbohydrates: carbohydrates,
        fat: fat,
        fiber: fiber,
      );

  Map<String, dynamic> toJson() => {
    'label':    label,
    'kcal':     kcal,
    'protein':  protein,
    if (carbohydrates != null) 'carbohydrates': carbohydrates,
    if (fat != null) 'fat': fat,
    if (fiber != null) 'fiber': fiber,
    'keywords': keywords,
  };

  factory _PersonalEntry.fromJson(Map<String, dynamic> j) => _PersonalEntry(
    label:    j['label']   as String? ?? '',
    kcal:     (j['kcal']   as num?)?.toDouble() ?? 0,
    protein:  (j['protein'] as num?)?.toDouble() ?? 0,
    carbohydrates: (j['carbohydrates'] as num?)?.toDouble(),
    fat:      (j['fat'] as num?)?.toDouble(),
    fiber:    (j['fiber'] as num?)?.toDouble(),
    keywords: List<String>.from(j['keywords'] as List? ?? []),
  );
}
