import 'package:flutter/foundation.dart';
import 'package:health/health.dart';

// ─── WeightReading ───────────────────────────────────────────────────

/// A single weight measurement from Health Connect.
class WeightReading {
  final double   kg;          // body mass in kilograms
  final DateTime recordedAt;  // local time of the measurement
  final String   source;      // source app package name

  const WeightReading({
    required this.kg,
    required this.recordedAt,
    required this.source,
  });
}

// ─── HealthDailyRecord ───────────────────────────────────────────────

/// A daily step log from Health Connect.
class HealthDailyRecord {
  final DateTime date;
  final double steps;
  final bool usedByKynetix;

  const HealthDailyRecord({
    required this.date,
    required this.steps,
    required this.usedByKynetix,
  });
}

// ─── WeightQualityReport ─────────────────────────────────────────────

/// Data-quality assessment for a set of [WeightReading]s.
///
/// Used by Kyno to decide how confidently it can reason about weight trends.
/// If quality is poor, Kyno should avoid strong weight-based recommendations.
class WeightQualityReport {
  /// Total deduplicated readings in the 90-day window.
  final int totalReadings;

  /// Readings within the last 7 days.
  final int readingsLast7d;

  /// Readings within the last 30 days.
  final int readingsLast30d;

  /// Largest gap between consecutive readings (null when < 2 readings).
  final Duration? largestGapBetweenReadings;

  /// Age of the most recent reading from now.
  final Duration staleness;

  /// Whether the most recent reading is older than 7 days.
  bool get isStale => staleness.inDays > 7;

  /// True when there are at least 2 readings within 30 days — minimum
  /// needed for a meaningful trend.
  bool get hasSufficientTrendData => readingsLast30d >= 2;

  /// Qualitative confidence label for prompt injection.
  /// high   → ≥4 readings in 30d, not stale, gap < 14d
  /// medium → ≥2 readings in 30d but sparse or mildly stale
  /// low    → insufficient or stale data
  String get confidenceLabel {
    if (!hasSufficientTrendData || isStale) return 'low';
    if (readingsLast30d >= 4 &&
        (largestGapBetweenReadings == null ||
            largestGapBetweenReadings!.inDays < 14)) {
      return 'high';
    }
    return 'medium';
  }

  const WeightQualityReport({
    required this.totalReadings,
    required this.readingsLast7d,
    required this.readingsLast30d,
    required this.largestGapBetweenReadings,
    required this.staleness,
  });
}

// ─── WeightContext ────────────────────────────────────────────────────

/// Compact weight summary passed to Kyno.
///
/// Contains only the scalar fields needed for coaching reasoning plus a
/// quality report that gates how confidently the AI should rely on the data.
/// Raw weight history is NEVER serialised into prompts.
class WeightContext {
  final double?            latestWeightKg;
  final double?            smoothedWeightKg; // 7-day rolling average
  final double?            projectedWeight30dKg; // 30-day projection
  final String?            monthlyRecommendation; // recommendation message
  final double?            delta7dKg;
  final double?            delta30dKg;

  /// 'gaining' | 'losing' | 'stable' | 'unknown'
  final String             trendDirection;

  final WeightQualityReport quality;

  const WeightContext({
    required this.latestWeightKg,
    required this.smoothedWeightKg,
    required this.projectedWeight30dKg,
    required this.monthlyRecommendation,
    required this.delta7dKg,
    required this.delta30dKg,
    required this.trendDirection,
    required this.quality,
  });

  // ── Factory ─────────────────────────────────────────────────────────

