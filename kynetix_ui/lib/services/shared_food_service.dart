import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Logging in this file is debug-only: release builds skip the console I/O.
void _debugLog(String? message) {
  if (kDebugMode) debugPrint(message);
}

/// One food on the global food list: its numbers per one [unit], as the
/// first person to log it logged them.
class SharedFood {
  final String key;
  final String unit;
  final double kcal;
  final double protein;
  final double? carbs;
  final double? fat;
  final double? fiber;

  /// How many accounts the numbers come from (always 1 for the global list:
  /// its first logger).
  final int contributors;

  const SharedFood({
    required this.key,
    required this.unit,
    required this.kcal,
    required this.protein,
    this.carbs,
    this.fat,
    this.fiber,
    this.contributors = 1,
  });

  /// A row from `shared_food_numbers`, or null when it is unusable.
  static SharedFood? fromRow(Map<String, dynamic> j) {
    double? n(String k) {
      final v = (j[k] as num?)?.toDouble();
      return v == null || !v.isFinite || v < 0 ? null : v;
    }

    final key = j['food_key'] as String? ?? j['key'] as String? ?? '';
    final unit = j['unit'] as String? ?? '';
    final kcal = n('kcal');
    final protein = n('protein');
    if (key.isEmpty || unit.isEmpty || kcal == null || kcal <= 0 || protein == null) return null;
    return SharedFood(
      key: key,
      unit: SharedFoodService.unitKey(unit),
      kcal: kcal,
      protein: protein,
      carbs: n('carbs'),
      fat: n('fat'),
      fiber: n('fiber'),
      contributors: (j['contributors'] as num?)?.toInt() ?? 1,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'unit': unit,
        'kcal': kcal,
        'protein': protein,
        if (carbs != null) 'carbs': carbs,
        if (fat != null) 'fat': fat,
        if (fiber != null) 'fiber': fiber,
        'contributors': contributors,
      };
}

class _Entry {
  final List<SharedFood> foods;
  final DateTime at;
  const _Entry(this.foods, this.at);

  Map<String, dynamic> toJson() => {
        'at': at.toIso8601String(),
        'foods': [for (final f in foods) f.toJson()],
      };

  static _Entry? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final at = DateTime.tryParse(raw['at'] as String? ?? '');
    final list = raw['foods'];
    if (at == null || list is! List) return null;
    return _Entry([
      for (final f in list)
        if (f is Map<String, dynamic>) ?SharedFood.fromRow(f),
    ], at);
  }
}

/// The global food list: one set of numbers per food, every account can
/// draw on. When someone logs a food that is not on the list yet, the server
/// adds it with the numbers they logged (a day_logs trigger, see
/// supabase/migrations/20261220180000_shared_foods_global_list.sql); once a
/// food is on the list its numbers never change, so an edit someone makes
/// stays in their own food memory. The owner's foods were put on the list on
/// 2026-12-20.
///
/// Macros only. What the app suggests while someone types (the "Remembered"
/// list) is built from that person's own logs and saved foods, never from
/// this. Only numbers come back (never who logged a food); teen accounts
/// never add to the list.
///
/// The pipeline asks once per meal for the foods nobody on the phone knows
/// ([prefetch]), after the person's own memory and the curated tables, then
/// reads the answers synchronously ([lookup]). Answers are cached on the
/// device (a week, a miss for 12 hours) and kept usable offline for 60 days.
/// The cache holds food names this phone looked up, so it is cleared at
/// sign-out like the barcode cache.
class SharedFoodService {
  SharedFoodService._();
  static final SharedFoodService instance = SharedFoodService._();

  // Bump the version whenever what the server serves changes, so answers
  // cached under the old rules are dropped. v1 and v2 were medians of
  // people's saved numbers; v3 is the global food list.
  static const prefsKey = 'shared_food_numbers_cache_v3';
  static const _retiredPrefsKeys = ['shared_food_numbers_cache_v1', 'shared_food_numbers_cache_v2'];
  static const maxKeysPerCall = 50;
  static const freshFor = Duration(days: 7);
  static const missFreshFor = Duration(hours: 12);
  static const usableFor = Duration(days: 60);
  static const maxCachedKeys = 800;
  static const defaultTimeout = Duration(seconds: 3);

