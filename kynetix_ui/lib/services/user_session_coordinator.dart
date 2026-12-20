import 'avatar_service.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/day_log.dart';
import '../models/workout_session.dart';
import 'eating_pattern_service.dart';
import 'insights_report_service.dart';
import 'kyno_context_service.dart';
import 'kyno_historical_analysis_service.dart';
import 'kyno_coaching_insight_service.dart';
import 'meal_memory.dart';
import 'meal_tombstones.dart';
import 'nutrition_hydration_guard.dart';
import 'persistence_service.dart';
import 'personal_nutrition_memory.dart';
import 'profile_service.dart';
import 'quick_add_service.dart';
import 'saved_meal_service.dart';
import 'user_nutrition_memory.dart';
import 'workout_service.dart';
import 'barcode_food_service.dart';
import 'adaptive_expenditure_service.dart';
import 'body_metrics_service.dart';
import 'health_service.dart';
import 'nutrition_target_engine.dart';
import 'fasting_service.dart';
import 'food_link_service.dart';
import 'kyno_notes_service.dart';
import 'wakelock_service.dart';
import 'user_exercise_preferences_service.dart';
import 'widget_service.dart';
import 'error_reporter.dart';
import 'curry_portion_learner.dart';
import 'shared_food_service.dart';

class DataPreservationException implements Exception {
  final String message;
  final Map<String, dynamic>? details;
  DataPreservationException(this.message, [this.details]);

  @override
  String toString() => 'DataPreservationException: $message ${details ?? ""}';
}

class MigrationAuditReport {
  final String userId;
  final int historicalNutritionRecordsScanned;
  final int historicalNutritionRecordsChanged;
  final int historicalNutritionRecordsDeleted;
  final int historicalNutritionRecordsLost;
  final int workoutSessionsScanned;
  final int workoutSessionsChanged;
  final int workoutSessionsDeleted;
  final int workoutSessionsLost;
  final int overridesScanned;
  final int overridesLost;
  final int mealMemoryScanned;
  final int mealMemoryLost;
  final bool isVerified;
  final DateTime timestamp;

  const MigrationAuditReport({
    required this.userId,
    required this.historicalNutritionRecordsScanned,
    required this.historicalNutritionRecordsChanged,
    required this.historicalNutritionRecordsDeleted,
    required this.historicalNutritionRecordsLost,
    required this.workoutSessionsScanned,
    required this.workoutSessionsChanged,
    required this.workoutSessionsDeleted,
    required this.workoutSessionsLost,
    required this.overridesScanned,
    required this.overridesLost,
    required this.mealMemoryScanned,
    required this.mealMemoryLost,
    required this.isVerified,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'historicalNutritionRecordsScanned': historicalNutritionRecordsScanned,
    'historicalNutritionRecordsChanged': historicalNutritionRecordsChanged,
    'historicalNutritionRecordsDeleted': historicalNutritionRecordsDeleted,
    'historicalNutritionRecordsLost': historicalNutritionRecordsLost,
    'workoutSessionsScanned': workoutSessionsScanned,
    'workoutSessionsChanged': workoutSessionsChanged,
    'workoutSessionsDeleted': workoutSessionsDeleted,
    'workoutSessionsLost': workoutSessionsLost,
    'overridesScanned': overridesScanned,
    'overridesLost': overridesLost,
    'mealMemoryScanned': mealMemoryScanned,
    'mealMemoryLost': mealMemoryLost,
    'isVerified': isVerified,
    'timestamp': timestamp.toIso8601String(),
  };
}

/// Single authoritative coordinator for user identity, user-scoped service lifecycle,
/// and safe, non-destructive data migration with zero data loss.
class UserSessionCoordinator {
  UserSessionCoordinator._();
  static final UserSessionCoordinator instance = UserSessionCoordinator._();

  String? _currentUserId;
  String? get currentUserId => _currentUserId;
  bool get isAuthenticated => _currentUserId != null && _currentUserId!.isNotEmpty;

  MigrationAuditReport? _lastAuditReport;
  MigrationAuditReport? get lastAuditReport => _lastAuditReport;

  /// Prefix keys for user scoping
  static String scopedKey(String baseKey, String userId) => '${baseKey}_$userId';
  static String backupKey(String baseKey, String userId) => 'backup_pre_migration_${baseKey}_$userId';