  /// Builds a [WeightContext] from a list of deduplicated readings
  /// (most-recent-first, as returned by [HealthService.syncWeight]).
  ///
  /// Returns null when the list is empty — the caller should omit the
  /// weight block from the prompt entirely.
  static WeightContext? fromHistory(List<WeightReading> history, {String? goal}) {
    if (history.isEmpty) return null;

    final now    = DateTime.now();
    final latest = history.first;

    // ── 7-day rolling average (smoothed weight) ─────────────────────
    final latestDate = latest.recordedAt;
    final cutoff7dWindow = latestDate.subtract(const Duration(days: 7));
    final recentReadings = history.where((r) => r.recordedAt.isAfter(cutoff7dWindow) || r.recordedAt.isAtSameMomentAs(cutoff7dWindow)).toList();
    final smoothedWeight = recentReadings.isNotEmpty 
        ? recentReadings.map((r) => r.kg).reduce((a, b) => a + b) / recentReadings.length
        : latest.kg;

    // ── Deltas ──────────────────────────────────────────────────────
    double? delta7d;
    double? delta30d;

    if (history.length >= 2) {
      final cut7d  = latest.recordedAt.subtract(const Duration(days: 8));
      final cut30d = latest.recordedAt.subtract(const Duration(days: 31));

      // First reading OLDER than the cutoff is the reference point.
      final ref7d  = history.firstWhere(
        (r) => r.recordedAt.isBefore(cut7d),
        orElse: () => history.last,
      );
      final ref30d = history.firstWhere(
        (r) => r.recordedAt.isBefore(cut30d),
        orElse: () => history.last,
      );

      if (ref7d  != history.first) delta7d  = latest.kg - ref7d.kg;
      if (ref30d != history.first) delta30d = latest.kg - ref30d.kg;
    }

    // ── Trend direction ─────────────────────────────────────────────
    // Prefer the 7-day delta for recency; fall back to 30-day.
    final primaryDelta = delta7d ?? delta30d;
    final trendDirection = switch (primaryDelta) {
      null                          => 'unknown',
      double d when d < -0.3        => 'losing',
      double d when d >  0.3        => 'gaining',
      _                             => 'stable',
    };

    // ── Projections & Recommendations ────────────────────────────────
    double? projectedWeight30d;
    double monthlyRate = 0.0;
    bool hasActualTrend = false;

    if (delta30d != null) {
      monthlyRate = delta30d;
      hasActualTrend = true;
    } else if (delta7d != null) {
      monthlyRate = delta7d * 4.28;
      hasActualTrend = true;
    }

    if (hasActualTrend) {
      projectedWeight30d = smoothedWeight + monthlyRate;
    } else {
      if (goal != null) {
        if (goal.contains('Fat Loss') || goal.contains('Cut')) {
          projectedWeight30d = smoothedWeight - 2.0;
        } else if (goal.contains('Recomposition')) {
          projectedWeight30d = smoothedWeight - 0.8;
        } else if (goal.contains('Lean Bulk')) {
          projectedWeight30d = smoothedWeight + 0.8;
        } else if (goal.contains('Bulk') || goal.contains('Gain')) {
          projectedWeight30d = smoothedWeight + 1.6;
        } else {
          projectedWeight30d = smoothedWeight;
        }
      } else {
        projectedWeight30d = smoothedWeight;
      }
    }

    String recommendation;
    if (hasActualTrend && goal != null) {
      if (goal.contains('Fat Loss') || goal.contains('Cut') || goal.contains('Recomposition')) {
        if (monthlyRate < -0.2) {
          recommendation = 'At your current rate of change (${monthlyRate.toStringAsFixed(1)} kg/month), you are successfully in a deficit. Keep calories and activity stable.';
        } else {
          recommendation = 'Weight is stable or increasing (${monthlyRate.toStringAsFixed(1)} kg/month). To continue fat loss, consider reducing daily target by 100 kcal or increasing steps.';
        }
      } else if (goal.contains('Lean Bulk') || goal.contains('Bulk') || goal.contains('Gain')) {
        if (monthlyRate > 0.2) {
          recommendation = 'At your current rate of change (+${monthlyRate.toStringAsFixed(1)} kg/month), you are building muscle. Keep training hard.';
        } else {
          recommendation = 'Weight is stable or decreasing (${monthlyRate.toStringAsFixed(1)} kg/month). To support muscle growth, consider increasing daily calories by 150 kcal.';
        }
      } else {
        if (monthlyRate.abs() <= 0.5) {
          recommendation = 'Your weight is perfectly stable (${monthlyRate.toStringAsFixed(1)} kg/month). Maintenance target is dialed in!';
        } else {
          recommendation = 'Weight is shifting (${monthlyRate.toStringAsFixed(1)} kg/month). Consider adjusting calories slightly to remain stable.';
        }
      }
    } else {
      recommendation = 'Weigh in at least twice a week to establish a reliable smoothed weight trend.';
    }

    // ── Quality report ──────────────────────────────────────────────
    final r7d  = history.where(
        (r) => r.recordedAt.isAfter(now.subtract(const Duration(days: 7)))).length;
    final r30d = history.where(
        (r) => r.recordedAt.isAfter(now.subtract(const Duration(days: 30)))).length;

    Duration? largestGap;
    for (var i = 0; i < history.length - 1; i++) {
      final gap = history[i].recordedAt.difference(history[i + 1].recordedAt).abs();
      if (largestGap == null || gap > largestGap) largestGap = gap;
    }

    final quality = WeightQualityReport(
      totalReadings:            history.length,
      readingsLast7d:           r7d,
      readingsLast30d:          r30d,
      largestGapBetweenReadings: largestGap,
      staleness:                now.difference(latest.recordedAt),
    );

    return WeightContext(
      latestWeightKg: latest.kg,
      smoothedWeightKg: smoothedWeight,
      projectedWeight30dKg: projectedWeight30d,
      monthlyRecommendation: recommendation,
      delta7dKg:      delta7d,
      delta30dKg:     delta30d,
      trendDirection: trendDirection,
      quality:        quality,
    );
  }