  final Map<String, _Entry> _cache = {};
  final Map<String, Future<void>> _inFlight = {};
  // The disk cache is read once. A flag, not a kept Future: a finished future
  // is never awaited again (a future belongs to the zone that made it, and a
  // later zone, such as the next widget test's, may never run its callbacks).
  bool _loaded = false;
  Future<void>? _loading;
  bool _saving = false;
  bool _saveAgain = false;
  int _generation = 0;

  /// Replaces the server call in tests.
  @visibleForTesting
  Future<List<SharedFood>> Function(List<String> keys)? fetcherOverride;

  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  // ── Matching ──────────────────────────────────────────────────────────────

  static const _cosmetic = {
    'fresh', 'boiled', 'cooked', 'raw', 'plain', 'simple',
    'homemade', 'home', 'made', 'a', 'an', 'the', 'of',
  };

  /// The pooling key for a food name. MUST stay identical to the server's
  /// `public.food_key`: lower case, apostrophes dropped, split on anything
  /// but a-z and 0-9, cosmetic words dropped, a plural "s" dropped from words
  /// longer than 3 letters not ending in "ss", joined with no space.
  /// "Goat life oats" and "goatlife oats" are both `goatlifeoat`.
  static String keyFor(String name) {
    final lc = name.toLowerCase().replaceAll(RegExp("['’`]"), '');
    final b = StringBuffer();
    for (final t in lc.split(RegExp(r'[^a-z0-9]+'))) {
      if (t.isEmpty || _cosmetic.contains(t)) continue;
      b.write(t.length > 3 && t.endsWith('s') && !t.endsWith('ss') ? t.substring(0, t.length - 1) : t);
    }
    return b.toString();
  }

  static bool _validKey(String k) => k.length >= 2 && k.length <= 80;

  static const _gramUnits = {
    'g', 'gm', 'gms', 'gram', 'grams', 'kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms',
  };
  static const _mlUnits = {
    'ml', 'mls', 'milliliter', 'milliliters', 'millilitre', 'millilitres',
    'l', 'ltr', 'liter', 'liters', 'litre', 'litres',
  };

  /// The unit as the server pools it (same rules as the migration).
  static String unitKey(String unit) {
    final r = unit.trim().toLowerCase();
    final u = r.isEmpty ? 'serving' : r;
    if (_gramUnits.contains(u)) return 'g';
    if (_mlUnits.contains(u)) return 'ml';
    if (u == 'pc' || u == 'pcs') return 'piece';
    if (u.length > 3 && u.endsWith('s') && !u.endsWith('ss')) return u.substring(0, u.length - 1);
    return u;
  }

  /// Whether numbers saved per [stored] can be scaled to an amount in
  /// [typed]. Stricter than for a person's own foods: grams with grams,
  /// millilitres with millilitres, a unit with itself, and a bare count
  /// ("2 jalebi", the parser's "serving") with pieces. "1 scoop" numbers are
  /// never used for "2 tbsp".
  static bool unitsMatch(String stored, String typed) {
    final s = unitKey(stored);
    final t = unitKey(typed);
    if (s == t) return true;
    const count = {'serving', 'piece'};
    return count.contains(s) && count.contains(t);
  }

  // ── Reads ─────────────────────────────────────────────────────────────────

  /// The pooled numbers for [name] in a unit that fits [typedUnit], from the
  /// cache (call [prefetch] first). The same unit wins over a merely
  /// compatible one, then the most accounts.
  SharedFood? lookup(String name, String typedUnit) {
    final want = unitKey(typedUnit);
    SharedFood? best;
    var bestExact = false;
    for (final f in foodsFor(name)) {
      if (!unitsMatch(f.unit, typedUnit)) continue;
      final exact = f.unit == want;
      if (best == null ||
          (exact && !bestExact) ||
          (exact == bestExact && f.contributors > best.contributors)) {
        best = f;
        bestExact = exact;
      }
    }
    return best;
  }

  /// Every cached unit of pooled numbers for [name] (empty when none, or
  /// when the answer is older than [usableFor]). For a curry the pipeline
  /// picks the one in a curry measure itself, whatever unit was typed.
  List<SharedFood> foodsFor(String name) {
    final key = keyFor(name);
    if (!_validKey(key)) return const [];
    final e = _cache[key];
    if (e == null || clock().difference(e.at) > usableFor) return const [];
    return e.foods;
  }

