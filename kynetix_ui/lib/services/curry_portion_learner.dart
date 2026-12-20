import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/indian_curry_table.dart' show CurryFamily;
import 'internal/scoped_prefs.dart';
import 'nutrition_hydration_guard.dart';

/// Learns how much curry THIS person really eats with their roti and rice.
///
/// The eater type (carb first, balanced, curry first) is a coarse starting
/// point. When the person corrects the amount of a curry the app sized for
/// them ("dal 70 g" changed to "dal 120 g"), the ratio typed / sized is folded
/// into a per curry family scale (dal and kadhi learn together, dry sabzis
/// together, and so on). Future meals are sized by eater type times that
/// scale, so the app converges on how they actually eat.
///
/// Guard rails:
///   • a family is applied only after [minSamples] corrections, so one odd
///     meal never changes anything;
///   • each correction moves the scale by [alpha] (an exponential average),
///     and the scale stays within [minScale]..[maxScale];
///   • per account ([ScopedPrefs]), FAIL CLOSED: nothing is applied unless
///     this account's data is the one loaded.
class CurryPortionLearner {
  CurryPortionLearner._();
  static final CurryPortionLearner instance = CurryPortionLearner._();

  static const prefKey = 'curry_portion_scale_v1';
  static const minSamples = 2;
  static const alpha = 0.35;
  static const minScale = 0.6;
  static const maxScale = 1.8;

  /// A single correction is clamped to this range before it is averaged in,
  /// so a typo ("dal 700 g") cannot swing the scale.
  static const _minRatio = 0.4;
  static const _maxRatio = 2.5;

  final Map<CurryFamily, ({double scale, int samples})> _byFamily = {};
  String? _userId;

  Future<void> initForUser(String userId, {SharedPreferences? prefsOverride}) async {
    _userId = userId;
    _byFamily.clear();
    try {
      final prefs = prefsOverride ?? await SharedPreferences.getInstance();
      if (_userId != userId) return;
      final raw = ScopedPrefs.getString(prefs, prefKey, userId);
      if (raw == null) return;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      for (final e in map.entries) {
        final family = CurryFamily.values.where((f) => f.name == e.key).firstOrNull;
        final v = e.value;
        if (family == null || v is! Map) continue;
        final scale = (v['scale'] as num?)?.toDouble();
        final samples = (v['samples'] as num?)?.toInt() ?? 0;
        if (scale == null || !scale.isFinite) continue;
        _byFamily[family] = (scale: scale.clamp(minScale, maxScale).toDouble(), samples: samples);
      }
    } catch (e) {
      debugPrint('[CurryPortionLearner] load skipped: $e');
      _byFamily.clear();
    }
  }

  void clearMemory() {
    _byFamily.clear();
    _userId = null;
  }

  bool get _readable =>
      _userId != null &&
      NutritionHydrationGuard.instance.isReadyForCurrentUser &&
      NutritionHydrationGuard.instance.currentUserId == _userId;

  /// Scales to apply, per family with enough corrections.
  Map<CurryFamily, double> get scales {
    if (!_readable) return const {};
    return {
      for (final e in _byFamily.entries)
        if (e.value.samples >= minSamples) e.key: e.value.scale,
    };
  }

  /// Corrections recorded for [family] (for display and tests).
  int samplesFor(CurryFamily family) => _readable ? (_byFamily[family]?.samples ?? 0) : 0;

  /// The person changed a sized curry from [sizedGrams] to [typedGrams].
  Future<void> record(CurryFamily family, {required double sizedGrams, required double typedGrams}) async {
    if (!_readable) return;
    if (!sizedGrams.isFinite || !typedGrams.isFinite || sizedGrams <= 0 || typedGrams <= 0) return;
    final ratio = (typedGrams / sizedGrams).clamp(_minRatio, _maxRatio).toDouble();
    final prev = _byFamily[family];
    final scale = prev == null ? ratio : prev.scale + alpha * (ratio - prev.scale);
    _byFamily[family] = (
      scale: scale.clamp(minScale, maxScale).toDouble(),
      samples: (prev?.samples ?? 0) + 1,
    );
    await _persist();
  }

  Future<void> _persist() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ScopedPrefs.key(prefKey, userId),
        jsonEncode({
          for (final e in _byFamily.entries) e.key.name: {'scale': e.value.scale, 'samples': e.value.samples},
        }),
      );
    } catch (e) {
      debugPrint('[CurryPortionLearner] save failed: $e');
    }
  }
}