  // ── Compact prompt string ────────────────────────────────────────────

  /// Produces a short, multi-line block for injection into the Kyno system
  /// prompt. Raw history is never included — only computed scalars.
  String toPromptString() {
    final q = quality;
    final buf = StringBuffer();

    buf.writeln('WEIGHT CONTEXT (confidence: ${q.confidenceLabel})');
    if (latestWeightKg != null) {
      buf.writeln('- Current weight: ${latestWeightKg!.toStringAsFixed(1)} kg');
    }
    if (smoothedWeightKg != null) {
      buf.writeln('- Smoothed (7d rolling avg): ${smoothedWeightKg!.toStringAsFixed(1)} kg');
    }
    if (projectedWeight30dKg != null) {
      buf.writeln('- 30d projection: ${projectedWeight30dKg!.toStringAsFixed(1)} kg');
    }
    if (monthlyRecommendation != null) {
      buf.writeln('- Coach Tip: $monthlyRecommendation');
    }
    if (delta7dKg != null) {
      final sign = delta7dKg! >= 0 ? '+' : '';
      buf.writeln('- 7-day change: $sign${delta7dKg!.toStringAsFixed(1)} kg ($trendDirection)');
    } else {
      buf.writeln('- 7-day change: insufficient data ($trendDirection)');
    }
    if (delta30dKg != null) {
      final sign = delta30dKg! >= 0 ? '+' : '';
      buf.writeln('- 30-day change: $sign${delta30dKg!.toStringAsFixed(1)} kg');
    }

    final stalenessLabel = q.staleness.inDays == 0
        ? 'today'
        : '${q.staleness.inDays}d ago';
    buf.writeln(
      '- Data: ${q.readingsLast30d} readings over 30d, latest $stalenessLabel',
    );

    if (q.confidenceLabel == 'low') {
      buf.write(
        'NOTE: Weight data is sparse or stale. '
        'Avoid strong weight-based recommendations.',
      );
    } else if (q.confidenceLabel == 'medium') {
      buf.write(
        'NOTE: Weight data is moderate quality. '
        'Use trend direction as a signal, not a precise measure.',
      );
    }

    return buf.toString().trim();
  }
}

// ─── Activity tiers ───────────────────────────────────────────────────────────

enum ActivityTier {
  sedentary, // < 4 000 steps
  light,     // 4 000 – 7 000
  moderate,  // 7 000 – 10 000
  active,    // 10 000 – 13 000
  veryActive; // 13 000+

  String get displayName => switch (this) {
        ActivityTier.sedentary  => 'Sedentary',
        ActivityTier.light      => 'Light',
        ActivityTier.moderate   => 'Moderate',
        ActivityTier.active     => 'Active',
        ActivityTier.veryActive => 'Very Active',
      };