  /// Fetches pooled numbers for [names] that are not cached (or are stale),
  /// in one call of at most [maxKeysPerCall]. Never throws: offline, signed
  /// out, or a server error just leaves the cache as it was.
  Future<void> prefetch(Iterable<String> names, {Duration timeout = defaultTimeout}) async {
    // Taken before any await: a sign-out from here on voids this call.
    final generation = _generation;
    await _ensureLoaded();
    if (generation != _generation) return;
    final now = clock();
    final wanted = <String>{};
    final waits = <Future<void>>[];
    for (final n in names) {
      final k = keyFor(n);
      if (!_validKey(k) || wanted.contains(k)) continue;
      final e = _cache[k];
      if (e != null && now.difference(e.at) < (e.foods.isEmpty ? missFreshFor : freshFor)) continue;
      final running = _inFlight[k];
      if (running != null) {
        waits.add(running);
        continue;
      }
      wanted.add(k);
      if (wanted.length >= maxKeysPerCall) break;
    }
    if (wanted.isEmpty) {
      if (waits.isNotEmpty) await Future.wait(waits);
      return;
    }
    final keys = wanted.toList(growable: false);
    final run = _fetchAndStore(keys, timeout, generation);
    for (final k in keys) {
      _inFlight[k] = run;
    }
    try {
      await Future.wait([run, ...waits]);
    } finally {
      for (final k in keys) {
        if (identical(_inFlight[k], run)) _inFlight.remove(k);
      }
    }
  }

  Future<void> _fetchAndStore(List<String> keys, Duration timeout, int generation) async {
    try {
      final foods = await _fetch(keys).timeout(timeout);
      // Signed out (cache cleared) while the call was out: drop the answer.
      if (generation != _generation) return;
      final at = clock();
      final byKey = <String, List<SharedFood>>{for (final k in keys) k: <SharedFood>[]};
      for (final f in foods) {
        byKey[f.key]?.add(f);
      }
      byKey.forEach((k, v) => _cache[k] = _Entry(List.unmodifiable(v), at));
      _prune();
      _save().ignore();
    } catch (e) {
      _debugLog('[SharedFood] lookup skipped: $e');
    }
  }

  Future<List<SharedFood>> _fetch(List<String> keys) async {
    final override = fetcherOverride;
    if (override != null) return override(keys);
    final client = Supabase.instance.client;
    // Signed out: an error (not an empty answer), so nothing is cached as a
    // miss and the next signed-in lookup asks again.
    if (client.auth.currentUser == null) throw StateError('signed out');
    final rows = await client.rpc('shared_food_numbers', params: {'p_keys': keys});
    if (rows is! List) return const [];
    return [
      for (final r in rows)
        if (r is Map<String, dynamic>) ?SharedFood.fromRow(r),
    ];
  }