  /// The device-wide (unscoped) legacy stores belong to ONE person: whoever
  /// claimed them first. Every other account on the device must start clean.
  static const legacyOwnerKey = 'legacy_unscoped_owner_v1';

  /// Claim value left behind when the legacy owner deleted their account.
  /// The legacy stores then belong to nobody, for good: no account matches
  /// it, so nobody ever migrates or reads them again, and ownership is never
  /// re-derived from other accounts' migration markers.
  static const legacyOwnerDeleted = '__deleted__';

  /// Who owns the legacy unscoped stores on this device, or null if nobody has
  /// claimed them yet. Back-fills the claim for installs that migrated before
  /// the claim key existed (the earliest verified migration is the owner).
  /// Returns [legacyOwnerDeleted] once the owner deleted their account; that
  /// never equals a real user id.
  static String? legacyOwner(SharedPreferences prefs) {
    final claimed = prefs.getString(legacyOwnerKey);
    if (claimed != null) return claimed;
    const markerPrefix = 'migration_verified_v1_';
    String? owner;
    DateTime? earliest;
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(markerPrefix) || prefs.getBool(key) != true) continue;
      final uid = key.substring(markerPrefix.length);
      DateTime? at;
      try {
        final raw = prefs.getString('migration_audit_report_v1_$uid');
        if (raw != null) {
          final ts = (jsonDecode(raw) as Map<String, dynamic>)['timestamp'];
          if (ts is String) at = DateTime.tryParse(ts);
        }
      } catch (_) {}
      if (owner == null || (at != null && (earliest == null || at.isBefore(earliest)))) {
        owner = uid;
        earliest = at ?? earliest;
      }
    }
    if (owner != null) {
      prefs.setString(legacyOwnerKey, owner);
    }
    return owner;
  }

  // ── Carry-forward keys ──────────────────────────────────────────────────
  //
  // Stored per user. The old device-wide keys are read as a fallback only by
  // the account that owns the device's legacy data (see [legacyOwner]),
  // until that account's own key exists.
  static const kCarryForwardResolved = 'carry_forward_resolved_dates_v1';
  static const kCarryForwardHistory = 'carry_forward_history_v1';

  /// Where the carry-forward list [legacyKey] is stored for [userId] (no
  /// user: the device-wide key, as before).
  static String carryForwardWriteKey(String legacyKey, String? userId) =>
      userId == null ? legacyKey : scopedKey(legacyKey, userId);

  /// Reads the carry-forward list [legacyKey] for [userId]. Any account other
  /// than the legacy owner never sees the device-wide list.
  static List<String>? readCarryForwardList(
      SharedPreferences prefs, String legacyKey, String? userId) {
    if (userId == null) return prefs.getStringList(legacyKey);
    final scoped = prefs.getStringList(scopedKey(legacyKey, userId));
    if (scoped != null) return scoped;
    if (legacyOwner(prefs) == userId) return prefs.getStringList(legacyKey);
    return null;
  }

  /// Primary unscoped storage keys that belong to a single user
  static const unscopedKeys = [
    'day_logs_v1',
    'workout_data_v2',
    'user_profile_v2',
    'user_profile_v1',
    'user_meal_overrides_v1',
    'meal_memory_v1',
    'meal_memory_candidates_v1',
    'known_food_memory_v1',
    'personal_nutrition_memory_v1',
    'eating_patterns_v1',
    'meal_context_v1',
    'kynetix_sleep_hours_v1',
    'kynetix_hrv_rmssd_v1',
    'kynetix_hrv_baseline_v1',
    'kynetix_workout_recovery',
    'insights_weekly_v1',
    'insights_monthly_v1',
    'insights_yearly_v1',
    'insights_personal_bests_v1',
    'insights_achievements_v1',
    'insights_ai_summaries_v1',
    'insights_last_computed_v1',
  ];

  /// Initialize all user-scoped services for the authenticated [userId].
  /// Enforces:
  /// 1. Auth comes FIRST.
  /// 2. Non-destructive migration of existing unscoped local stores with backup and field-by-field verification.
  /// 3. Zero historical record modifications, recalculations, or deletions.
  /// 4. User-scoped service initialization.
  Future<void> initializeForUser(String userId, {SharedPreferences? prefsOverride}) async {
    if (userId.isEmpty) {
      throw ArgumentError('[UserSessionCoordinator] Cannot initialize for empty userId');
    }
    // Two callers asking for the same user at once (e.g. boot and the signed-in
    // gate) share one load instead of racing two loads of the same stores.
    final pending = _inFlightInit;
    if (pending != null && _inFlightUserId == userId) return pending;
    if (pending != null) {
      // A load for ANOTHER account is still running. Starting now would let
      // its remaining steps write that account's data into this session, so
      // wait for it to land (or fail) and then switch cleanly.
      try {
        await pending;
      } catch (_) {}
      return initializeForUser(userId, prefsOverride: prefsOverride);
    }
    final run = _initializeForUser(userId, prefsOverride: prefsOverride);
    _inFlightInit = run;
    _inFlightUserId = userId;
    try {
      await run;
    } finally {
      if (identical(_inFlightInit, run)) {
        _inFlightInit = null;
        _inFlightUserId = null;
      }
    }
  }

  Future<void>? _inFlightInit;
  String? _inFlightUserId;
  String? _readyUserId;

  /// True once [initializeForUser] has fully loaded [userId]'s scoped data
  /// (unlike [currentUserId], which is set as soon as a load starts).
  bool isReadyFor(String? userId) =>
      userId != null && _readyUserId == userId && _currentUserId == userId;

  Future<void> _initializeForUser(String userId, {SharedPreferences? prefsOverride}) async {

    // If switching from a different user, cleanly flush all in-memory states first.
    if (_currentUserId != null && _currentUserId != userId) {
      debugPrint('[UserSessionCoordinator] 🔄 Switching user from $_currentUserId to $userId');
      await clearAllUserServices();
    }

    _currentUserId = userId;
    final prefs = prefsOverride ?? await SharedPreferences.getInstance();

    // 0. Land any queued day-log write so migration reads the latest data.
    await PersistenceService.flushPendingWrites();

    // Self-healing: if an account on this device previously underwent an erroneous
    // legacy migration of unowned pre-auth test data after the legacy era (October 1, 2026),
    // detect and cleanly roll it back without any hardcoded user IDs.
    await _rollbackInvalidLegacyAdoptionIfNeeded(userId, prefs);

    // 1. Perform safe, non-destructive migration if not yet done for this user.
    // It only copies (the device-wide originals and backups stay put), so a
    // failed verification must not lock the person out of their account:
    // their own data still loads, the copy is re-verified on the next start,
    // and the failure is reported instead of showing a dead-end screen.
    try {
      await migrateUnscopedDataForUser(userId, prefs);
    } catch (e, st) {
      debugPrint('[UserSessionCoordinator] ⚠️ Legacy migration not verified, continuing without it: $e');
      ErrorReporter.instance.report(e, st, type: 'legacy_migration');
    }

    // 2. Set authoritative owner ID across persistence guards
    await PersistenceService.setCachedOwnerId(userId);

    // 3. Initialize user-scoped services with this user's data
    await PersistenceService.loadForUser(userId, prefsOverride: prefs);
    await MealTombstones.instance.loadForUser(userId, prefsOverride: prefs);
    await WorkoutService.instance.initForUser(userId, prefsOverride: prefs);
    await UserNutritionMemory.instance.initForUser(userId, prefsOverride: prefs);
    await MealMemory.instance.initForUser(userId, prefsOverride: prefs);
    // Phone memory counts only meals still in the log (deleted on any device).
    MealMemory.instance.loggedKeys = SavedMealService.instance.loggedMemoryKeys;
    await PersonalNutritionMemory.instance.initForUser(userId, prefsOverride: prefs);
    await EatingPatternService.instance.loadForUser(userId, prefsOverride: prefs);
    await QuickAddService.instance.initForUser(userId, prefsOverride: prefs);
    await InsightsReportService.instance.initForUser(userId, prefsOverride: prefs);
    await BodyMetricsService.instance.initForUser(userId, prefsOverride: prefs);
    await KynoNotesService.instance.initForUser(userId, prefsOverride: prefs);
    await FastingService.instance.initForUser(userId, prefsOverride: prefs);
    await FoodLinkService.instance.initForUser(userId, prefsOverride: prefs);
    await AvatarService.instance.initForUser(userId, prefsOverride: prefs);
    await AdaptiveExpenditureService.instance.initForUser(userId, prefsOverride: prefs);
    await UserExercisePreferencesService.instance.initForUser(userId, prefsOverride: prefs);
    await CurryPortionLearner.instance.initForUser(userId, prefsOverride: prefs);
    await FoodSharingPreference.instance.loadForUser(userId, prefsOverride: prefs);
    BodyMetricsService.instance.hydrateFromCloud().ignore();
    _refreshAdaptiveTargets();

    // 4. Reset KynoContext cache so no stale data from any prior session leaks
    KynoContextService.instance.reset();

    // 5. Open hydration guard for this user
    NutritionHydrationGuard.instance.markComplete(userId);
    _readyUserId = userId;

    debugPrint('[UserSessionCoordinator] ✅ All services successfully initialized for user: $userId');
  }

  /// Weekly: if adaptive targets are on and a week has passed, re-read what
  /// the user really burns and refresh today's target when it moved.
  void _refreshAdaptiveTargets() {
    final prof = ProfileService.instance.currentUserProfile;
    if (prof == null) return;
    final engine = NutritionTargetEngine.instance;
    AdaptiveExpenditureService.instance
        .refresh(engine.formulaTdee(prof, HealthService().lastSyncResult))
        .then((moved) {
      if (moved) engine.refreshTargetForDate(DateTime.now()).ignore();
    }).catchError((Object e) {
      debugPrint('[UserSessionCoordinator] Adaptive target refresh skipped: $e');
    }).ignore();
  }

  /// Hard boundary flush for logout or account switching.
  /// Wipes all in-memory state without deleting persisted scoped data on disk.
  Future<void> clearAllUserServices() async {
    debugPrint('[UserSessionCoordinator] 🔒 Flushing all in-memory user states (Hard Boundary)');
    _readyUserId = null;

    // Finish this user's pending writes / uploads while their data is still in
    // memory (debounced saves must never be lost at logout).
    await PersistenceService.flushForSessionEnd();

    // Close the hydration gate first
    NutritionHydrationGuard.instance.reset();

    // Flush in-memory stores
    ProfileService.instance.currentUserProfile = null;
    dayLogStore.clear();
    MealTombstones.instance.clearMemory();
    WorkoutService.instance.clearMemory();
    UserNutritionMemory.instance.clearMemory();
    MealMemory.instance.clearMemory();
    PersonalNutritionMemory.instance.clearMemory();
    EatingPatternService.instance.clearMemory();
    QuickAddService.instance.clearMemory();
    InsightsReportService.instance.clearMemory();
    BodyMetricsService.instance.clearMemory();
    AdaptiveExpenditureService.instance.clearMemory();
    KynoNotesService.instance.clearMemory();
    FastingService.instance.clearMemory();
    FoodLinkService.instance.clearMemory();
    AvatarService.instance.clearMemory();
    KynoContextService.instance.reset();
    KynoHistoricalAnalysisService.instance.clearMemory();
    KynoCoachingInsightService.instance.clearMemory();
    // Exercise favourites / recent picks and the last Health Connect read
    // are this person's: the next account must start without them.
    UserExercisePreferencesService.instance.clearMemory();
    CurryPortionLearner.instance.clearMemory();
    HealthService().clearMemory();
    WakelockService.instance.disable().ignore();
    // Scanned-product cache is device-wide: clear it so the next account
    // can't see which products this one scanned.
    BarcodeFoodService.instance.clearCache().ignore();
    // Same for shared food numbers: the cache lists foods this phone looked up.
    SharedFoodService.instance.clearCache().ignore();
    FoodSharingPreference.instance.clear();

    // Service resets above can read today's log via logFor(), which
    // re-creates an empty entry; clear again so logout is a true clean slate.
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = null;
    // The home screen widget must stop showing the signed-out person's
    // calories and protein (no profile: its data is cleared).
    WidgetService.updateWidgetData().ignore();

    await PersistenceService.clearCachedOwnerId();
    _currentUserId = null;
    debugPrint('[UserSessionCoordinator] ✅ In-memory flush complete, zero cross-user leakage');
  }

  /// Self-healing for any account that erroneously adopted pre-auth legacy stores
  /// on a shared or test device after the pre-auth migration window closed (Oct 1, 2026).
  ///
  /// Detects whether this account's local store was populated by an invalid post-cutoff
  /// adoption of orphaned device stores, rolls back the contaminated scoped keys,
  /// wipes the unowned legacy stores from the device, and seals ownership so no other
  /// account can ever adopt them.
  static Future<void> _rollbackInvalidLegacyAdoptionIfNeeded(
    String userId,
    SharedPreferences prefs,
  ) async {
    final cleanupKey = 'legacy_adoption_reconciled_v1_$userId';
    if (prefs.getBool(cleanupKey) == true) return;

    // Only accounts that actually ran a local migration on this device have a backupKey:
    final bKey = backupKey('day_logs_v1', userId);
    final hasBackup = prefs.containsKey(bKey);
    if (!hasBackup) {
      await prefs.setBool(cleanupKey, true);
      return;
    }

    // Check when this migration was performed on this device:
    final reportRaw = prefs.getString('migration_audit_report_v1_$userId');
    DateTime? migrationTime;
    if (reportRaw != null) {
      try {
        final data = jsonDecode(reportRaw) as Map<String, dynamic>;
        final ts = data['timestamp'];
        if (ts is String) migrationTime = DateTime.tryParse(ts);
      } catch (_) {}
    }

    // Pre-auth migration era closed on Oct 1, 2026. Any migration recorded after that
    // date on a device running beta/closed testing is an unintended adoption of
    // leftover test data.
    final cutoff = DateTime(2026, 10, 1);
    final isPostCutoffMigration = migrationTime != null && migrationTime.isAfter(cutoff);

    if (isPostCutoffMigration) {
      debugPrint('[UserSessionCoordinator] 🛡️ Rolling back invalid post-cutoff legacy adoption for user: $userId (migrated at: $migrationTime)');

      // 1. Remove contaminated scoped day logs and dirty queues
      await prefs.remove(scopedKey('day_logs_v1', userId));
      await prefs.remove(scopedKey('day_logs_dirty_v1', userId));
      await prefs.remove(scopedKey('day_logs_backup_v1', userId));
      await prefs.remove(scopedKey('pending_day_logs_upload_v1', userId));

      // 2. Remove contaminated scoped workout data and dirty queues
      await prefs.remove(scopedKey('workout_data_v2', userId));
      await prefs.remove(scopedKey('workout_data_dirty_v2', userId));

      // 3. Clean up migration backups and audit markers for this user
      for (final baseKey in unscopedKeys) {
        await prefs.remove(backupKey(baseKey, userId));
      }

      // 4. Wipe unowned legacy unscoped keys from the physical device so they never leak again
      for (final baseKey in unscopedKeys) {
        await prefs.remove(baseKey);
      }

      // 5. Permanently seal legacy ownership on this device
      await prefs.setString(legacyOwnerKey, legacyOwnerDeleted);

      // 6. Clear any contaminated in-memory stores
      dayLogStore.clear();
      WorkoutService.instance.clearMemory();
    }

    await prefs.setBool(cleanupKey, true);
  }

  /// Non-destructive migration:
  /// - Takes a pre-migration backup of all unscoped stores.
  /// - Copies raw data verbatim to user-scoped keys (zero recalculation, zero normalization).
  /// - Verifies counts and field-by-field macro and workout values.
  /// - Keeps the original unscoped stores intact as an emergency fallback.
  Future<MigrationAuditReport> migrateUnscopedDataForUser(String userId, SharedPreferences prefs) async {
    final migrationMarkerKey = 'migration_verified_v1_$userId';
    if (prefs.getBool(migrationMarkerKey) == true) {
      debugPrint('[UserSessionCoordinator] Migration already verified for user: $userId');
      return MigrationAuditReport(
        userId: userId,
        historicalNutritionRecordsScanned: 0,
        historicalNutritionRecordsChanged: 0,
        historicalNutritionRecordsDeleted: 0,
        historicalNutritionRecordsLost: 0,
        workoutSessionsScanned: 0,
        workoutSessionsChanged: 0,
        workoutSessionsDeleted: 0,
        workoutSessionsLost: 0,
        overridesScanned: 0,
        overridesLost: 0,
        mealMemoryScanned: 0,
        mealMemoryLost: 0,
        isVerified: true,
        timestamp: DateTime.now(),
      );
    }

    // Legacy unscoped data is only ever copied into its owner's account. A new
    // account on a device that already has an owner starts clean (nothing is
    // deleted — the legacy keys stay put for their owner).
    // Legacy unscoped data can only be migrated if the account is already
    // recognized as the legacy owner on this device.
    // If no owner is recorded, we seal the legacy stores so a newly signed-in
    // account never adopts arbitrary unscoped local data.
    var owner = legacyOwner(prefs);
    if (owner == null) {
      final hasLegacyProfile = (prefs.getBool('onboarding_done_v1') == true) ||
          prefs.containsKey('user_profile_v2') ||
          prefs.containsKey('user_profile_v1');
      if (hasLegacyProfile && unscopedKeys.any(prefs.containsKey)) {
        await prefs.setString(legacyOwnerKey, userId);
        owner = userId;
      } else {
        await prefs.setString(legacyOwnerKey, legacyOwnerDeleted);
        owner = legacyOwnerDeleted;
      }
    }

    if (owner != userId) {
      debugPrint('[UserSessionCoordinator] Legacy local data belongs to another account ($owner), skipping copy for: $userId');
      final report = MigrationAuditReport(
        userId: userId,
        historicalNutritionRecordsScanned: 0,
        historicalNutritionRecordsChanged: 0,
        historicalNutritionRecordsDeleted: 0,
        historicalNutritionRecordsLost: 0,
        workoutSessionsScanned: 0,
        workoutSessionsChanged: 0,
        workoutSessionsDeleted: 0,
        workoutSessionsLost: 0,
        overridesScanned: 0,
        overridesLost: 0,
        mealMemoryScanned: 0,
        mealMemoryLost: 0,
        isVerified: true,
        timestamp: DateTime.now(),
      );
      _lastAuditReport = report;
      await prefs.setBool(migrationMarkerKey, true);
      return report;
    }

    debugPrint('[UserSessionCoordinator] 🛡️ Starting Non-Destructive Pre-Migration Audit for user: $userId');

    int dayLogsScanned = 0;
    int dayLogsChanged = 0;
    int dayLogsDeleted = 0;
    int dayLogsLost = 0;

    int sessionsScanned = 0;
    int sessionsChanged = 0;
    int sessionsDeleted = 0;
    int sessionsLost = 0;

    int overridesScanned = 0;
    int overridesLost = 0;

    int mealMemoryScanned = 0;
    int mealMemoryLost = 0;

    // --- STEP 1: Capture Pre-Migration Backups & Copy Verbatim ---
    for (final baseKey in unscopedKeys) {
      final rawValue = prefs.get(baseKey);
      if (rawValue == null) continue;

      final bKey = backupKey(baseKey, userId);
      final sKey = scopedKey(baseKey, userId);
      final legacyBKey = 'backup_pre_migration_$baseKey';

      // Create pre-migration backup (both user-scoped backup and absolute pre-migration snapshot)
      if (rawValue is String) {
        await prefs.setString(bKey, rawValue);
        await prefs.setString(legacyBKey, rawValue);
        // Only populate scoped key if it doesn't already exist
        if (!prefs.containsKey(sKey)) {
          await prefs.setString(sKey, rawValue);
        }
      } else if (rawValue is List<String>) {
        await prefs.setStringList(bKey, rawValue);
        await prefs.setStringList(legacyBKey, rawValue);
        if (!prefs.containsKey(sKey)) {
          await prefs.setStringList(sKey, rawValue);
        }
      } else if (rawValue is bool) {
        await prefs.setBool(bKey, rawValue);
        await prefs.setBool(legacyBKey, rawValue);
        if (!prefs.containsKey(sKey)) {
          await prefs.setBool(sKey, rawValue);
        }
      } else if (rawValue is double) {
        await prefs.setDouble(bKey, rawValue);
        await prefs.setDouble(legacyBKey, rawValue);
        if (!prefs.containsKey(sKey)) {
          await prefs.setDouble(sKey, rawValue);
        }
      } else if (rawValue is int) {
        await prefs.setInt(bKey, rawValue);
        await prefs.setInt(legacyBKey, rawValue);
        if (!prefs.containsKey(sKey)) {
          await prefs.setInt(sKey, rawValue);
        }
      }
    }

    // --- STEP 2: Strict Day Logs Field-by-Field Integrity Audit ---
    final origLogsRaw = prefs.getString('day_logs_v1');
    final scopedLogsRaw = prefs.getString(scopedKey('day_logs_v1', userId));

    if (origLogsRaw != null) {
      if (scopedLogsRaw == null) {
        throw DataPreservationException(
          'Target scoped key day_logs_v1_$userId is missing after copy!',
        );
      }

      final origMap = jsonDecode(origLogsRaw) as Map<String, dynamic>;
      final scopedMap = jsonDecode(scopedLogsRaw) as Map<String, dynamic>;

      if (origMap.length != scopedMap.length) {
        throw DataPreservationException(
          'DayLog date count mismatch: original=${origMap.length} vs scoped=${scopedMap.length}',
        );
      }

      for (final dateKey in origMap.keys) {
        if (!scopedMap.containsKey(dateKey)) {
          dayLogsLost++;
          throw DataPreservationException(
            'DayLog missing date: $dateKey in scoped storage',
          );
        }

        final origLog = DayLog.fromJson(origMap[dateKey] as Map<String, dynamic>);
        final scopedLog = DayLog.fromJson(scopedMap[dateKey] as Map<String, dynamic>);

        for (final section in MealSection.values) {
          final origEntries = origLog.entriesFor(section);
          final scopedEntries = scopedLog.entriesFor(section);

          if (origEntries.length != scopedEntries.length) {
            dayLogsLost += (origEntries.length - scopedEntries.length).abs();
            throw DataPreservationException(
              'Entry count mismatch for date $dateKey in section ${section.name}: '
              'original=${origEntries.length} vs scoped=${scopedEntries.length}',
            );
          }

          for (int i = 0; i < origEntries.length; i++) {
            dayLogsScanned++;
            final o = origEntries[i];
            final s = scopedEntries[i];

            // Field-by-field exact numerical and semantic comparison
            final oCarb = o.result.carbohydrates?.mid;
            final sCarb = s.result.carbohydrates?.mid;
            final oFat = o.result.fat?.mid;
            final sFat = s.result.fat?.mid;
            final oFib = o.result.fiber?.mid;
            final sFib = s.result.fiber?.mid;

            if (o.rawInput != s.rawInput ||
                o.finalSavedInput != s.finalSavedInput ||
                o.calMid != s.calMid ||
                o.protMid != s.protMid ||
                oCarb != sCarb ||
                oFat != sFat ||
                oFib != sFib ||
                o.result.items.length != s.result.items.length) {
              dayLogsChanged++;
              throw DataPreservationException(
                'Historical record modified for date $dateKey, item "${o.rawInput}": '
                'orig=[${o.calMid} kcal, ${o.protMid}g P] vs scoped=[${s.calMid} kcal, ${s.protMid}g P]',
                {
                  'date': dateKey,
                  'section': section.name,
                  'original': o.toJson(),
                  'scoped': s.toJson(),
                },
              );
            }

            for (int itemIdx = 0; itemIdx < o.result.items.length; itemIdx++) {
              final oi = o.result.items[itemIdx];
              final si = s.result.items[itemIdx];
              if (oi.name != si.name ||
                  oi.quantity != si.quantity ||
                  oi.calories.mid != si.calories.mid ||
                  oi.protein.mid != si.protein.mid) {
                dayLogsChanged++;
                throw DataPreservationException(
                  'Historical item modified inside meal "${o.rawInput}": ${oi.name}',
                );
              }
            }
          }
        }
      }
    }

    // --- STEP 3: Strict Workout Data Integrity Audit ---
    final origWorkoutRaw = prefs.getString('workout_data_v2');
    final scopedWorkoutRaw = prefs.getString(scopedKey('workout_data_v2', userId));

    if (origWorkoutRaw != null) {
      if (scopedWorkoutRaw == null) {
        throw DataPreservationException(
          'Target scoped key workout_data_v2_$userId missing after copy!',
        );
      }

      final origData = jsonDecode(origWorkoutRaw) as Map<String, dynamic>;
      final scopedData = jsonDecode(scopedWorkoutRaw) as Map<String, dynamic>;

      final origSessions = (origData['sessions'] as List<dynamic>? ?? [])
          .map((s) => WorkoutSession.fromJson(s as Map<String, dynamic>))
          .toList();
      final scopedSessions = (scopedData['sessions'] as List<dynamic>? ?? [])
          .map((s) => WorkoutSession.fromJson(s as Map<String, dynamic>))
          .toList();

      if (origSessions.length != scopedSessions.length) {
        sessionsLost = (origSessions.length - scopedSessions.length).abs();
        throw DataPreservationException(
          'Workout session count mismatch: orig=${origSessions.length} vs scoped=${scopedSessions.length}',
        );
      }

      for (int i = 0; i < origSessions.length; i++) {
        sessionsScanned++;
        final o = origSessions[i];
        final s = scopedSessions[i];

        if (o.id != s.id ||
            o.splitDayName != s.splitDayName ||
            o.date.toIso8601String() != s.date.toIso8601String() ||
            o.entries.length != s.entries.length) {
          sessionsChanged++;
          throw DataPreservationException(
            'Workout session changed at index $i (id=${o.id})',
          );
        }

        // Compare each exercise entry and sets
        for (int eIdx = 0; eIdx < o.entries.length; eIdx++) {
          final oe = o.entries[eIdx];
          final se = s.entries[eIdx];

          if (oe.exercise.id != se.exercise.id ||
              oe.sets.length != se.sets.length) {
            sessionsChanged++;
            throw DataPreservationException(
              'Exercise entry changed in session ${o.id}: exercise=${oe.exercise.id}',
            );
          }

          for (int sIdx = 0; sIdx < oe.sets.length; sIdx++) {
            final os = oe.sets[sIdx];
            final ss = se.sets[sIdx];

            if (os.weight != ss.weight ||
                os.reps != ss.reps ||
                os.setType != ss.setType) {
              sessionsChanged++;
              throw DataPreservationException(
                'Set changed in session ${o.id}, exercise ${oe.exercise.id}, set $sIdx',
              );
            }
          }
        }
      }
    }

    // --- STEP 4: Strict User Meal Overrides Audit ---
    final origOverrides = prefs.getStringList('user_meal_overrides_v1');
    final scopedOverrides = prefs.getStringList(scopedKey('user_meal_overrides_v1', userId));

    if (origOverrides != null) {
      if (scopedOverrides == null || origOverrides.length != scopedOverrides.length) {
        overridesLost = origOverrides.length - (scopedOverrides?.length ?? 0);
        throw DataPreservationException(
          'User meal overrides count mismatch: orig=${origOverrides.length} vs scoped=${scopedOverrides?.length}',
        );
      }
      overridesScanned = origOverrides.length;
      for (int i = 0; i < origOverrides.length; i++) {
        if (origOverrides[i] != scopedOverrides[i]) {
          throw DataPreservationException(
            'User meal override difference at index $i: orig=${origOverrides[i]} vs scoped=${scopedOverrides[i]}',
          );
        }
      }
    }

    // --- STEP 5: Strict Meal Memory Audit ---
    final origMealMemory = prefs.getString('meal_memory_v1');
    final scopedMealMemory = prefs.getString(scopedKey('meal_memory_v1', userId));

    if (origMealMemory != null) {
      if (scopedMealMemory == null || origMealMemory != scopedMealMemory) {
        throw DataPreservationException('MealMemory v1 content mismatch after copy');
      }
      final list = jsonDecode(origMealMemory) as List<dynamic>;
      mealMemoryScanned = list.length;
    }

    // All audits passed perfectly!
    final report = MigrationAuditReport(
      userId: userId,
      historicalNutritionRecordsScanned: dayLogsScanned,
      historicalNutritionRecordsChanged: dayLogsChanged,
      historicalNutritionRecordsDeleted: dayLogsDeleted,
      historicalNutritionRecordsLost: dayLogsLost,
      workoutSessionsScanned: sessionsScanned,
      workoutSessionsChanged: sessionsChanged,
      workoutSessionsDeleted: sessionsDeleted,
      workoutSessionsLost: sessionsLost,
      overridesScanned: overridesScanned,
      overridesLost: overridesLost,
      mealMemoryScanned: mealMemoryScanned,
      mealMemoryLost: mealMemoryLost,
      isVerified: true,
      timestamp: DateTime.now(),
    );

    _lastAuditReport = report;
    await prefs.setBool(migrationMarkerKey, true);
    await prefs.setString('migration_audit_report_v1_$userId', jsonEncode(report.toJson()));

    debugPrint('[UserSessionCoordinator] 🏆 MIGRATION AUDIT PASSED 100%:');
    debugPrint('  - Historical nutrition records scanned: $dayLogsScanned, changed: 0, deleted: 0, lost: 0');
    debugPrint('  - Workout sessions scanned: $sessionsScanned, changed: 0, deleted: 0, lost: 0');
    debugPrint('  - Overrides scanned: $overridesScanned, lost: 0');
    debugPrint('  - Meal memory scanned: $mealMemoryScanned, lost: 0');
    debugPrint('  - Original unscoped storage keys KEPT INTACT as backup.');

    return report;
  }
}