  String get emoji => switch (this) {
        ActivityTier.sedentary  => '🪑',
        ActivityTier.light      => '🚶',
        ActivityTier.moderate   => '🏃',
        ActivityTier.active     => '⚡',
        ActivityTier.veryActive => '🔥',
      };
}

ActivityTier _tierFromSteps(double steps) {
  if (steps < 4000)  return ActivityTier.sedentary;
  if (steps < 7000)  return ActivityTier.light;
  if (steps < 10000) return ActivityTier.moderate;
  if (steps < 13000) return ActivityTier.active;
  return ActivityTier.veryActive;
}

// ─── Result ───────────────────────────────────────────────────────────────────

class HealthSyncResult {
  /// Per-day step counts for the last 14 completed days (most recent first).
  /// Null if not enough data was available.
  final List<double>? dailySteps14d;

  /// Per-day step counts for days D-1 to D-30 (all 30 completed days,
  /// inclusive of the most-recent 14-day window). Null if unavailable.
  final List<double>? dailySteps30d;

  /// List of structured daily records for the 30-day query window.
  final List<HealthDailyRecord>? dailyRecords;

  /// Simple 7-day average (winsorized, displayed in logs).
  final double?       averageDailySteps7d;

  /// Weighted average: 70% from 14d data, 30% from 30d data.
  /// This is the primary signal passed to the TDEE engine.
  final double?       effectiveAverageSteps;

  /// Simple 14-day average (displayed in UI).
  final double?       averageDailySteps14d;

  /// Simple 30-day average (displayed in UI).
  final double?       averageDailySteps30d;

  /// 14-day average step count (arithmetic mean of available days).
  ///
  /// Named for historical reasons — this was previously intended to store a
  /// median but now stores the plain mean. The effective average ([effectiveAverageSteps])
  /// is the primary signal used by the calorie engine.
  final double?       medianDailySteps14d;

  /// Weight readings from the last 90 days (most recent first).
  /// Null if weight permission was not granted or no data is available.
  final List<WeightReading>? weightHistory;

  final ActivityTier  activityTier;
  final DateTime      syncedAt;
  final String?       error;

  const HealthSyncResult({
    this.dailySteps14d,
    this.dailySteps30d,
    this.dailyRecords,
    this.averageDailySteps7d,
    this.effectiveAverageSteps,
    this.averageDailySteps14d,
    this.averageDailySteps30d,
    this.medianDailySteps14d,
    this.weightHistory,
    this.activityTier = ActivityTier.sedentary,
    required this.syncedAt,
    this.error,
  });

  bool get hasData  => effectiveAverageSteps != null;
  bool get hasError => error != null;

  /// Latest weight reading, or null if none available.
  WeightReading? get latestWeight =>
      (weightHistory != null && weightHistory!.isNotEmpty)
          ? weightHistory!.first
          : null;

  /// Weight delta over the last 7 days (negative = lost weight).
  /// Returns null when fewer than 2 readings within 8 days exist.
  double? get weightDelta7d {
    final history = weightHistory;
    if (history == null || history.length < 2) return null;
    final now = latestWeight!.recordedAt;
    final cutoff = now.subtract(const Duration(days: 8));
    final recent = history.where((r) => r.recordedAt.isAfter(cutoff)).toList();
    if (recent.length < 2) return null;
    return recent.first.kg - recent.last.kg;
  }

  /// Weight delta over the last 30 days (negative = lost weight).
  /// Returns null when fewer than 2 readings within 31 days exist.
  double? get weightDelta30d {
    final history = weightHistory;
    if (history == null || history.length < 2) return null;
    final now = latestWeight!.recordedAt;
    final cutoff = now.subtract(const Duration(days: 31));
    final older = history.lastWhere(
        (r) => r.recordedAt.isAfter(cutoff),
        orElse: () => history.last,
    );
    return latestWeight!.kg - older.kg;
  }