  // ── Cache ─────────────────────────────────────────────────────────────────

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final running = _loading;
    if (running != null) return running;
    final load = _load();
    _loading = load;
    try {
      await load;
    } finally {
      if (identical(_loading, load)) {
        _loading = null;
        _loaded = true;
      }
    }
  }

  Future<void> _load() async {
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final old in _retiredPrefsKeys) {
        if (prefs.containsKey(old)) await prefs.remove(old);
      }
      final raw = prefs.getString(prefsKey);
      if (raw == null || generation != _generation) return;
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      map.forEach((k, v) {
        if (_cache.containsKey(k) || !_validKey(k)) return; // memory is newer
        final e = _Entry.fromJson(v);
        if (e != null) _cache[k] = e;
      });
    } catch (e) {
      _debugLog('[SharedFood] cache unreadable, starting empty: $e');
    }
  }

  void _prune() {
    if (_cache.length <= maxCachedKeys) return;
    final byAge = _cache.entries.toList()..sort((a, b) => b.value.at.compareTo(a.value.at));
    for (final e in byAge.skip(maxCachedKeys)) {
      _cache.remove(e.key);
    }
  }

  Future<void> _save() async {
    if (_saving) {
      _saveAgain = true;
      return;
    }
    _saving = true;
    try {
      do {
        _saveAgain = false;
        final generation = _generation;
        final data = jsonEncode({for (final e in _cache.entries) e.key: e.value.toJson()});
        final prefs = await SharedPreferences.getInstance();
        if (generation != _generation) return; // cleared meanwhile
        await prefs.setString(prefsKey, data);
      } while (_saveAgain);
    } catch (e) {
      _debugLog('[SharedFood] cache not saved: $e');
    } finally {
      _saving = false;
    }
  }

  /// Forgets every cached answer, in memory and on disk (sign-out: the cache
  /// shows which foods this phone looked up).
  Future<void> clearCache() async {
    _generation++;
    _cache.clear();
    _inFlight.clear();
    // Nothing left on disk to read back.
    _loaded = true;
    _loading = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(prefsKey);
      for (final old in _retiredPrefsKeys) {
        await prefs.remove(old);
      }
    } catch (_) {}
  }

  /// Drops the in-memory cache and test hooks so the next use reloads from
  /// disk (tests).
  @visibleForTesting
  void resetForTesting() {
    _generation++;
    _cache.clear();
    _inFlight.clear();
    _loaded = false;
    _loading = null;
    fetcherOverride = null;
    clock = DateTime.now;
  }

  /// Puts pooled numbers for [name] straight into the cache (tests).
  @visibleForTesting
  void seedForTesting(String name, List<SharedFood> foods, {DateTime? at}) {
    _loaded = true;
    _cache[keyFor(name)] = _Entry(List.unmodifiable(foods), at ?? clock());
  }
}

/// Whether this account adds the foods it logs to the global food list
/// (Settings > Privacy & legal; `profiles.share_foods` on the server). On by
/// default. The meal editor reads it to mark logged foods "share"; the server
/// only adds marked foods and also checks the column, so switching it off
/// works here at once and on every device once it reaches the server. Off
/// wins: a "no" given by email (set on the server) turns it off here too.
class FoodSharingPreference {
  FoodSharingPreference._();
  static final FoodSharingPreference instance = FoodSharingPreference._();

  static const _prefKey = 'share_foods_v1';

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);
  String? _user;

  /// Replaces the server round trip (tests). Return null for "no answer".
  @visibleForTesting
  Future<bool?> Function(String userId)? readOverride;
  @visibleForTesting
  Future<bool> Function(String userId, bool on)? writeOverride;

  Future<void> loadForUser(String userId, {SharedPreferences? prefsOverride}) async {
    _user = userId;
    final prefs = prefsOverride ?? await SharedPreferences.getInstance();
    enabled.value = prefs.getBool('${_prefKey}_$userId') ?? true;
    _reconcile(userId, prefs).ignore();
  }

  /// Brings this phone and the server to the same answer: off wins.
  Future<void> _reconcile(String userId, SharedPreferences prefs) async {
    final server = await _read(userId);
    if (_user != userId || server == null) return;
    if (!server && enabled.value) {
      enabled.value = false;
      await prefs.setBool('${_prefKey}_$userId', false);
    } else if (server && !enabled.value) {
      await _write(userId, false);
    }
  }

  /// Switches sharing on or off for the signed-in account. Saved on this
  /// phone at once; returns whether the server has it too (it is sent again
  /// at the next sign-in if not).
  Future<bool> set(bool on) async {
    final user = _user;
    if (user == null) return false;
    enabled.value = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('${_prefKey}_$user', on);
    return _write(user, on);
  }

  Future<bool?> _read(String userId) async {
    try {
      final o = readOverride;
      if (o != null) return await o(userId);
      final row = await Supabase.instance.client
          .from('profiles')
          .select('share_foods')
          .eq('id', userId)
          .maybeSingle()
          .timeout(const Duration(seconds: 20));
      final v = row?['share_foods'];
      return v is bool ? v : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _write(String userId, bool on) async {
    try {
      final o = writeOverride;
      if (o != null) return await o(userId, on);
      await Supabase.instance.client
          .from('profiles')
          .update({'share_foods': on})
          .eq('id', userId)
          .timeout(const Duration(seconds: 20));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Sign-out: back to the default until the next account loads its own.
  void clear() {
    _user = null;
    enabled.value = true;
  }
}