  /// Science-based step-to-calorie offset vs a 7,000-step sedentary baseline.
  ///
  /// Formula: kcal ≈ steps × (bodyWeight_kg × strideKm × metFactor)
  ///   = steps × (bodyWeight_kg × 0.00075 × 0.55)
  ///   = steps × (bodyWeight_kg × 0.000413)
  ///   • At 65 kg: 0.0268 kcal/step (validated against doubly-labelled water studies)
  ///   • Baseline is 7,000 steps (≈280 kcal for 65 kg) — typical desk person
  ///   • The offset is how many MORE or FEWER calories vs baseline
  ///
  /// Because we don't know user weight here, we use a conservative 65 kg proxy.
  /// The engine uses the actual user weight (see NutritionTargetEngine._stepCorrectionKcal).
  int get stepCalorieOffsetAt65kg {
    final steps = effectiveAverageSteps;
    if (steps == null) return 0;
    const baseline = 7000.0;
    const kcalPerStep = 0.0268; // 65 kg × 0.00075 km/step × 0.55 kcal/kg/km
    return ((steps - baseline) * kcalPerStep).round();
  }
}

// ─── Service ──────────────────────────────────────────────────────────────────

enum HealthAvailability {
  available,
  needsInstallOrUpdate,
  unsupported,
}

class HealthService {
  static final HealthService _instance = HealthService._();
  factory HealthService() => _instance;
  HealthService._();

  final _health = Health();

  static Future<void>? _configureFuture;

  /// Configures the health plugin once. Kicked off after the first frame (it
  /// is not needed to draw anything) and awaited by every call that talks to
  /// Health Connect / HealthKit, so nothing reaches the plugin unconfigured.
  /// Never throws: a failed configure leaves the calls to fail closed.
  static Future<void> ensureConfigured() {
    return _configureFuture ??= Health().configure().catchError((Object e) {
      debugPrint('[HealthService] configure failed: $e');
    });
  }

  Future<Health> get _configured async {
    await ensureConfigured();
    return _health;
  }

  HealthSyncResult? lastSyncResult;

  /// Forgets the last Health Connect read (steps, weight, sleep) at sign out,
  /// so the next account's targets never use this person's numbers.
  void clearMemory() {
    lastSyncResult = null;
  }

  static const _stepTypes       = [HealthDataType.STEPS];
  static const _stepPermissions = [HealthDataAccess.READ];
  static const _weightTypes       = [HealthDataType.WEIGHT];
  static const _weightPermissions = [HealthDataAccess.READ];
  static const _sleepTypes       = [HealthDataType.SLEEP_SESSION];
  static const _sleepPermissions = [HealthDataAccess.READ];
  static const _hrvTypes         = [HealthDataType.HEART_RATE_VARIABILITY_RMSSD];
  static const _hrvPermissions   = [HealthDataAccess.READ];

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Checks Health Connect status on Android (installed, needs install/update, or unsupported).
  Future<HealthAvailability> checkAvailability() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final status = await (await _configured).getHealthConnectSdkStatus();
        if (status == HealthConnectSdkStatus.sdkAvailable) {
          return HealthAvailability.available;
        } else if (status == HealthConnectSdkStatus.sdkUnavailableProviderUpdateRequired) {
          return HealthAvailability.needsInstallOrUpdate;
        } else {
          return HealthAvailability.unsupported;
        }
      } catch (e) {
        debugPrint('[HealthService] checkAvailability error: $e');
        return HealthAvailability.needsInstallOrUpdate;
      }
    }
    return HealthAvailability.available;
  }

  /// Directs the user to Google Play to install or update Health Connect.
  Future<void> installHealthConnect() async {
    try {
      await (await _configured).installHealthConnect();
    } catch (e) {
      debugPrint('[HealthService] installHealthConnect error: $e');
    }
  }

  Future<bool> isAvailable() async {
    final status = await checkAvailability();
    return status == HealthAvailability.available;
  }

  Future<bool> hasPermission() async {
    try {
      final granted = await (await _configured).hasPermissions(_stepTypes, permissions: _stepPermissions);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestPermission() async {
    try {
      final availability = await checkAvailability();
      if (availability != HealthAvailability.available) {
        if (availability == HealthAvailability.needsInstallOrUpdate) {
          await installHealthConnect();
        }
        return false;
      }
      final granted = await (await _configured).requestAuthorization(_stepTypes, permissions: _stepPermissions);
      if (granted) return true;
      return await hasPermission();
    } catch (e) {
      debugPrint('[HealthService] requestPermission error: $e');
      return false;
    }
  }

  /// Returns true if weight (BODY_MASS) permission has been granted.
  Future<bool> hasWeightPermission() async {
    try {
      final granted = await (await _configured).hasPermissions(_weightTypes, permissions: _weightPermissions);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// Requests permission to read BODY_MASS from Health Connect.
  /// Handled separately from steps so a weight denial does not block step sync.
  Future<bool> requestWeightPermission() async {
    try {
      return await (await _configured).requestAuthorization(_weightTypes, permissions: _weightPermissions);
    } catch (_) {
      return false;
    }
  }

  /// Returns true if sleep permission has been granted.
  Future<bool> hasSleepPermission() async {
    try {
      final granted = await (await _configured).hasPermissions(_sleepTypes, permissions: _sleepPermissions);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// Requests permission to read sleep data from Health Connect.
  Future<bool> requestSleepPermission() async {
    try {
      return await (await _configured).requestAuthorization(_sleepTypes, permissions: _sleepPermissions);
    } catch (_) {
      return false;
    }
  }

  /// Returns true if HRV permission has been granted.
  Future<bool> hasHrvPermission() async {
    try {
      final granted = await (await _configured).hasPermissions(_hrvTypes, permissions: _hrvPermissions);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// Requests permission to read HRV data from Health Connect.
  Future<bool> requestHrvPermission() async {
    try {
      return await (await _configured).requestAuthorization(_hrvTypes, permissions: _hrvPermissions);
    } catch (_) {
      return false;
    }
  }

  /// Reads 30 days of step history and returns a rich [HealthSyncResult].
  ///
  /// Data collection strategy:
  ///   1. Asks Health Connect for one de-duplicated total per calendar day for
  ///      the last 30 COMPLETED days (yesterday back to D-30; today is partial
  ///      and would drag the average down).
  ///   2. Drops wear-gap days (< [minWornDaySteps], e.g. phone left on a desk)
  ///      and failed reads — they are not real activity.
  ///   3. Averages the remaining days of the latest 7 / 14 / 30 completed days
  ///      (see [computeStepStats]) plus a recency-weighted effective average.
  ///
  /// Timezone note: [DateTime.now()] returns the device's local time.
  /// [getTotalStepsInInterval] passes DateTime objects to Health Connect, which
  /// on Android API ≥26 correctly interprets them as local time. No UTC
  /// conversion is needed on the client side.
  ///
  /// Never throws — errors are captured in result.error.
  Future<HealthSyncResult> sync() async {
    final now = DateTime.now();

    try {
      final hasPerm = await hasPermission();
      if (!hasPerm) {
        return HealthSyncResult(
          syncedAt: now,
          error: 'Permission not granted. Tap Connect to authorise.',
        );
      }

      // Anchor on yesterday midnight — today is partial, would skew averages low.
      // DateTime(y, m, d) produces local midnight, which is correct.
      final todayStart = DateTime(now.year, now.month, now.day);


      // ── Parallel fetch for 30 days using native aggregation ───────────────
      // We must use getTotalStepsInInterval because it leverages Health Connect's
      // native deduplication. getHealthDataFromTypes returns overlapping raw points
      // from multiple apps, causing massively inflated step counts.
      // We run them in parallel to avoid slow sequential loops.
      final daysToFetch = 30;
      // Calendar arithmetic (not 24h Durations) so DST / travel days still
      // map to true local midnights.
      DateTime dayAt(int offset) =>
          DateTime(todayStart.year, todayStart.month, todayStart.day - offset);
      final health = await _configured;
      final stepFutures = List.generate(daysToFetch, (i) {
        final dayStart = dayAt(i + 1);
        final dayEnd   = dayAt(i);
        return health.getTotalStepsInInterval(dayStart, dayEnd).catchError((_) => null);
      });

      final results = await Future.wait(stepFutures);

      // ── Per-day records (most recent = index 0) ──────────────────────────
      final List<HealthDailyRecord> dailyRecords = [];
      for (int i = 0; i < daysToFetch; i++) {
        final raw = results[i]?.toDouble();
        dailyRecords.add(HealthDailyRecord(
          date: dayAt(i + 1),
          steps: raw ?? 0.0,
          usedByKynetix: raw != null && raw >= minWornDaySteps,
        ));
      }

      final stats = computeStepStats(
        results.map((v) => v?.toDouble()).toList(),
      );
      final last14 = stats.days14;
      final last30 = stats.days30;

      // Require at least 1 usable day to complete sync
      if (last14.isEmpty && last30.isEmpty) {
        return HealthSyncResult(
          syncedAt: now,
          error: 'No step data available. Verify your Health Connect settings.',
        );
      }

      final avg7 = stats.avg7;
      final avg14 = stats.avg14;
      final avg30 = stats.avg30;
      final effective = stats.effective;

      final result = HealthSyncResult(
        dailySteps14d:        last14.isEmpty ? null : last14,
        dailySteps30d:        last30.isEmpty ? null : last30,
        dailyRecords:         dailyRecords,
        averageDailySteps7d:  avg7,
        effectiveAverageSteps: effective,
        averageDailySteps14d:  avg14,
        averageDailySteps30d:  avg30,
        medianDailySteps14d:   avg14, // stores avg14; median not implemented
        activityTier: effective != null
            ? _tierFromSteps(effective)
            : ActivityTier.sedentary,
        syncedAt: now,
      );
      lastSyncResult = result;
      return result;
    } catch (e) {
      final failResult = HealthSyncResult(
        syncedAt: now,
        error: 'Sync failed: ${e.toString().split('\n').first}',
      );
      lastSyncResult = failResult;
      return failResult;
    }
  }

  // ── Weight sync ──────────────────────────────────────────────────────────────────

  /// Fetches up to 90 days of body mass (weight) data from Health Connect.
  ///
  /// Returns a list of [WeightReading] sorted most-recent-first.
  ///
  /// Deduplication: readings within 2 minutes of each other are collapsed
  /// to the later one (protects against apps writing duplicate readings).
  ///
  /// Returns an empty list if permission is not granted or no data exists.
  /// Never throws.
  Future<List<WeightReading>> syncWeight() async {
    try {
      final hasPerm = await hasWeightPermission();
      if (!hasPerm) return [];

      final now      = DateTime.now();
      final start    = now.subtract(const Duration(days: 90));

      final points = await (await _configured).getHealthDataFromTypes(
        types:     _weightTypes,
        startTime: start,
        endTime:   now,
      );

      if (points.isEmpty) return [];

      // Filter WEIGHT data in KILOGRAM only.
      final kgPoints = points.where((p) =>
          p.type == HealthDataType.WEIGHT &&
          p.unit == HealthDataUnit.KILOGRAM,
      ).toList();

      if (kgPoints.isEmpty) return [];

      // Sort descending by date (most recent first).
      kgPoints.sort((a, b) => b.dateFrom.compareTo(a.dateFrom));

      // Deduplicate: collapse readings within 2 minutes of each other.
      final readings = <WeightReading>[];
      DateTime? lastKept;
      for (final p in kgPoints) {
        final ts  = p.dateFrom;
        final val = (p.value as NumericHealthValue).numericValue.toDouble();
        if (val <= 0 || val > 300) continue; // sanity guard
        if (lastKept != null &&
            lastKept.difference(ts).abs() < const Duration(minutes: 2)) {
          continue; // duplicate within 2-minute window
        }
        readings.add(WeightReading(
          kg:         val,
          recordedAt: ts.toLocal(),
          source:     p.sourceName,
        ));
        lastKept = ts;
      }

      return readings;
    } catch (_) {
      return [];
    }
  }

  /// Fetches the last 7 days of sleep and HRV RMSSD data from Health Connect.
  ///
  /// Returns a Map containing:
  ///   - 'sleep_hours': double? (the most recent night's sleep duration in hours)
  ///   - 'hrv_rmssd': double? (the most recent night's HRV in ms)
  ///   - 'hrv_baseline': double? (the average HRV of the last 7 days in ms)
  Future<Map<String, double?>> syncSleepAndHrv() async {
    final now = DateTime.now();
    final start = now.subtract(const Duration(days: 7));

    double? latestSleep;
    double? latestHrv;
    double? hrvBaseline;

    try {
      final hasSleep = await hasSleepPermission();
      if (hasSleep) {
        final sleepPoints = await (await _configured).getHealthDataFromTypes(
          types: _sleepTypes,
          startTime: start,
          endTime: now,
        );

        if (sleepPoints.isNotEmpty) {
          // Sort by date descending (most recent first)
          sleepPoints.sort((a, b) => b.dateFrom.compareTo(a.dateFrom));
          // Take the most recent session's duration
          final latestPoint = sleepPoints.first;
          final duration = latestPoint.dateTo.difference(latestPoint.dateFrom);
          latestSleep = duration.inMinutes / 60.0;
        }
      }
    } catch (_) {}

    try {
      final hasHrv = await hasHrvPermission();
      if (hasHrv) {
        final hrvPoints = await (await _configured).getHealthDataFromTypes(
          types: _hrvTypes,
          startTime: start,
          endTime: now,
        );

        if (hrvPoints.isNotEmpty) {
          hrvPoints.sort((a, b) => b.dateFrom.compareTo(a.dateFrom));
          final List<double> values = [];
          for (final p in hrvPoints) {
            if (p.value is NumericHealthValue) {
              final val = (p.value as NumericHealthValue).numericValue.toDouble();
              if (val > 0) {
                values.add(val);
              }
            }
          }

          if (values.isNotEmpty) {
            latestHrv = values.first;
            final sum = values.fold<double>(0.0, (a, b) => a + b);
            hrvBaseline = sum / values.length;
          }
        }
      }
    } catch (_) {}

    return {
      'sleep_hours': latestSleep,
      'hrv_rmssd': latestHrv,
      'hrv_baseline': hrvBaseline,
    };
  }

}


// ─── Step statistics (pure, unit-tested) ─────────────────────────────────────

/// Days below this are treated as "phone/watch not worn" and left out of
/// averages — a 40-step day is missing data, not a rest day.
const double minWornDaySteps = 500;

/// Averages over the latest completed days.
class StepStats {
  const StepStats({
    required this.days7,
    required this.days14,
    required this.days30,
    required this.avg7,
    required this.avg14,
    required this.avg30,
    required this.effective,
  });

  /// Usable day totals within each window (most recent first).
  final List<double> days7, days14, days30;
  final double? avg7, avg14, avg30;

  /// Recency-weighted signal for the calorie engine:
  /// 70% latest-14-day mean + 30% latest-30-day mean.
  final double? effective;
}

/// [dailyTotals] holds one entry per completed day, index 0 = yesterday.
/// `null` = the read failed. Days under [minWornDaySteps] are excluded.
StepStats computeStepStats(List<double?> dailyTotals) {
  final d7 = <double>[], d14 = <double>[], d30 = <double>[];
  for (var i = 0; i < dailyTotals.length && i < 30; i++) {
    final v = dailyTotals[i];
    if (v == null || v < minWornDaySteps) continue;
    if (i < 7) d7.add(v);
    if (i < 14) d14.add(v);
    d30.add(v);
  }
  // Whole steps, as displayed.
  double? mean(List<double> xs) =>
      xs.isEmpty ? null : (xs.reduce((a, b) => a + b) / xs.length).roundToDouble();
  final a7 = mean(d7), a14 = mean(d14), a30 = mean(d30);
  final eff = (a14 != null && a30 != null) ? a14 * 0.70 + a30 * 0.30 : (a14 ?? a30);
  return StepStats(
    days7: d7, days14: d14, days30: d30,
    avg7: a7, avg14: a14, avg30: a30, effective: eff,
  );
}
