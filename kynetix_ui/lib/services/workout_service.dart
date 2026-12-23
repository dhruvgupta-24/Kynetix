import 'dart:convert';
import 'dart:math' show max;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/day_log.dart';
import '../models/workout_split.dart';
import '../models/workout_session.dart';
import '../services/cloud_sync_service.dart';
import '../services/recovery_service.dart';
import 'exercise_duplicates.dart';
import 'exercise_identity.dart';
import 'exercise_library_service.dart';
import 'exercise_media_service.dart';
import 'nutrition_target_engine.dart';
import 'persistence_service.dart';
import 'internal/scoped_prefs.dart';

// ─── ACWR / Fatigue Analytics ─────────────────────────────────────────────────

enum AcwrBand {
  /// Under three weeks of training: no baseline to compare against yet.
  building,

  /// This week well under the usual (ACWR below 0.8): a break or a taper.
  low,
  normal,
  elevated,
  high,
  extreme;

  String get label => switch (this) {
    AcwrBand.building => 'Building',
    AcwrBand.low      => 'Light',
    AcwrBand.normal   => 'Normal',
    AcwrBand.elevated => 'Elevated',
    AcwrBand.high     => 'High',
    AcwrBand.extreme  => 'Extreme',
  };

  String get coachingInsight => switch (this) {
    AcwrBand.building => 'About three weeks of training sets your baseline. Keep logging and this fills in.',
    AcwrBand.low      => 'Lighter than your usual weeks. Fine after a break; ease back in rather than jumping to your heaviest sessions.',
    AcwrBand.normal   => 'Training load is steady. Keep it consistent.',
    AcwrBand.elevated => 'Fatigue load is elevated. Prioritize recovery and sleep.',
    AcwrBand.high     => 'Training volume is high. Be mindful of fatigue; consider a deload if sore.',
    AcwrBand.extreme  => 'Workload jumped well above your usual weeks. Watch your pacing and rest.',
  };

  /// Whether the ratio behind this band means anything to show.
  bool get hasRatio => this != AcwrBand.building;
}

// ─── Progression Recommendation Structures ───────────────────────────────────

enum ProgressionStyle {
  ascendingWeight,
  fixedWeight,
  doubleProgression,
  reversePyramid,
  topSetBackOff,
  fixedLoadHypertrophy,
  strengthLowRep,
  volumeAccumulation,
}

extension ProgressionStyleX on ProgressionStyle {
  String get label => switch (this) {
    ProgressionStyle.ascendingWeight       => 'Ascending Weight',
    ProgressionStyle.fixedWeight           => 'Fixed Weight',
    ProgressionStyle.doubleProgression     => 'Double Progression',
    ProgressionStyle.reversePyramid        => 'Reverse Pyramid',
    ProgressionStyle.topSetBackOff         => 'Top Set Back-off',
    ProgressionStyle.fixedLoadHypertrophy  => 'Fixed Load Hypertrophy',
    ProgressionStyle.strengthLowRep       => 'Strength Low Rep',
    ProgressionStyle.volumeAccumulation    => 'Volume Accumulation',
  };
}

class StyleAnalysis {
  final ProgressionStyle style;
  final double confidence; // 0.0 to 1.0
  final String reasoning;

  const StyleAnalysis({
    required this.style,
    required this.confidence,
    required this.reasoning,
  });
}

class ProgressionRecommendation {
  final ProgressionStyle? style;
  final double confidence; // 0.0 to 1.0
  final String reasoning;
  final String recommendation;
  final bool isDeload;

  const ProgressionRecommendation({
    this.style,
    required this.confidence,
    required this.reasoning,
    required this.recommendation,
    this.isDeload = false,
  });
}

// ─── WorkoutService ───────────────────────────────────────────────────────────
//
// Singleton service — owns the workout split config, custom exercises,
// and session history.
//
// Persistence: SharedPreferences + JSON under key 'workout_data_v2'.
//
// Key design decisions:
//   • isSetupDone gates the one-time wizard in WorkoutScreen.
//   • Custom exercises live alongside built-in ones; same Exercise model.
//   • Progression is typed — different increment per ExerciseType.
//   • progressionHint() only analyses isMainWorkingSet sets (excludes warm-ups).
//   • Sessions are kept sorted by date and pruned at 200 entries (oldest by
//     date first; a session not yet uploaded is never pruned).

/// Where a day's training plan came from, strongest first.
enum DayPlanSource {
  /// A workout was logged (or is in progress) that day.
  session,

  /// The user picked Yes/No or a split day on the day screen.
  manual,

  /// The weekly split schedule.
  split,
}

/// What a day is, training-wise: the one answer every screen uses
/// (Nutrition day screen, Train tab, targets, Kyno, widget).
class DayPlan {
  const DayPlan({
    required this.isTraining,
    required this.source,
    this.name,
    this.splitDay,
  });

  final bool isTraining;
  final DayPlanSource source;

  /// "Push", "Chest + Triceps", … Null on rest days.
  final String? name;

  /// The configured split day matching [name], when there is one.
  final SplitDay? splitDay;

  bool get isRest => !isTraining;

  /// "Push day" / "Rest day" (sentence case, for UI).
  String get label {
    if (!isTraining) return 'Rest day';
    final n = name;
    if (n == null || n.isEmpty || n == 'Custom Workout') return 'Training day';
    return n.toLowerCase().endsWith('day') ? n : '$n day';
  }
}

/// A workout-store write waiting in [WorkoutService]'s write chain. [key] is
/// fixed when it is queued; [payload] is filled when the write starts, or
/// earlier if the session ends first.
class _PendingWorkoutWrite {
  _PendingWorkoutWrite(this.key, {required this.alsoLegacy});
  final String key;
  final bool alsoLegacy;
  String? payload;
  late final Future<void> done;
}

class WorkoutService extends ChangeNotifier {
  WorkoutService._();
  static final WorkoutService instance = WorkoutService._();

  static const _kData = 'workout_data_v2';
  static const _maxSessions = 200;

  String? _currentUserId;
  String get _currentPrefKey => _currentUserId != null ? '${_kData}_$_currentUserId' : _kData;

  // Crash-recovery copy of the live session and Health-derived recovery
  // inputs. Stored per user like everything else (see [ScopedPrefs]).
  static const _kRecovery = 'kynetix_workout_recovery';
  static const _kSleepHours = 'kynetix_sleep_hours_v1';
  static const _kHrvRmssd = 'kynetix_hrv_rmssd_v1';
  static const _kHrvBaseline = 'kynetix_hrv_baseline_v1';
  static const _kReadinessHistory = 'kynetix_readiness_history_v1';

  /// The signed-in user's crash-recovery key for the live workout screen.
  String get recoveryPrefKey => ScopedPrefs.key(_kRecovery, _currentUserId);

  WorkoutSplit? _split;
  List<WorkoutSession> _sessions = [];
  List<Exercise> _customExercises = [];
  WorkoutSession? _draftSession;
  /// Persisted start time of the active draft session for crash-recovery timer.
  DateTime? _draftStartedAt;
  bool _setupDone = false;
  bool _ready = false;
  DateTime _splitUpdatedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastWorkoutsChangedAt = DateTime.now();

  DateTime get lastWorkoutsChangedAt => _lastWorkoutsChangedAt;
  static DateTime? lastWorkoutsHydratedAt;

  final Map<String, int> _additionAcceptedCounts = {};
  final Map<String, int> _additionIgnoredCounts = {};

  // ── Wearable Recovery Data ────────────────────────────────────────────────
  double? _sleepHours;
  double? _hrvRmssd;
  double? _hrvBaseline;

  // ── Write-queue fields ────────────────────────────────────────────────────
  // Every _persist() joins one ordered chain, so writes never race. A call
  // that arrives while a write is still queued (not yet started) shares it.
  // Null when idle: a write then starts at once instead of chaining on an old
  // (possibly other-zone) future.
  Future<void>? _writeTail;
  _PendingWorkoutWrite? _queuedWrite;

  /// Test seam: replaces the SharedPreferences write (to simulate failures).
  @visibleForTesting
  static Future<void> Function(String key, String json)? debugWriteOverride;

  // ── Deleted-session tombstones ────────────────────────────────────────────
  // Ids the user deleted on this device. Cloud hydration never re-adds them,
  // and re-sends the cloud delete for any that are still in the cloud (e.g.
  // the first delete ran offline). Kept per user, newest last. The list is
  // capped, but only tombstones whose cloud delete was confirmed are ever
  // dropped for room: an unconfirmed one is what keeps the session from
  // coming back.
  static const _kDeletedSessionIds = 'workout_deleted_session_ids_v1';
  static const _maxDeletedSessionIds = 500;
  final List<String> _deletedSessionIds = [];

  /// Tombstones whose cloud delete has not been confirmed yet.
  static const _kUnconfirmedDeleteIds = 'workout_unconfirmed_delete_ids_v1';
  final Set<String> _unconfirmedDeleteIds = {};

  // ── Unsynced sessions ─────────────────────────────────────────────────────
  // Ids of sessions saved here whose cloud upload has not been confirmed.
  // Added on save, removed only after a successful upsert, kept per user on
  // disk, so a workout finished offline is uploaded on a later drain.
  static const _kUnsyncedSessionIds = 'workout_unsynced_session_ids_v1';
  final Set<String> _unsyncedSessionIds = {};

  /// True if the user deleted session [id] on this device.
  bool isSessionDeleted(String id) => _deletedSessionIds.contains(id);

  /// Ids the user deleted on this device (oldest first).
  List<String> get deletedSessionIds => List.unmodifiable(_deletedSessionIds);

  /// Deleted ids whose cloud delete is not confirmed yet.
  Set<String> get unconfirmedDeleteIds => Set.unmodifiable(_unconfirmedDeleteIds);

  /// Ids of saved sessions whose upload is not confirmed yet.
  Set<String> get unsyncedSessionIds => Set.unmodifiable(_unsyncedSessionIds);

  /// The user whose workouts are loaded (null when signed out).
  String? get currentUserId => _currentUserId;

  // ── Public read API ──────────────────────────────────────────────────────

  WorkoutSplit get split => _split ?? defaultWorkoutSplit;
  DateTime get splitUpdatedAt => _splitUpdatedAt;

  List<WorkoutSession> get sessions => List.unmodifiable(_sessions);

  WorkoutSession? get draftSession => _draftSession;

  double? get sleepHours => _sleepHours;
  double? get hrvRmssd => _hrvRmssd;
  double? get hrvBaseline => _hrvBaseline;

  /// The DateTime at which the current draft workout was started.
  /// Persisted so the session timer can be reconstructed after a crash or
  /// force-stop — compute elapsed as DateTime.now().difference(draftStartedAt).
  DateTime? get draftStartedAt => _draftStartedAt;

  bool get isReady => _ready;
  bool get isSetupDone => _setupDone;

  /// Custom exercises added by the user.
  List<Exercise> get customExercises => List.unmodifiable(_customExercises);

  /// Full library: built-in (deduped) + user-created custom exercises.
  List<Exercise> get allExercises {
    final seen = <String>{};
    final base = deduplicatedLibrary.where((e) => seen.add(e.id)).toList();
    for (final c in _customExercises) {
      if (seen.add(c.id)) base.add(c);
    }
    return base;
  }

  // ── Split day queries ────────────────────────────────────────────────────

  /// Today's split day after the user's own pick on the day screen: null on
  /// a rest day (scheduled or chosen), the picked day when they switched.
  SplitDay? get todaySplitDay {
    final plan = planFor(DateTime.now());
    if (plan.isRest) return null;
    final name = plan.name;
    if (plan.splitDay != null) return plan.splitDay;
    // Picked a type that isn't in the split ("Cardio"): a custom session.
    if (name != null && name.isNotEmpty) return customWorkoutDay(name: name);
    return splitDayFor(DateTime.now());
  }

  /// The single answer to "what is this day, training-wise?".
  ///
  /// Precedence: a logged session (or today's draft) > the user's pick on the
  /// day screen > the weekly split.
  DayPlan planFor(DateTime date, {DayLog? log}) {
    final session = sessionFor(date);
    if (session != null && !session.isEmpty) {
      return DayPlan(
        isTraining: true,
        source: DayPlanSource.session,
        name: session.splitDayName,
        splitDay: _splitDayNamed(session.splitDayName),
      );
    }
    final draft = _draftSession;
    if (draft != null && _dateKey(draft.date) == _dateKey(date)) {
      return DayPlan(
        isTraining: true,
        source: DayPlanSource.session,
        name: draft.splitDayName,
        splitDay: _splitDayNamed(draft.splitDayName),
      );
    }
    final gym = (log ?? dayLogStore[dateKey(date)])?.gymDay;
    if (gym != null && gym.manual) {
      if (!gym.didGym) {
        return const DayPlan(isTraining: false, source: DayPlanSource.manual);
      }
      final name = gym.splitDayName ?? gym.workoutType?.displayName;
      return DayPlan(
        isTraining: true,
        source: DayPlanSource.manual,
        name: name,
        splitDay: name == null ? splitDayFor(date) : _splitDayNamed(name),
      );
    }
    final scheduled = splitDayFor(date);
    if (scheduled == null) {
      return const DayPlan(isTraining: false, source: DayPlanSource.split);
    }
    return DayPlan(
      isTraining: true,
      source: DayPlanSource.split,
      name: scheduled.name,
      splitDay: scheduled,
    );
  }

  SplitDay? _splitDayNamed(String name) {
    for (final d in split.days) {
      if (!d.isRestDay && d.name == name) return d;
    }
    return null;
  }

  List<WorkoutSession> sessionsForSplitDay(String splitDayName) =>
      _sessions
          .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
          .toList()
        ..sort((a, b) => b.date.compareTo(a.date));

  /// SplitDay for a given date.
  SplitDay? splitDayFor(DateTime date) {
    final d = split.dayFor(date.weekday);
    return (d != null && !d.isRestDay) ? d : null;
  }

  /// All non-rest SplitDays in the configured split (for day picker).
  List<SplitDay> get trainingDays =>
      split.days.where((d) => !d.isRestDay).toList();

  // ── Session queries ──────────────────────────────────────────────────────

  /// Already-saved session for [date], or null.
  WorkoutSession? sessionFor(DateTime date) {
    final key = _dateKey(date);
    for (final s in _sessions.reversed) {
      if (_dateKey(s.date) == key) return s;
    }
    return null;
  }

  WorkoutSession? sessionForDateAndSplit(DateTime date, String splitDayName) {
    final key = _dateKey(date);
    for (final s in _sessions.reversed) {
      if (_dateKey(s.date) == key && s.splitDayName == splitDayName) return s;
    }
    return null;
  }

  List<WorkoutSession> sessionsForDate(DateTime date) {
    final key = _dateKey(date);
    return _sessions.where((s) => _dateKey(s.date) == key).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  /// Most recent logged session for a split day name (for previous-best UI).
  WorkoutSession? lastSessionFor(String splitDayName) {
    for (final s in _sessions.reversed) {
      if (s.splitDayName == splitDayName && !s.isEmpty) return s;
    }
    return null;
  }

  WorkoutSession? lastSessionForWeekday(int weekday) {
    for (final s in _sessions.reversed) {
      if (s.splitDayWeekday == weekday && !s.isEmpty) return s;
    }
    return null;
  }

  /// [limit] most recent non-empty sessions, newest first.
  List<WorkoutSession> recentSessions({int limit = 10}) =>
      _sessions.where((s) => !s.isEmpty).toList().reversed.take(limit).toList();

  // ── Weekly progress queries ───────────────────────────────────────────────

  /// Number of non-empty sessions logged this week (Mon–Sun).
  int get workoutsThisWeek {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    final start = DateTime(mon.year, mon.month, mon.day);
    return _sessions.where((s) {
      final d = s.date;
      return !s.isEmpty &&
          !d.isBefore(start) &&
          d.isBefore(start.add(const Duration(days: 7)));
    }).length;
  }

  int get totalSetsThisWeek {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    final start = DateTime(mon.year, mon.month, mon.day);
    return _sessions
        .where((s) {
          final d = s.date;
          return !s.isEmpty &&
              !d.isBefore(start) &&
              d.isBefore(start.add(const Duration(days: 7)));
        })
        .fold(0, (sum, s) => sum + s.totalSets);
  }

  double get totalVolumeThisWeek {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    final start = DateTime(mon.year, mon.month, mon.day);
    return _sessions
        .where((s) {
          final d = s.date;
          return !s.isEmpty &&
              !d.isBefore(start) &&
              d.isBefore(start.add(const Duration(days: 7)));
        })
        .fold(0.0, (sum, s) => sum + s.totalVolume);
  }

  List<String> get muscleGroupsTrainedThisWeek {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    final start = DateTime(mon.year, mon.month, mon.day);
    final groups = <String>{};
    for (final s in _sessions) {
      final d = s.date;
      if (s.isEmpty ||
          d.isBefore(start) ||
          !d.isBefore(start.add(const Duration(days: 7)))) {
        continue;
      }
      for (final entry in s.entries) {
        groups.add(entry.exercise.muscleGroup);
      }
    }
    final out = groups.toList()..sort();
    return out;
  }

  List<int> weeklyWorkoutCounts({int weeks = 6}) {
    final now = DateTime.now();
    final thisMonday = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: now.weekday - 1));
    return List<int>.generate(weeks, (index) {
      final weekStart = thisMonday.subtract(
        Duration(days: (weeks - 1 - index) * 7),
      );
      final weekEnd = weekStart.add(const Duration(days: 7));
      return _sessions
          .where(
            (s) =>
                !s.isEmpty &&
                !s.date.isBefore(weekStart) &&
                s.date.isBefore(weekEnd),
          )
          .length;
    });
  }

  List<double> weeklyVolumeTrend({int weeks = 6}) {
    final now = DateTime.now();
    final thisMonday = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: now.weekday - 1));
    return List<double>.generate(weeks, (index) {
      final weekStart = thisMonday.subtract(
        Duration(days: (weeks - 1 - index) * 7),
      );
      final weekEnd = weekStart.add(const Duration(days: 7));
      return _sessions
          .where(
            (s) =>
                !s.isEmpty &&
                !s.date.isBefore(weekStart) &&
                s.date.isBefore(weekEnd),
          )
          .fold(0.0, (sum, s) => sum + s.totalVolume);
    });
  }

  List<double> exerciseOneRmTrend(String exerciseId, {int limit = 6}) {
    final history = historyFor(exerciseId, limit: limit).reversed.toList();
    return history
        .map(
          (h) =>
              h.entry.topProgressionSet?.estimatedOneRepMax ??
              h.entry.topWorkingSet?.estimatedOneRepMax ??
              h.entry.topSet?.estimatedOneRepMax ??
              0.0,
        )
        .toList();
  }

  String consistencyLabel() {
    final counts = weeklyWorkoutCounts(weeks: 4);
    if (counts.isEmpty) return 'No training history yet';
    final total = counts.fold<int>(0, (sum, value) => sum + value);
    if (total >= 16) return 'Locked in';
    if (total >= 12) return 'Very consistent';
    if (total >= 8) return 'Building consistency';
    if (total >= 4) return 'Needs more regularity';
    return 'Just getting started';
  }

  ({String title, String detail})? latestPersonalBest() {
    for (final session
        in _sessions.where((s) => !s.isEmpty).toList().reversed) {
      for (final entry in session.entries) {
        final top =
            entry.topProgressionSet ?? entry.topWorkingSet ?? entry.topSet;
        if (top == null) continue;
        if (isPersonalRecord(top, entry.exercise.id, session.date)) {
          return (
            title: 'New PR on ${entry.exercise.name}',
            detail:
                '${top.weight.toStringAsFixed(top.weight == top.weight.truncateToDouble() ? 0 : 1)} kg × ${top.reps}',
          );
        }
      }
    }
    return null;
  }

  /// Consecutive-day training streak ending today.
  int get currentStreak {
    final today = DateTime.now();
    int streak = 0;
    for (int offset = 0; offset <= 60; offset++) {
      final day = today.subtract(Duration(days: offset));
      final key = _dateKey(day);
      final trained = _sessions.any(
        (s) => _dateKey(s.date) == key && !s.isEmpty,
      );
      if (trained) {
        streak++;
      } else if (offset > 0) {
        // Gap — streak ends (allow 1-day gap only for today never logged yet)
        break;
      }
    }
    return streak;
  }

  // ── Performance queries ──────────────────────────────────────────────────

  // Every lookup below answers for an id that has been merged away too: a
  // workout on screen keeps the ids it started with.

  /// The sessions that trained [exerciseId], newest first: the last [limit]
  /// of them (10 by default, the recent window most screens want), or the
  /// whole stored history when [limit] is null.
  List<({DateTime date, ExerciseEntry entry})> historyFor(
    String exerciseId, {
    int? limit = 10,
  }) {
    exerciseId = ExerciseIdentity.instance.idOf(exerciseId);
    final out = <({DateTime date, ExerciseEntry entry})>[];
    for (final s in _sessions.reversed) {
      for (final e in s.entries) {
        if (e.exercise.id == exerciseId && !e.isEmpty) {
          out.add((date: s.date, entry: e));
          break;
        }
      }
      if (limit != null && out.length >= limit) break;
    }
    return out;
  }

  /// Bests for [exerciseId] over the whole stored history, not only the
  /// recent window [historyFor] returns by default: the heaviest working
  /// weight, the most reps in one working set and the best estimated 1RM.
  /// Working sets only (warm-ups and drops never count as bests).
  ({double maxWeight, int maxReps, double bestE1rm, bool hasLogs}) exerciseBests(String exerciseId) {
    var maxWeight = 0.0;
    var maxReps = 0;
    var bestE1rm = 0.0;
    var hasLogs = false;
    for (final h in historyFor(exerciseId, limit: null)) {
      for (final s in h.entry.sets) {
        if (!s.isMainWorkingSet) continue;
        hasLogs = true;
        if (s.weight > maxWeight) maxWeight = s.weight;
        if (s.reps > maxReps) maxReps = s.reps;
        final e1rm = s.estimatedOneRepMax;
        if (e1rm > bestE1rm) bestE1rm = e1rm;
      }
    }
    return (maxWeight: maxWeight, maxReps: maxReps, bestE1rm: bestE1rm, hasLogs: hasLogs);
  }

  double exerciseTrendDelta(String exerciseId, {int lookback = 3}) {
    final history = historyFor(exerciseId, limit: lookback);
    if (history.length < 2) return 0;
    final latest =
        history.first.entry.topProgressionSet?.estimatedOneRepMax ??
        history.first.entry.topWorkingSet?.estimatedOneRepMax ??
        0;
    final oldest =
        history.last.entry.topProgressionSet?.estimatedOneRepMax ??
        history.last.entry.topWorkingSet?.estimatedOneRepMax ??
        0;
    return latest - oldest;
  }

  String exerciseProgressNote(Exercise exercise, String splitDayName) {
    final last = lastEntryFor(exercise.id, splitDayName);
    final trend = exerciseTrendDelta(exercise.id);
    final hint = progressionHint(last, exercise).replaceFirst('→ ', '').replaceFirst('↑ ', '');
    if (last == null) {
      return 'Take the first session easy and find a weight you can repeat.';
    }
    if (trend > 1.5) {
      return 'Up over your last three sessions. $hint';
    }
    if (trend < -1.5) {
      return 'Down over your last three sessions. Keep the reps clean and hold the weight.';
    }
    return hint;
  }

  /// Last session's ExerciseEntry for a given exercise + split day.
  ExerciseEntry? lastEntryFor(String exerciseId, String splitDayName) {
    exerciseId = ExerciseIdentity.instance.idOf(exerciseId);
    final last = lastSessionFor(splitDayName);
    if (last == null) return null;
    for (final e in last.entries) {
      if (e.exercise.id == exerciseId && !e.isEmpty) return e;
    }
    return null;
  }

  /// Analyzes history for a given split day and returns any exercises that have
  /// been manually/temporarily added in a high percentage of recent sessions,
  /// recommending that they be added permanently.
  List<({Exercise exercise, int count, int totalSessions})> getRecurringAdditions(
      String splitDayName) {
    final relevantSessions = _sessions
        .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
        .toList();
    if (relevantSessions.length < 3) return [];

    final countMap = <String, int>{};
    final exerciseMap = <String, Exercise>{};

    // Look at last 6 sessions of this split day
    final recentSessions = relevantSessions.reversed.take(6).toList();
    for (final s in recentSessions) {
      for (final e in s.entries) {
        if (e.isTemporaryAddition) {
          countMap[e.exercise.id] = (countMap[e.exercise.id] ?? 0) + 1;
          exerciseMap[e.exercise.id] = e.exercise;
        }
      }
    }

    final result = <({Exercise exercise, int count, int totalSessions})>[];
    countMap.forEach((id, count) {
      // Recommend if added in at least 3 of recent sessions
      if (count >= 3) {
        result.add((
          exercise: exerciseMap[id]!,
          count: count,
          totalSessions: recentSessions.length,
        ));
      }
    });

    return result;
  }

  /// Calculates typical sets performed for an exercise in a given split day
  int typicalSetsForExercise(String exerciseId, String splitDayName) {
    exerciseId = ExerciseIdentity.instance.idOf(exerciseId);
    final relevantSessions = _sessions
        .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
        .toList();
    if (relevantSessions.isEmpty) {
      // Fallback: look at the exercise in all sessions
      final allSessionsWithEx = _sessions
          .where((s) => !s.isEmpty && s.entries.any((e) => e.exercise.id == exerciseId && !e.isSkipped))
          .toList();
      if (allSessionsWithEx.isEmpty) return 3; // Default typical sets
      final totalSets = allSessionsWithEx.fold<int>(0, (sum, s) {
        final entry = s.entries.firstWhere((e) => e.exercise.id == exerciseId);
        return sum + entry.sets.length;
      });
      return (totalSets / allSessionsWithEx.length).round();
    }

    int totalSets = 0;
    int sessionsCount = 0;
    for (final s in relevantSessions) {
      for (final e in s.entries) {
        if (e.exercise.id == exerciseId && !e.isSkipped && e.sets.isNotEmpty) {
          totalSets += e.sets.length;
          sessionsCount++;
        }
      }
    }
    if (sessionsCount == 0) return 3; // Default typical sets
    return (totalSets / sessionsCount).round();
  }

  /// Recommends removing an exercise if it has been skipped in >= 5 of the last 10 sessions.
  List<({Exercise exercise, int count, int totalSessions})> getRecurringSkips(
      String splitDayName) {
    final relevantSessions = _sessions
        .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
        .toList();
    if (relevantSessions.length < 5) return [];

    final countMap = <String, int>{};
    final exerciseMap = <String, Exercise>{};

    // Look at last 10 sessions of this split day
    final recentSessions = relevantSessions.reversed.take(10).toList();
    for (final s in recentSessions) {
      for (final e in s.entries) {
        if (e.isSkipped) {
          countMap[e.exercise.id] = (countMap[e.exercise.id] ?? 0) + 1;
          exerciseMap[e.exercise.id] = e.exercise;
        }
      }
    }

    final result = <({Exercise exercise, int count, int totalSessions})>[];
    countMap.forEach((id, count) {
      if (count >= 5) {
        result.add((
          exercise: exerciseMap[id]!,
          count: count,
          totalSessions: recentSessions.length,
        ));
      }
    });

    return result;
  }

  /// Recommends replacing a planned exercise with a substitution if substituted in >= 4 of the last 7 sessions.
  List<({Exercise original, Exercise replacement, int count, int totalSessions})> getRecurringSubstitutions(
      String splitDayName) {
    final relevantSessions = _sessions
        .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
        .toList();
    if (relevantSessions.length < 4) return [];

    // Key format: "originalId:replacementId" -> count
    final countMap = <String, int>{};
    final originalMap = <String, Exercise>{};
    final replacementMap = <String, Exercise>{};

    final recentSessions = relevantSessions.reversed.take(7).toList();
    for (final s in recentSessions) {
      for (final e in s.entries) {
        if (e.isSubstitution && e.substitutedForExerciseId != null) {
          final origId = e.substitutedForExerciseId!;
          final repId = e.exercise.id;
          final key = '$origId:$repId';
          countMap[key] = (countMap[key] ?? 0) + 1;
          
          // Find the original exercise reference
          Exercise? origExercise;
          for (final sd in split.days) {
            for (final ex in sd.exercises) {
              if (ex.id == origId) {
                origExercise = ex;
                break;
              }
            }
            if (origExercise != null) break;
          }
          origExercise ??= Exercise(
            id: origId,
            name: e.substitutedForExerciseName ?? 'Unknown Exercise',
            muscleGroup: e.exercise.muscleGroup,
            type: e.exercise.type,
          );

          originalMap[key] = origExercise;
          replacementMap[key] = e.exercise;
        }
      }
    }

    final result = <({Exercise original, Exercise replacement, int count, int totalSessions})>[];
    countMap.forEach((key, count) {
      if (count >= 4) {
        result.add((
          original: originalMap[key]!,
          replacement: replacementMap[key]!,
          count: count,
          totalSessions: recentSessions.length,
        ));
      }
    });

    return result;
  }

  /// Recommends updating exercise order if executed in a different sequence in >= 3 of the last 5 sessions.
  List<({List<Exercise> newOrder, int count})> getReorderRecommendations(
      String splitDayName) {
    final splitDay = split.days.firstWhere(
      (d) => d.name == splitDayName,
      orElse: () => customWorkoutDay(),
    );
    if (splitDay.exercises.length < 2) return [];

    final relevantSessions = _sessions
        .where((s) => s.splitDayName == splitDayName && !s.isEmpty)
        .toList();
    if (relevantSessions.length < 3) return [];

    final recentSessions = relevantSessions.reversed.take(5).toList();
    
    int reorderedSessionsCount = 0;
    final positionSums = <String, double>{};
    final positionCounts = <String, int>{};

    for (final s in recentSessions) {
      final executedCoreIds = s.entries
          .where((e) => !e.isSkipped && splitDay.exercises.any((se) => se.id == e.exercise.id))
          .map((e) => e.exercise.id)
          .toList();

      if (executedCoreIds.length >= 2) {
        final plannedIndices = executedCoreIds
            .map((id) => splitDay.exercises.indexWhere((se) => se.id == id))
            .toList();
        
        bool isReordered = false;
        for (int i = 0; i < plannedIndices.length - 1; i++) {
          if (plannedIndices[i] > plannedIndices[i + 1]) {
            isReordered = true;
            break;
          }
        }
        if (isReordered) {
          reorderedSessionsCount++;
        }
      }

      for (int i = 0; i < executedCoreIds.length; i++) {
        final id = executedCoreIds[i];
        positionSums[id] = (positionSums[id] ?? 0.0) + i;
        positionCounts[id] = (positionCounts[id] ?? 0) + 1;
      }
    }

    if (reorderedSessionsCount >= 3) {
      final sortedExercises = List<Exercise>.from(splitDay.exercises);
      
      sortedExercises.sort((a, b) {
        final avgA = positionCounts.containsKey(a.id)
            ? (positionSums[a.id]! / positionCounts[a.id]!)
            : splitDay.exercises.indexOf(a).toDouble();
        final avgB = positionCounts.containsKey(b.id)
            ? (positionSums[b.id]! / positionCounts[b.id]!)
            : splitDay.exercises.indexOf(b).toDouble();
        return avgA.compareTo(avgB);
      });

      bool orderChanged = false;
      for (int i = 0; i < splitDay.exercises.length; i++) {
        if (splitDay.exercises[i].id != sortedExercises[i].id) {
          orderChanged = true;
          break;
        }
      }

      if (orderChanged) {
        return [(newOrder: sortedExercises, count: reorderedSessionsCount)];
      }
    }

    return [];
  }

  /// All-time best set for an exercise (highest estimated 1RM).
  SetEntry? bestSetEver(String exerciseId) {
    exerciseId = ExerciseIdentity.instance.idOf(exerciseId);
    SetEntry? best;
    for (final s in _sessions) {
      for (final e in s.entries) {
        if (e.exercise.id != exerciseId) continue;
        final top = e.topWorkingSet ?? e.topSet;
        if (top == null) continue;
        if (best == null || top.estimatedOneRepMax > best.estimatedOneRepMax) {
          best = top;
        }
      }
    }
    return best;
  }

  /// The one PR rule: a set is a personal record only when it beats an
  /// earlier best. A first-ever set sets the baseline; it is not a PR.
  static bool beatsPreviousBest(SetEntry set, SetEntry? previousBest) =>
      previousBest != null &&
      set.estimatedOneRepMax > previousBest.estimatedOneRepMax + 0.01;

  /// Whether [set] is a PR for [exerciseId] against sessions before [date].
  bool isPersonalRecord(SetEntry set, String exerciseId, DateTime date) =>
      beatsPreviousBest(set, bestSetBefore(exerciseId, date));

  /// How many logged sets were personal records: [isPersonalRecord] for the
  /// top set of every exercise entry of every session, in one date-ordered
  /// pass (O(n log n)) instead of a history scan per entry (O(n²)). Sessions
  /// at the same moment don't count as earlier than each other, as there.
  int countPersonalRecords() {
    final ordered = _sessions.toList()..sort((a, b) => a.date.compareTo(b.date));
    final best = <String, double>{};
    var count = 0;
    var i = 0;
    while (i < ordered.length) {
      var j = i;
      while (j < ordered.length && ordered[j].date.isAtSameMomentAs(ordered[i].date)) {
        j++;
      }
      final atThisMoment = <String, double>{};
      for (var k = i; k < j; k++) {
        for (final e in ordered[k].entries) {
          final top = e.topProgressionSet ?? e.topWorkingSet ?? e.topSet;
          if (top == null) continue;
          final id = e.exercise.id;
          final orm = top.estimatedOneRepMax;
          final before = best[id];
          if (before != null && orm > before + 0.01) count++;
          final here = atThisMoment[id];
          if (here == null || orm > here) atThisMoment[id] = orm;
        }
      }
      atThisMoment.forEach((id, orm) {
        final before = best[id];
        if (before == null || orm > before) best[id] = orm;
      });
      i = j;
    }
    return count;
  }

  SetEntry? bestSetBefore(String exerciseId, DateTime beforeDate) {
    exerciseId = ExerciseIdentity.instance.idOf(exerciseId);
    SetEntry? best;
    for (final s in _sessions) {
      if (!s.date.isBefore(beforeDate)) continue;
      for (final e in s.entries) {
        if (e.exercise.id != exerciseId) continue;
        final top = e.topProgressionSet ?? e.topWorkingSet ?? e.topSet;
        if (top == null) continue;
        if (best == null || top.estimatedOneRepMax > best.estimatedOneRepMax) {
          best = top;
        }
      }
    }
    return best;
  }

  // ── Session comparison (for completion screen) ────────────────────────────

  SessionDelta compareWithPrevious(
    WorkoutSession current,
    WorkoutSession previous,
  ) {
    // Volume comparison
    final currVol = current.totalWorkingVolume;
    final prevVol = previous.totalWorkingVolume;
    final volChangePct = prevVol > 0
        ? ((currVol - prevVol) / prevVol) * 100
        : 0.0;

    // Per-exercise deltas
    final deltas = <ExerciseDelta>[];
    for (final entry in current.entries) {
      final top =
          entry.topProgressionSet ?? entry.topWorkingSet ?? entry.topSet;
      if (top == null) continue;

      // Find matching entry in previous session
      ExerciseEntry? prevEntry;
      for (final pe in previous.entries) {
        if (pe.exercise.id == entry.exercise.id) {
          prevEntry = pe;
          break;
        }
      }

      final prevTop =
          prevEntry?.topProgressionSet ??
          prevEntry?.topWorkingSet ??
          prevEntry?.topSet;
      final oneRmNow = top.estimatedOneRepMax;
      final oneRmPrev = prevTop?.estimatedOneRepMax ?? 0.0;
      final delta = oneRmNow - oneRmPrev;
      final isPr =
          oneRmNow >
          (bestSetBefore(entry.exercise.id, current.date)?.estimatedOneRepMax ??
                  0) +
              0.01;
      final bestStr =
          '${top.weight.toStringAsFixed(top.weight == top.weight.truncateToDouble() ? 0 : 1)} kg × ${top.reps}';

      deltas.add(
        ExerciseDelta(
          exerciseName: entry.exercise.name,
          oneRmDelta: delta,
          isPr: isPr,
          bestSetStr: bestStr,
        ),
      );
    }

    return SessionDelta(volumeChangePct: volChangePct, exerciseDeltas: deltas);
  }

  // ── Progression hints ────────────────────────────────────────────────────
  //
  // IMPORTANT: only analyses isMainWorkingSet sets (excludes warm-ups and
  // drop sets from the progression decision — they are lighter by design).
  //
  // Type-specific increment logic:
  //   barbellCompound  → +2.5 kg when all working sets hit top of rep range
  //   dumbbell         → +2 kg (nearest dumbbell increment practical)
  //   cableMachine     → +5 kg (standard stack increment)
  //   isolation        → prefer beating reps first; load only after 2 sessions
  //   bodyweight       → reps-first; suggest +2.5 kg plate/vest after 2 sessions
  //
  // [targetRepsMin] / [targetRepsMax]: working rep range. Default 8–12.

  String progressionHint(
    ExerciseEntry? lastEntry,
    Exercise exercise,
  ) {
    if (lastEntry == null || lastEntry.isEmpty) {
      return '💡 First time, start light and focus on form to establish a baseline.';
    }

    // Prioritise true working sets. Fall back to superset working sets if needed.
    final progressionSets = lastEntry.sets
        .where((s) => s.drivesProgression)
        .toList();
    final sets = progressionSets.isNotEmpty
        ? progressionSets
        : lastEntry.sets.where((s) => s.isMainWorkingSet).toList();
    if (sets.isEmpty) {
      // Last session had only warm-ups logged — treat as first time
      return '💡 No working sets last time, find your working weight baseline today.';
    }

    final topW = sets.map((s) => s.weight).reduce(max);
    final topReps = sets.map((s) => s.reps).reduce(max);

    final type = exercise.type;
    final increment = type == ExerciseType.barbellCompound
        ? 2.5
        : type == ExerciseType.dumbbell
            ? 2.0
            : type == ExerciseType.cableMachine
                ? 5.0
                : 2.0;

    if (topReps >= 10) {
      final next = topW + increment;
      return '↑ Exceeded previous performance. Try increasing weight to ${next.toStringAsFixed(next == next.truncateToDouble() ? 0 : 1)} kg next session.';
    } else if (topReps < 6) {
      return '→ Weight was heavy last session ($topReps reps). Keep load at ${topW.toStringAsFixed(topW == topW.truncateToDouble() ? 0 : 1)} kg and focus on building reps.';
    } else {
      return '→ Aim to match or beat ${topReps + 1} reps at ${topW.toStringAsFixed(topW == topW.truncateToDouble() ? 0 : 1)} kg next session.';
    }
  }

  StyleAnalysis detectProgressionStyle(String exerciseId) {
    final history = historyFor(exerciseId, limit: 5);
    if (history.isEmpty) {
      return const StyleAnalysis(
        style: ProgressionStyle.fixedWeight,
        confidence: 0.0,
        reasoning: 'No previous session logs found to analyze training style.',
      );
    }

    int totalValidSessions = 0;
    int ascendingCount = 0;
    int descendingCount = 0;
    int topSetBackOffCount = 0;
    int fixedCount = 0;
    int lowRepCount = 0;
    int totalRepsSum = 0;
    int totalSetsSum = 0;

    for (final h in history) {
      final entry = h.entry;
      if (entry.isSkipped) continue;
      final workingSets = entry.sets.where((s) => s.isMainWorkingSet).toList();
      if (workingSets.isEmpty) continue;

      totalValidSessions++;
      totalSetsSum += workingSets.length;

      // Check rep properties
      totalRepsSum += workingSets.fold(0, (sum, s) => sum + s.reps);

      if (workingSets.every((s) => s.reps <= 5)) {
        lowRepCount++;
      }

      if (workingSets.length >= 2) {
        // Ascending check: weight strictly increases set-to-set
        bool isAsc = true;
        for (int i = 0; i < workingSets.length - 1; i++) {
          if (workingSets[i + 1].weight <= workingSets[i].weight) {
            isAsc = false;
            break;
          }
        }

        // Descending check: weight strictly decreases set-to-set
        bool isDesc = true;
        for (int i = 0; i < workingSets.length - 1; i++) {
          if (workingSets[i + 1].weight >= workingSets[i].weight) {
            isDesc = false;
            break;
          }
        }

        // Top set + back-off check: first set is heaviest, all others are equal and lighter
        bool isTopSet = false;
        if (workingSets[0].weight > workingSets[1].weight) {
          final backOffWeight = workingSets[1].weight;
          if (workingSets.skip(1).every((s) => s.weight == backOffWeight)) {
            isTopSet = true;
          }
        }

        // Fixed weight check: all sets have equal weight
        final firstWeight = workingSets[0].weight;
        final isFixed = workingSets.every((s) => s.weight == firstWeight);

        if (isAsc) {
          ascendingCount++;
        } else if (isDesc) {
          descendingCount++;
        } else if (isTopSet) {
          topSetBackOffCount++;
        } else if (isFixed) {
          fixedCount++;
        }
      } else {
        // Single set session can count as fixed weight by default
        fixedCount++;
      }
    }

    if (totalValidSessions == 0) {
      return const StyleAnalysis(
        style: ProgressionStyle.fixedWeight,
        confidence: 0.0,
        reasoning: 'No valid working sets logged in history.',
      );
    }

    final avgRepsOverall = totalSetsSum > 0 ? totalRepsSum / totalSetsSum : 0.0;
    final avgSetsPerSession = totalValidSessions > 0 ? totalSetsSum / totalValidSessions : 0.0;

    final lowRepRatio = lowRepCount / totalValidSessions;
    final ascendingRatio = ascendingCount / totalValidSessions;
    final descendingRatio = descendingCount / totalValidSessions;
    final topSetBackOffRatio = topSetBackOffCount / totalValidSessions;
    final fixedRatio = fixedCount / totalValidSessions;

    ProgressionStyle style;
    double confidence;
    String reasoning;

    if (lowRepRatio >= 0.6) {
      style = ProgressionStyle.strengthLowRep;
      confidence = lowRepRatio;
      reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions logged low-rep strength work (≤5 reps).';
    } else if (ascendingRatio >= 0.6) {
      style = ProgressionStyle.ascendingWeight;
      confidence = ascendingRatio;
      reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions featured increasing weight across sets.';
    } else if (descendingRatio >= 0.6) {
      style = ProgressionStyle.reversePyramid;
      confidence = descendingRatio;
      reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions featured decreasing weight across sets (Reverse Pyramid).';
    } else if (topSetBackOffRatio >= 0.6) {
      style = ProgressionStyle.topSetBackOff;
      confidence = topSetBackOffRatio;
      reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions featured a heavy top set followed by lighter back-off sets.';
    } else if (fixedRatio >= 0.6) {
      // Sub-classification of Fixed Weight:
      if (avgSetsPerSession >= 4) {
        style = ProgressionStyle.volumeAccumulation;
        confidence = fixedRatio;
        reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions used identical weights across high volume (avg. ${avgSetsPerSession.toStringAsFixed(1)} sets).';
      } else if (avgRepsOverall >= 12) {
        style = ProgressionStyle.fixedLoadHypertrophy;
        confidence = fixedRatio;
        reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions used identical weights in high hypertrophy rep ranges (avg. ${avgRepsOverall.toStringAsFixed(1)} reps).';
      } else {
        // Double progression: weights are identical across sets, and load was maintained across consecutive sessions.
        bool hasIdenticalWeightsAcrossSessions = false;
        if (history.length >= 2) {
          final w1 = history[0].entry.sets.where((s) => s.isMainWorkingSet).map((s) => s.weight).firstOrNull;
          final w2 = history[1].entry.sets.where((s) => s.isMainWorkingSet).map((s) => s.weight).firstOrNull;
          if (w1 != null && w1 == w2) {
            hasIdenticalWeightsAcrossSessions = true;
          }
        }
        if (hasIdenticalWeightsAcrossSessions) {
          style = ProgressionStyle.doubleProgression;
          confidence = fixedRatio * 0.9;
          reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions used identical weights across sets, and load was maintained across consecutive sessions.';
        } else {
          style = ProgressionStyle.fixedWeight;
          confidence = fixedRatio;
          reasoning = '${(confidence * 100).toStringAsFixed(0)}% of sessions used identical weights across sets.';
        }
      }
    } else {
      style = ProgressionStyle.fixedWeight;
      confidence = 0.4;
      reasoning = 'No single dominant training pattern detected. Defaulting to Fixed Weight progression.';
    }

    if (history.length < 3) {
      confidence = confidence * (history.length / 3.0);
    }
    confidence = confidence.clamp(0.0, 1.0);

    return StyleAnalysis(
      style: style,
      confidence: confidence,
      reasoning: reasoning,
    );
  }

  bool detectFatigueDecline(String exerciseId) {
    final history = historyFor(exerciseId, limit: 3);
    if (history.length < 3) return false;
    final e1 = history[0].entry.topWorkingSet?.estimatedOneRepMax ?? 0.0;
    final e2 = history[1].entry.topWorkingSet?.estimatedOneRepMax ?? 0.0;
    final e3 = history[2].entry.topWorkingSet?.estimatedOneRepMax ?? 0.0;
    return e1 > 0 && e2 > 0 && e3 > 0 && e1 < e2 && e2 < e3;
  }

  bool _isSafetyCheckPassed(ExerciseEntry lastEntry, List<({DateTime date, ExerciseEntry entry})> history) {
    if (lastEntry.isEmpty) return true;
    final workingSets = lastEntry.sets.where((s) => s.isMainWorkingSet).toList();
    if (workingSets.isEmpty) return true;

    // 1. Rep target check:
    final isCompound = lastEntry.exercise.type == ExerciseType.barbellCompound;
    final minRepsRequired = isCompound ? 4 : 5;
    for (final s in workingSets) {
      if (s.reps < minRepsRequired) return false;
    }

    // 2. e1RM regression check:
    if (history.length >= 3) {
      final e1rms = history.take(3).map((h) => h.entry.topWorkingSet?.estimatedOneRepMax ?? 0.0).toList();
      if (e1rms.length == 3 && e1rms[0] > 0) {
        final avgPrior = (e1rms[1] + e1rms[2]) / 2.0;
        if (avgPrior > 0 && (e1rms[0] < avgPrior * 0.90)) {
          return false;
        }
      }
    }

    // 3. Failure / RPE check:
    for (final s in workingSets) {
      if (s.rpe != null && s.rpe! >= 10.0 && s.reps <= 3) {
        return false;
      }
    }

    return true;
  }

  ProgressionRecommendation getPersonalizedRecommendation(String exerciseId, String splitDayName) {
    final history = historyFor(exerciseId, limit: 5);
    final lastEntry = lastEntryFor(exerciseId, splitDayName);
    final bestEver = bestSetEver(exerciseId);

    // 1. Deload check:
    if (detectFatigueDecline(exerciseId)) {
      return const ProgressionRecommendation(
        style: null,
        confidence: 1.0,
        reasoning: 'Your estimated max has gone down three sessions in a row.',
        recommendation: '💡 Fatigue accumulation detected (performance has declined over last 3 sessions). Consider a deload week or reducing volume by 1-2 sets.',
        isDeload: true,
      );
    }

    // 2. Safety check:
    if (lastEntry != null && !_isSafetyCheckPassed(lastEntry, history)) {
      return const ProgressionRecommendation(
        style: null,
        confidence: 1.0,
        reasoning: 'Safety limits triggered: low rep counts, hit failure, or high fatigue detected in the last session.',
        recommendation: '💡 Safety threshold triggered due to high fatigue or low rep execution. Maintain current load and focus on recovery.',
      );
    }

    // 3. Style analysis:
    final analysis = detectProgressionStyle(exerciseId);

    // 4. Low confidence fallback:
    if (analysis.confidence < 0.50) {
      return ProgressionRecommendation(
        style: analysis.style,
        confidence: analysis.confidence,
        reasoning: analysis.reasoning,
        recommendation: '💡 Insufficient historical consistency detected. Maintain current load and aim to improve total reps.',
      );
    }

    // 5. Generate progression recommendation based on the detected style
    final typicalSets = typicalSetsForExercise(exerciseId, splitDayName);
    final ownId = ExerciseIdentity.instance.idOf(exerciseId);
    final exercise = allExercises.firstWhere(
      (e) => e.id == ownId,
      orElse: () => Exercise(
        id: exerciseId,
        name: 'Exercise',
        muscleGroup: 'Strength',
        type: ExerciseType.barbellCompound,
      ),
    );
    final increment = exercise.type == ExerciseType.barbellCompound
        ? 2.5
        : exercise.type == ExerciseType.dumbbell
            ? 2.0
            : exercise.type == ExerciseType.cableMachine
                ? 5.0
                : 2.0;

    String recommendationText = '';
    final lastTop = lastEntry?.topWorkingSet ?? lastEntry?.topSet;

    if (lastTop == null) {
      if (bestEver != null) {
        recommendationText = 'Start at or slightly below your best weight of ${bestEver.weight.toStringAsFixed(bestEver.weight == bestEver.weight.truncateToDouble() ? 0 : 1)} kg and aim to hit 8-10 reps.';
      } else {
        recommendationText = 'Use a controlled first session and find a stable working weight for $typicalSets sets.';
      }
    } else {
      final currentWeight = lastTop.weight;
      final currentReps = lastTop.reps;
      
      final workingSets = lastEntry?.sets.where((s) => s.isMainWorkingSet).toList() ?? [];
      final targetRepMax = exercise.targetRepMax;
      final allWorkingSetsHitCeiling = workingSets.length >= typicalSets &&
          workingSets.every((s) => s.reps >= targetRepMax);
      
      switch (analysis.style) {
        case ProgressionStyle.strengthLowRep:
          if (currentReps >= 5) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase load to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg for low-rep strength sets.';
          } else {
            recommendationText = 'Maintain ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and push to hit 5 reps.';
          }
          break;
        case ProgressionStyle.ascendingWeight:
          final nextW = currentWeight + increment;
          recommendationText = 'Continue ascending weight. Push top set to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg if RPE was <= 8.';
          break;
        case ProgressionStyle.reversePyramid:
          if (currentReps >= 8) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase first top set weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg, then drop 10% for subsequent sets.';
          } else {
            recommendationText = 'Maintain top set of ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and aim for 8 reps.';
          }
          break;
        case ProgressionStyle.topSetBackOff:
          if (currentReps >= 6) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase heavy top set weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg, maintaining back-off sets.';
          } else {
            recommendationText = 'Maintain heavy top set weight of ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and build reps.';
          }
          break;
        case ProgressionStyle.doubleProgression:
          if (allWorkingSetsHitCeiling) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg since all working sets reached target reps ($targetRepMax).';
          } else {
            recommendationText = 'Maintain ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and attempt to complete all sets at the target first.';
          }
          break;
        case ProgressionStyle.fixedLoadHypertrophy:
          if (allWorkingSetsHitCeiling) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg and drop reps back to ${exercise.targetRepMin}-${exercise.targetRepMax}.';
          } else {
            recommendationText = 'Maintain ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and focus on high-rep endurance across all sets.';
          }
          break;
        case ProgressionStyle.volumeAccumulation:
          if (allWorkingSetsHitCeiling) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg and accumulate sets.';
          } else {
            recommendationText = 'Maintain ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and focus on set consistency.';
          }
          break;
        case ProgressionStyle.fixedWeight:
          if (allWorkingSetsHitCeiling) {
            final nextW = currentWeight + increment;
            recommendationText = 'Increase weight to ${nextW.toStringAsFixed(nextW == nextW.truncateToDouble() ? 0 : 1)} kg since all working sets reached target reps ($targetRepMax).';
          } else {
            recommendationText = 'Maintain ${currentWeight.toStringAsFixed(currentWeight == currentWeight.truncateToDouble() ? 0 : 1)} kg and aim to build reps across all sets.';
          }
          break;
      }
    }

    if (analysis.confidence >= 0.50 && analysis.confidence < 0.80) {
      recommendationText = '💡 Moderate confidence in training style: ${analysis.style.label}. $recommendationText';
    }

    return ProgressionRecommendation(
      style: analysis.style,
      confidence: analysis.confidence,
      reasoning: analysis.reasoning,
      recommendation: recommendationText,
    );
  }

  List<SplitDay> selectableWorkoutDaysFor(DateTime date) {
    final planned = splitDayFor(date);
    final others = trainingDays
        .where((d) => d.weekday != planned?.weekday)
        .toList();
    return [planned, ...others].whereType<SplitDay>().toList();
  }

  SplitDay customWorkoutDay({String name = 'Custom Workout'}) =>
      SplitDay(weekday: 0, name: name, exercises: const []);

  // ── Previous performance display string ──────────────────────────────────
  //
  // Returns compact "Last: W×R, W×R" from main working sets only.

  String lastSessionDisplay(ExerciseEntry? lastEntry) {
    if (lastEntry == null || lastEntry.isEmpty) return '';
    final working = lastEntry.sets.where((s) => s.isMainWorkingSet).toList();
    if (working.isEmpty) {
      // Fall back to all sets if somehow only warm-ups were logged
      final all = lastEntry.sets.take(5);
      final parts = all
          .map(
            (s) =>
                '${s.weight.toStringAsFixed(s.weight == s.weight.truncateToDouble() ? 0 : 1)}×${s.reps}',
          )
          .join(', ');
      return 'Last: $parts (warm-ups)';
    }
    final parts = working
        .take(5)
        .map(
          (s) =>
              '${s.weight.toStringAsFixed(s.weight == s.weight.truncateToDouble() ? 0 : 1)}×${s.reps}',
        )
        .join(', ');
    return 'Last: $parts';
  }

  void trackRecommendationAccepted(String exerciseId, String splitDayName) {
    final key = '$splitDayName:$exerciseId';
    _additionAcceptedCounts[key] = (_additionAcceptedCounts[key] ?? 0) + 1;
    _persist().ignore();
    notifyListeners();
  }

  void trackRecommendationIgnored(String exerciseId, String splitDayName) {
    final key = '$splitDayName:$exerciseId';
    _additionIgnoredCounts[key] = (_additionIgnoredCounts[key] ?? 0) + 1;
    _persist().ignore();
    notifyListeners();
  }

  double getRecommendationAcceptanceRate(String exerciseId, String splitDayName) {
    final key = '$splitDayName:$exerciseId';
    final accepted = _additionAcceptedCounts[key] ?? 0;
    final ignored = _additionIgnoredCounts[key] ?? 0;
    final total = accepted + ignored;
    if (total == 0) return 0.0;
    return accepted / total;
  }

  // ── Custom exercise write API ─────────────────────────────────────────────

  /// Adds [exercise] and returns the one to use: itself, or the exercise it
  /// already is when the name says so (making "Forearm Machine" again gives
  /// back the first one, with its history).
  Future<Exercise> addCustomExercise(Exercise exercise) async {
    final same = sameNamed(exercise.name, exercise.muscleGroup);
    if (same != null && same.id != exercise.id) return same;
    _customExercises.removeWhere((e) => e.id == exercise.id);
    _customExercises.add(exercise);
    _splitUpdatedAt = DateTime.now();
    _joinSameNames();
    _applyIdentity();
    _publishCustomExercises();
    await _persist();
    notifyListeners();

    // Sync to cloud
    CloudSyncService.instance.syncWorkoutSplitBackground(split, _customExercises);
    return ExerciseIdentity.instance.canonical(exercise);
  }

  /// The exercise that already has [name], in any spelling: one of the
  /// person's own, or the library's.
  Exercise? sameNamed(String name, String muscle) {
    final key = ExerciseDuplicates.nameKey(name);
    if (key.isEmpty) return null;
    for (final e in _customExercises) {
      if (ExerciseDuplicates.nameKey(e.name) == key && ExerciseDuplicates.muscleFits(e.muscleGroup, muscle)) return e;
    }
    final own = ExerciseLibraryService.instance.names[key];
    return own != null && ExerciseDuplicates.muscleFits(own.muscleGroup, muscle)
        ? ExerciseIdentity.instance.canonical(own)
        : null;
  }

  /// The exercise [name] is probably a misspelling or a reordering of.
  Exercise? closeTo(String name, String muscle) => ExerciseDuplicates.closest(
        name,
        muscle,
        customs: _customExercises,
        library: ExerciseLibraryService.instance.named,
      );

  /// What the split row carries as custom exercises: the person's own, and
  /// the ones folded into another (so a merge follows them to a new phone).
  List<Map<String, dynamic>> get customExercisesJson => [
        for (final e in _customExercises) e.toJson(),
        for (final m in ExerciseIdentity.instance.rules) m.toJson(),
      ];

  /// Reads [customExercisesJson]: takes in its merges and returns the
  /// exercises that stand on their own.
  static List<Exercise> readCustomExercises(List<dynamic> json) {
    final out = <String, Exercise>{};
    for (final raw in json) {
      if (raw is! Map<String, dynamic>) continue;
      final rule = ExerciseMerge.fromJson(raw);
      if (rule == null) {
        final e = Exercise.fromJson(raw);
        out[e.id] = e;
        continue;
      }
      ExerciseIdentity.instance.add(rule);
      if (rule.apart && rule.from.id.startsWith('custom_')) out.putIfAbsent(rule.from.id, () => rule.from);
    }
    return [
      for (final e in out.values)
        if (ExerciseIdentity.instance.idOf(e.id) == e.id) e,
    ];
  }

  /// How many workouts each exercise id appears in.
  Map<String, int> get _workoutsLogged {
    final out = <String, int>{};
    for (final s in _sessions) {
      for (final id in {for (final e in s.entries) e.exercise.id}) {
        out[id] = (out[id] ?? 0) + 1;
      }
    }
    return out;
  }

  /// How many workouts [id] appears in.
  int workoutsWith(String id) {
    final own = ExerciseIdentity.instance.idOf(id);
    return _sessions.where((s) => s.entries.any((e) => e.exercise.id == own)).length;
  }

  /// Joins custom exercises that carry the name of another one. Returns
  /// whether any were.
  bool _joinSameNames() {
    if (_customExercises.isEmpty) return false;
    final identity = ExerciseIdentity.instance;
    var joined = false;
    for (final m in ExerciseDuplicates.sameName(
      customs: _customExercises,
      logged: _workoutsLogged,
      library: ExerciseLibraryService.instance.names,
      settled: (id) => identity.keptApart(id) || identity.idOf(id) != id,
      at: DateTime.now(),
    )) {
      joined |= identity.add(m);
    }
    return joined;
  }

  /// Puts every loaded workout, the split and the draft under the one id of
  /// each exercise. Returns whether anything moved.
  bool _applyIdentity() {
    final identity = ExerciseIdentity.instance;
    var moved = false;
    final sessions = [for (final s in _sessions) identity.canonicalSession(s)];
    for (var i = 0; i < sessions.length && !moved; i++) {
      moved = !identical(sessions[i], _sessions[i]);
    }
    if (moved) _sessions = sessions;
    final split = _split;
    if (split != null) {
      final next = identity.canonicalSplit(split);
      if (!identical(next, split)) {
        _split = next;
        moved = true;
      }
    }
    final draft = _draftSession;
    if (draft != null) {
      final next = identity.canonicalSession(draft);
      if (!identical(next, draft)) {
        _draftSession = next;
        moved = true;
      }
    }
    final before = _customExercises.length;
    _customExercises = [for (final e in _customExercises) if (identity.idOf(e.id) == e.id) e];
    return moved || _customExercises.length != before;
  }

  /// After a load: joins same names, applies every merge, and keeps the
  /// result. The split row is not uploaded here: before the cloud copy has
  /// been read, this phone's split may be the older one
  /// ([settleExercisesWithCloud] sends the merges).
  Future<void> _settleExercises() async {
    final joined = _joinSameNames();
    final moved = _applyIdentity();
    if (!joined && !moved) return;
    _publishCustomExercises();
    await _persist();
    notifyListeners();
  }

  /// The catalog loads beside the workouts and can come second: the names in
  /// it are matched once it is there.
  void _onLibraryLoaded() {
    if (!_ready || _matchedLibrary || !ExerciseLibraryService.instance.isInitialized) return;
    _matchedLibrary = true;
    _settleExercises().then((_) => settleExercisesWithCloud(null)).ignore();
  }

  bool _matchedLibrary = false;
  bool _watchingLibrary = false;

  /// Sends the split row when it lacks a merge this phone knows. [cloud] is
  /// the custom exercises just read from it; null after a later change, once
  /// the cloud copy has been read in this session.
  Future<void> settleExercisesWithCloud(List<dynamic>? cloud) async {
    if (cloud != null) {
      _cloudRules = {
        for (final raw in cloud)
          if (raw is Map<String, dynamic>)
            if (ExerciseMerge.fromJson(raw) case final m?) m.from.id: m.at,
      };
    }
    final known = _cloudRules;
    if (known == null || _currentUserId == null) return;
    final missing = ExerciseIdentity.instance.rules.any((m) => known[m.from.id]?.isBefore(m.at.toUtc()) ?? true);
    if (!missing) return;
    _cloudRules = {for (final m in ExerciseIdentity.instance.rules) m.from.id: m.at.toUtc()};
    _splitUpdatedAt = DateTime.now();
    await _persist();
    await CloudSyncService.instance.syncWorkoutSplitBackground(split, _customExercises);
  }

  /// The merges the cloud's split row has; null until it has been read.
  Map<String, DateTime>? _cloudRules;

  /// Merges in force, newest first: what the app joined and what the person
  /// did.
  List<ExerciseMerge> get exerciseMerges => ExerciseIdentity.instance.merges;

  /// Custom exercises that look like another one, for the person to decide.
  List<DuplicateSuggestion> get duplicateSuggestions {
    if (_customExercises.isEmpty) return const [];
    final library = ExerciseLibraryService.instance.named;
    final key = (
      ExerciseIdentity.instance.revision,
      library.length,
      Object.hashAll([for (final e in _customExercises) Object.hash(e.id, e.name)]),
    );
    if (key != _suggestedFor) {
      _suggestedFor = key;
      _suggested = ExerciseDuplicates.similar(
        customs: _customExercises,
        library: library,
        logged: _workoutsLogged,
        settled: ExerciseIdentity.instance.keptApart,
        meant: _meant,
      );
    }
    return _suggested;
  }

  /// The library exercise whose demo [e] borrows: the same movement in other
  /// words, or a typo of it.
  static Exercise? _meant(Exercise e) {
    final id = ExerciseMediaService.instance.resolveMedia(exercise: e).canonicalId;
    final d = id == null ? null : ExerciseLibraryService.instance.getById(id);
    return d == null || d.id.startsWith('custom_') || !ExerciseDuplicates.muscleFits(e.muscleGroup, d.muscleGroup)
        ? null
        : ExerciseDuplicates.plainly(d);
  }

  Object? _suggestedFor;
  List<DuplicateSuggestion> _suggested = const [];

  static const _kMergesSeen = 'exercise_merges_seen_v1';
  DateTime? _mergesSeenAt;

  /// Merges the app made that the person has not been shown yet.
  int get newMerges {
    final seen = _mergesSeenAt;
    return ExerciseIdentity.instance.merges.where((m) => m.auto && (seen == null || m.at.isAfter(seen))).length;
  }

  void markMergesSeen() {
    if (newMerges == 0) return;
    final now = _mergesSeenAt = DateTime.now();
    final key = ScopedPrefs.key(_kMergesSeen, _currentUserId);
    SharedPreferences.getInstance().then((p) => p.setString(key, now.toIso8601String())).ignore();
    notifyListeners();
  }

  /// The person says each [pairs] is one exercise: their histories join under
  /// the second.
  Future<void> mergeExercises(Iterable<({Exercise from, Exercise into})> pairs) async {
    final now = DateTime.now();
    var changed = false;
    for (final p in pairs) {
      final into = ExerciseIdentity.instance.canonical(p.into);
      if (into.id == p.from.id) continue;
      changed |= ExerciseIdentity.instance.add(ExerciseMerge(from: p.from, into: into, at: now));
    }
    if (changed) await _saveExerciseRules();
  }

  /// Not the same after all: [from] stands on its own again, with the
  /// workouts logged under it, and is not joined again by itself. Works for a
  /// merge in force and for a suggestion turned down.
  Future<void> keepApart(Exercise from, Exercise into) async {
    final identity = ExerciseIdentity.instance;
    if (identity.separate(from.id) == null) {
      identity.add(ExerciseMerge(from: from, into: into, at: DateTime.now(), apart: true));
    }
    _standAlone(from);
    await _saveExerciseRules();
  }

  /// Takes back the last answer about [from], merged or kept apart: it is
  /// its own exercise again and the question is open.
  Future<void> takeBackExerciseRule(Exercise from) async {
    if (ExerciseIdentity.instance.forget(from.id) == null) return;
    _standAlone(from);
    await _saveExerciseRules();
  }

  void _standAlone(Exercise from) {
    _sessions = [for (final s in _sessions) ExerciseIdentity.givenBack(s, from)];
    final draft = _draftSession;
    if (draft != null) _draftSession = ExerciseIdentity.givenBack(draft, from);
    if (from.id.startsWith('custom_') && !_customExercises.any((e) => e.id == from.id)) {
      _customExercises = [..._customExercises, from];
    }
  }

  /// A custom exercise's new name (a typo fixed), in its history too.
  Future<void> renameCustomExercise(String id, String name) async {
    final at = _customExercises.indexWhere((e) => e.id == id);
    final clean = name.trim();
    if (at < 0 || clean.isEmpty || clean == _customExercises[at].name) return;
    final renamed = _customExercises[at].copyWith(name: clean);
    Exercise named(Exercise e) => e.id == id ? e.copyWith(name: clean) : e;
    WorkoutSession inSession(WorkoutSession s) => !s.entries.any((e) => e.exercise.id == id)
        ? s
        : s.copyWith(entries: [for (final e in s.entries) e.copyWith(exercise: named(e.exercise))]);
    _customExercises = [for (final e in _customExercises) e.id == id ? renamed : e];
    final draft = _draftSession;
    if (draft != null) _draftSession = inSession(draft);
    for (final (i, s) in _sessions.indexed.toList()) {
      final next = inSession(s);
      if (identical(next, s)) continue;
      _sessions[i] = next;
      _unsyncedSessionIds.add(s.id);
    }
    _split = _split?.copyWith(days: [
      for (final d in _split!.days) d.copyWith(exercises: [for (final e in d.exercises) named(e)]),
    ]);
    await _persistSyncSets();
    await _saveExerciseRules();
  }

  Future<void> _saveExerciseRules() async {
    _splitUpdatedAt = DateTime.now();
    _joinSameNames();
    _applyIdentity();
    _publishCustomExercises();
    await _persist();
    notifyListeners();
    CloudSyncService.instance.syncWorkoutSplitBackground(split, _customExercises).ignore();
  }

  Future<void> removeCustomExercise(String id) async {
    _customExercises.removeWhere((e) => e.id == id);
    _splitUpdatedAt = DateTime.now();
    _publishCustomExercises();
    await _persist();
    notifyListeners();

    // Sync to cloud
    CloudSyncService.instance.syncWorkoutSplitBackground(split, _customExercises);
  }

  /// Hands the custom exercises to the exercise library, so the picker and
  /// search find them on every day, not only right after they were made.
  void _publishCustomExercises() =>
      ExerciseLibraryService.instance.registerCustomExercises(_customExercises);

  /// Custom exercises that only live inside logged sessions (made before the
  /// library kept them, or lost to an older cloud copy) join the library.
  /// Returns whether any were added.
  bool _adoptLoggedCustomExercises(Iterable<WorkoutSession> sessions) {
    final known = {for (final e in _customExercises) e.id};
    var added = false;
    for (final s in sessions) {
      for (final entry in s.entries) {
        final ex = entry.exercise;
        if (ex.id.startsWith('custom_') && ExerciseIdentity.instance.idOf(ex.id) == ex.id && known.add(ex.id)) {
          _customExercises.add(ex);
          added = true;
        }
      }
    }
    return added;
  }

  // ── Write API ────────────────────────────────────────────────────────────

  /// A finished session's id, from the id its draft carried: one workout
  /// keeps one id, so finishing it again (a draft resumed after Finish)
  /// replaces the first save instead of adding a second session.
  static String finishedIdFor(String draftId) =>
      draftId.startsWith('ws_draft_') ? 'ws_${draftId.substring(9)}' : draftId;

  /// True when [draft] belongs to a session that has already been saved.
  bool _isAlreadySaved(WorkoutSession draft) {
    final id = finishedIdFor(draft.id);
    return _sessions.any((s) => s.id == id);
  }

  /// What a session did, set by set: two sessions with the same day, split
  /// day and sets are one workout saved twice.
  static String _fingerprint(WorkoutSession s) => [
        dateKey(s.date),
        s.splitDayName,
        for (final e in s.entries)
          if (!e.isSkipped && e.sets.isNotEmpty) ...[
            e.exercise.id,
            for (final x in e.sets)
              '${x.weight}/${x.reps}/${x.setType.name}/${x.externalLoadKg}/${x.durationSeconds}/${x.distanceMeters}',
          ],
      ].join('|');

  /// Repairs workouts saved twice by older builds (Finish, app closed on the
  /// summary, resumed, Finish again): keeps the first save of each identical
  /// session, tombstones the copies and deletes them from the cloud.
  Future<void> _dropDuplicateSessions() async {
    final seen = <String>{};
    final dupes = <WorkoutSession>[];
    for (final s in _sessions) {
      if (s.isEmpty || s.totalSets == 0) continue;
      if (!seen.add(_fingerprint(s))) dupes.add(s);
    }
    if (dupes.isEmpty) return;
    final ids = {for (final s in dupes) s.id};
    debugPrint('[WorkoutService] Dropping ${ids.length} duplicate session(s)');
    _sessions.removeWhere((s) => ids.contains(s.id));
    _tombstone(ids);
    await _persistSyncSets();
    await _persist();
    notifyListeners();
    _sendCloudDelete(ids);
  }

  /// Records [ids] as deleted here, with their cloud delete still to come.
  void _tombstone(Iterable<String> ids) {
    for (final id in ids) {
      _deletedSessionIds
        ..remove(id)
        ..add(id);
      _unconfirmedDeleteIds.add(id);
      _unsyncedSessionIds.remove(id);
    }
    _trimDeletedIds();
  }

  /// Caps the tombstone list, dropping the oldest confirmed ones only.
  void _trimDeletedIds() {
    var excess = _deletedSessionIds.length - _maxDeletedSessionIds;
    for (var i = 0; excess > 0 && i < _deletedSessionIds.length;) {
      if (_unconfirmedDeleteIds.contains(_deletedSessionIds[i])) {
        i++;
      } else {
        _deletedSessionIds.removeAt(i);
        excess--;
      }
    }
  }

  /// Deletes [ids] from the cloud now; marks them confirmed if it lands.
  /// If not (offline), the next drain retries.
  void _sendCloudDelete(Set<String> ids) {
    final uid = _currentUserId;
    if (uid == null) return;
    try {
      CloudSyncService.instance
          .deleteWorkoutSessions(ids, expectedUserId: uid)
          .then((ok) => ok ? confirmCloudDeletes(ids, userId: uid) : null)
          .catchError((_) {})
          .ignore();
    } catch (_) {}
  }

  Future<void> saveSession(WorkoutSession session) async {
    // What this save changes in memory, so a failed disk write is rolled
    // back instead of leaving an edit on screen that was never stored.
    final sessionsBefore = List<WorkoutSession>.of(_sessions);
    final customBefore = List<Exercise>.of(_customExercises);
    final deletedBefore = List<String>.of(_deletedSessionIds);
    final unconfirmedBefore = Set<String>.of(_unconfirmedDeleteIds);
    final unsyncedBefore = Set<String>.of(_unsyncedSessionIds);
    final draftBefore = _draftSession;
    final draftStartedBefore = _draftStartedAt;

    session = ExerciseIdentity.instance.canonicalSession(session);
    _sessions.removeWhere((s) => s.id == session.id);
    _sessions.add(session);
    if (_adoptLoggedCustomExercises([session])) _publishCustomExercises();
    // Saving a session again (e.g. Undo) brings it back for good.
    _deletedSessionIds.remove(session.id);
    _unconfirmedDeleteIds.remove(session.id);
    // Queued for upload until the cloud confirms it (see
    // CloudSyncService.syncPendingWorkouts).
    _unsyncedSessionIds.add(session.id);
    _sortAndTrimSessions();

    // Once explicitly saved to active history, dispose of any matching draft.
    if (_draftSession?.splitDayName == session.splitDayName ||
        (_draftSession != null && finishedIdFor(_draftSession!.id) == session.id)) {
      _draftSession = null;
      _draftStartedAt = null;
    }

    // The upload queue's write starts with the session's, so a crash right
    // after the save cannot lose the retry.
    final queued = _persistSyncSets();
    // The caller only drops its draft / recovery copy once this landed on
    // disk, so a failed write must reach it.
    try {
      await _persist(rethrowErrors: true);
    } catch (_) {
      _sessions = sessionsBefore;
      if (_customExercises.length != customBefore.length) {
        _customExercises = customBefore;
        _publishCustomExercises();
      }
      _deletedSessionIds
        ..clear()
        ..addAll(deletedBefore);
      _unconfirmedDeleteIds
        ..clear()
        ..addAll(unconfirmedBefore);
      _unsyncedSessionIds
        ..clear()
        ..addAll(unsyncedBefore);
      _draftSession = draftBefore;
      _draftStartedAt = draftStartedBefore;
      // The sync-state write that started with this save described the
      // rolled-back state; put the restored one on disk after it.
      await queued;
      await _persistSyncSets();
      // Anything that rebuilt during the failed write showed the save;
      // listeners hear the rollback so no screen keeps showing it.
      notifyListeners();
      rethrow;
    }
    await queued;
    if (!session.isEmpty && _recordSessionOnDay(session.date, session.splitDayName)) {
      await PersistenceService.saveDayLogsAndSync(session.date);
    }
    NutritionTargetEngine.instance.refreshTargetForDate(session.date).ignore();
    notifyListeners();

    // Background cloud sync
    try {
      CloudSyncService.instance.syncWorkoutBackground(session).catchError((_) {}).ignore();
    } catch (_) {}
    await _dropDuplicateSessions();
  }

  Future<void> deleteSession(String id) async {
    final matches = _sessions.where((s) => s.id == id).toList();
    if (matches.isEmpty) return;
    final sessionDate = matches.first.date;
    _sessions.removeWhere((s) => s.id == id);
    _tombstone({id});
    await _persistSyncSets();
    await _persist();
    if (_clearSessionFromDay(sessionDate, matches.first.splitDayName)) {
      await PersistenceService.saveDayLogsAndSync(sessionDate);
    }
    NutritionTargetEngine.instance.refreshTargetForDate(sessionDate).ignore();
    notifyListeners();

    // Delete the cloud copy too, or hydration would bring it back. If this
    // fails (offline), the tombstone keeps it hidden and stays unconfirmed
    // until a later drain (or hydration) gets the delete through.
    _sendCloudDelete({id});
  }

  // ── Cloud sync bookkeeping (see CloudSyncService.syncPendingWorkouts) ────

  WorkoutSession? _sessionById(String id) {
    for (final s in _sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Saved sessions still to upload, oldest first. Ids whose session is
  /// gone (deleted, or replaced as a duplicate) leave the queue.
  List<WorkoutSession> pendingUploadSessions() {
    if (!_ready) return const [];
    final out = <WorkoutSession>[];
    final gone = <String>[];
    for (final id in _unsyncedSessionIds) {
      final s = _sessionById(id);
      if (s == null || isSessionDeleted(id)) {
        gone.add(id);
      } else {
        out.add(s);
      }
    }
    if (gone.isNotEmpty) {
      _unsyncedSessionIds.removeAll(gone);
      _persistSyncSets().ignore();
    }
    return out..sort((a, b) => a.date.compareTo(b.date));
  }

  /// [uploaded] reached the cloud for [userId]. A session saved again while
  /// its upload ran stays queued: the newer copy still has to go up.
  Future<void> markSessionsSynced(Iterable<WorkoutSession> uploaded,
      {required String userId}) async {
    if (_currentUserId != userId) return;
    var changed = false;
    for (final s in uploaded) {
      final current = _sessionById(s.id);
      if (current != null && !identical(current, s)) continue;
      changed |= _unsyncedSessionIds.remove(s.id);
    }
    if (changed) await _persistSyncSets();
  }

  /// The cloud delete of [ids] went through for [userId]: their tombstones
  /// may now make room under the cap (they still hide the sessions).
  Future<void> confirmCloudDeletes(Iterable<String> ids,
      {required String userId}) async {
    if (_currentUserId != userId) return;
    var changed = false;
    for (final id in ids) {
      changed |= _unconfirmedDeleteIds.remove(id);
    }
    if (!changed) return;
    _trimDeletedIds();
    await _persistSyncSets();
  }

  /// Hydration found these deleted sessions still in the cloud: their delete
  /// is not done, whatever an earlier run believed.
  Future<void> markCloudDeletesPending(Iterable<String> ids) async {
    var changed = false;
    for (final id in ids) {
      if (isSessionDeleted(id)) changed |= _unconfirmedDeleteIds.add(id);
    }
    if (changed) await _persistSyncSets();
  }

  /// Writes the tombstones and both sync queues for the loaded user. The key
  /// and contents are taken now, so a later sign-out cannot redirect them.
  Future<void> _persistSyncSets() async {
    if (!_ready) return;
    final uid = _currentUserId;
    final deleted = List<String>.of(_deletedSessionIds);
    final unconfirmed = _unconfirmedDeleteIds.toList();
    final unsynced = _unsyncedSessionIds.toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(ScopedPrefs.key(_kDeletedSessionIds, uid), deleted);
      await prefs.setStringList(
          ScopedPrefs.key(_kUnconfirmedDeleteIds, uid), unconfirmed);
      await prefs.setStringList(
          ScopedPrefs.key(_kUnsyncedSessionIds, uid), unsynced);
    } catch (e) {
      debugPrint('[WorkoutService] sync-state persist error: $e');
    }
  }

  /// Keeps [_sessions] sorted by date, oldest first (sessions with the same
  /// date keep their order), and at most [_maxSessions] long by dropping the
  /// oldest by date. A session not yet uploaded is never dropped: this
  /// device holds its only copy.
  void _sortAndTrimSessions() {
    final indexed = _sessions.indexed.toList()
      ..sort((a, b) {
        final byDate = a.$2.date.compareTo(b.$2.date);
        return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
      });
    _sessions = [for (final e in indexed) e.$2];
    var excess = _sessions.length - _maxSessions;
    if (excess <= 0) return;
    final kept = <WorkoutSession>[];
    for (final s in _sessions) {
      if (excess > 0 && !_unsyncedSessionIds.contains(s.id)) {
        excess--;
        continue;
      }
      kept.add(s);
    }
    _sessions = kept;
  }

  /// The day screen shows what was actually trained: a saved session sets the
  /// day's pick (Push → Push, even if the split said Pull).
  bool _recordSessionOnDay(DateTime date, String splitDayName) {
    final log = logFor(date);
    final gym = log.gymDay;
    if (gym != null && gym.manual && gym.didGym && gym.splitDayName == splitDayName) return false;
    log.gymDay = (gym ?? const GymDay.unpicked()).withSession(splitDayName);
    return true;
  }

  /// Deleting the day's last session drops the pick it made, so the day goes
  /// back to the split (or another remaining session).
  bool _clearSessionFromDay(DateTime date, String splitDayName) {
    final remaining = sessionsForDate(date).where((s) => !s.isEmpty).toList();
    final log = dayLogStore[dateKey(date)];
    final gym = log?.gymDay;
    if (log == null || gym == null) return false;
    if (remaining.isNotEmpty) {
      log.gymDay = gym.withSession(remaining.first.splitDayName);
      return true;
    }
    if (gym.manual && gym.didGym && gym.splitDayName == splitDayName) {
      log.gymDay = gym.withoutPick();
      return true;
    }
    return false;
  }

  /// [stillCurrent] (cloud hydration) must still hold when the merge starts;
  /// otherwise the sessions belong to a session that has ended and are
  /// dropped.
  Future<void> bulkImportCloudSessions(
    List<WorkoutSession> importedSessions, {
    bool Function()? stillCurrent,
  }) async {
    if (stillCurrent != null && !stillCurrent()) return;
    // At the cap, a cloud session older than every session kept here is one
    // this device already trimmed: importing it would only trim it again.
    final oldestKept = _sessions.length >= _maxSessions && _sessions.isNotEmpty
        ? _sessions.first.date
        : null;
    var added = false;
    for (final session in importedSessions) {
      if (isSessionDeleted(session.id)) continue;
      if (oldestKept != null && session.date.isBefore(oldestKept)) continue;
      _sessions.removeWhere((s) => s.id == session.id);
      _sessions.add(ExerciseIdentity.instance.canonicalSession(session));
      added = true;
    }
    if (!added) return;
    // Cloud rows arrive in any order: re-sort, then trim the oldest by date.
    _sortAndTrimSessions();

    await _persist();
    notifyListeners();
    await _dropDuplicateSessions();
    await _settleExercises();
  }

  /// Bumped on every draft write. See [draftListenable].
  final ValueNotifier<int> _draftRevision = ValueNotifier<int>(0);

  /// Fires on every draft write, and whenever the service itself notifies.
  /// Service listeners hear a draft only when it starts, ends, or is handed
  /// back with `announce` (the session screen does that on leaving), so a set
  /// logged mid-workout no longer rebuilds every screen that reads history.
  late final Listenable draftListenable = Listenable.merge([this, _draftRevision]);

  Future<void> saveDraftSession(
    WorkoutSession session, {
    DateTime? startedAt,
    bool announce = false,
  }) async {
    // A late write (app closed on the summary screen) must not bring a
    // finished workout back as something to resume.
    if (_isAlreadySaved(session)) return;
    final starting = _draftSession?.id != session.id;
    _draftSession = session;
    // Only set startedAt on first save (crash recovery: preserve original start time).
    _draftStartedAt ??= startedAt ?? DateTime.now();
    _draftRevision.value++;
    await _persist();
    if (starting || announce) notifyListeners();
  }

  Future<void> clearDraftSession() async {
    final sessionDate = _draftSession?.date ?? DateTime.now();
    if (_draftSession == null && _draftStartedAt == null) return;
    _draftSession = null;
    _draftStartedAt = null;
    await _persist();
    NutritionTargetEngine.instance.refreshTargetForDate(sessionDate).ignore();
    notifyListeners();
  }

  Future<void> saveSplit(WorkoutSplit newSplit) async {
    _split = newSplit;
    _setupDone = true;
    _splitUpdatedAt = DateTime.now();
    await _persist();
    NutritionTargetEngine.instance.refreshTargetForDate(DateTime.now()).ignore();
    notifyListeners();

    // Sync to cloud
    try {
      CloudSyncService.instance.syncWorkoutSplitBackground(newSplit, _customExercises).catchError((_) {}).ignore();
    } catch (_) {}
  }

  /// One tap from the Train tab: start on the Developer's Choice. Saved as this
  /// user's own copy, so later edits stay theirs.
  Future<void> adoptDevelopersChoice() => saveSplit(developersChoiceSplit);

  Future<void> loadSplitAndCustomExercisesFromCloud(
    WorkoutSplit cloudSplit,
    List<Exercise> cloudCustomExercises, {
    DateTime? cloudUpdatedAt,
    bool Function()? stillCurrent,
  }) async {
    if (stillCurrent != null && !stillCurrent()) return;
    _split = cloudSplit;
    // Merge, never replace: a custom exercise made offline (not yet in the
    // cloud copy) must survive the hydrate.
    final cloudIds = {for (final e in cloudCustomExercises) e.id};
    _customExercises = [
      ...cloudCustomExercises,
      for (final e in _customExercises)
        if (!cloudIds.contains(e.id)) e,
    ];
    _adoptLoggedCustomExercises(_sessions);
    _applyIdentity();
    _publishCustomExercises();
    _setupDone = true;
    _splitUpdatedAt = cloudUpdatedAt ?? DateTime.now();
    await _persist();
    notifyListeners();
    await _settleExercises();
  }

  // ── Lifecycle ────────────────────────────────────────────────────────────

  /// Another account's merges are not this one's.
  void _forgetIdentity() {
    ExerciseIdentity.instance.clear();
    _mergesSeenAt = null;
    _cloudRules = null;
    _matchedLibrary = false;
  }

  /// Load for specific authenticated user
  Future<void> initForUser(String userId, {SharedPreferences? prefsOverride}) async {
    _materializeQueuedWrite();
    _currentUserId = userId;
    _ready = false;
    await init(prefsOverride: prefsOverride);
  }

  /// Flush in-memory state without deleting persisted disk stores
  void clearMemory() {
    // A write still waiting in the chain keeps the state it was asked to save
    // (and its key), not the empty state below.
    _materializeQueuedWrite();
    _deletedSessionIds.clear();
    _unconfirmedDeleteIds.clear();
    _unsyncedSessionIds.clear();
    _split = null;
    _sessions = [];
    _customExercises = [];
    _forgetIdentity();
    _publishCustomExercises();
    _draftSession = null;
    _draftStartedAt = null;
    _setupDone = false;
    _ready = false;
    _currentUserId = null;
    _splitUpdatedAt = DateTime.fromMillisecondsSinceEpoch(0);
    _additionAcceptedCounts.clear();
    _additionIgnoredCounts.clear();
    _sleepHours = null;
    _hrvRmssd = null;
    _hrvBaseline = null;
    notifyListeners();
  }

  Future<void> init({SharedPreferences? prefsOverride}) async {
    if (_ready) return;
    // Never read the store while a write for it is still queued.
    await flushPendingWrites();
    try {
      final prefs = prefsOverride ?? await SharedPreferences.getInstance();
      _deletedSessionIds
        ..clear()
        ..addAll(prefs.getStringList(
                ScopedPrefs.key(_kDeletedSessionIds, _currentUserId)) ??
            const []);
      // Builds before this list existed never confirmed a delete: treat
      // every tombstone as unconfirmed (the next drain confirms them).
      final unconfirmed = prefs.getStringList(
          ScopedPrefs.key(_kUnconfirmedDeleteIds, _currentUserId));
      _unconfirmedDeleteIds
        ..clear()
        ..addAll(unconfirmed ?? _deletedSessionIds);
      final unsynced = prefs.getStringList(
          ScopedPrefs.key(_kUnsyncedSessionIds, _currentUserId));
      _unsyncedSessionIds
        ..clear()
        ..addAll(unsynced ?? const []);
      final raw = ScopedPrefs.getString(prefs, _kData, _currentUserId);
      _forgetIdentity(); // this account's merges come from its own data
      _mergesSeenAt = DateTime.tryParse(ScopedPrefs.getString(prefs, _kMergesSeen, _currentUserId) ?? '');
      if (raw != null) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        // Load each field independently so a corrupted session list doesn't
        // wipe the split config or the setupDone flag.
        _setupDone = data['setupDone'] as bool? ?? false;
        if (data['splitUpdatedAt'] != null) {
          try {
            _splitUpdatedAt = DateTime.parse(data['splitUpdatedAt'] as String);
          } catch (e) {
            debugPrint('[WorkoutService] splitUpdatedAt parse error: $e');
          }
        }
        if (data['split'] != null) {
          try {
            _split = WorkoutSplit.fromJson(data['split'] as Map<String, dynamic>);
          } catch (e) {
            debugPrint('[WorkoutService] split parse error: $e, keeping default');
          }
        }
        try {
          _sessions = (data['sessions'] as List<dynamic>? ?? [])
              .map((s) => WorkoutSession.fromJson(s as Map<String, dynamic>))
              .toList();
          // Builds before the upload queue existed dropped a failed upload
          // for good: queue every stored session once (upserts are
          // idempotent), so none is missing from the cloud.
          if (unsynced == null) {
            _unsyncedSessionIds.addAll(_sessions.map((s) => s.id));
          }
          // Older builds appended cloud sessions unsorted.
          _sortAndTrimSessions();
          debugPrint('[WorkoutService] Loaded ${_sessions.length} sessions for user: $_currentUserId (key: $_currentPrefKey)');
        } catch (e) {
          debugPrint('[WorkoutService] sessions parse error: $e, starting with empty list');
          _sessions = [];
        }
        try {
          _customExercises = readCustomExercises(data['customExercises'] as List<dynamic>? ?? const []);
        } catch (e) {
          debugPrint('[WorkoutService] customExercises parse error: $e');
          _customExercises = [];
        }
        if (data['draftSession'] != null) {
          try {
            _draftSession = WorkoutSession.fromJson(data['draftSession'] as Map<String, dynamic>);
          } catch (e) {
            debugPrint('[WorkoutService] draftSession parse error: $e, ignoring');
          }
        }
        if (data['draftStartedAt'] != null) {
          try {
            _draftStartedAt = DateTime.parse(data['draftStartedAt'] as String);
          } catch (e) {
            debugPrint('[WorkoutService] draftStartedAt parse error: $e');
          }
        }
        if (data['additionAcceptedCounts'] != null) {
          try {
            final map = data['additionAcceptedCounts'] as Map<String, dynamic>;
            _additionAcceptedCounts.clear();
            map.forEach((k, v) {
              if (v is int) _additionAcceptedCounts[k] = v;
            });
          } catch (e) {
            debugPrint('[WorkoutService] additionAcceptedCounts parse error: $e');
          }
        }
        if (data['additionIgnoredCounts'] != null) {
          try {
            final map = data['additionIgnoredCounts'] as Map<String, dynamic>;
            _additionIgnoredCounts.clear();
            map.forEach((k, v) {
              if (v is int) _additionIgnoredCounts[k] = v;
            });
          } catch (e) {
            debugPrint('[WorkoutService] additionIgnoredCounts parse error: $e');
          }
        }

        // Fallback: If draftSession was not in data, check kynetix_workout_recovery
        if (_draftSession == null) {
          final recoveryJson =
              ScopedPrefs.getString(prefs, _kRecovery, _currentUserId);
          if (recoveryJson != null) {
            try {
              final rData = jsonDecode(recoveryJson) as Map<String, dynamic>;
              final rawExercises = rData['sessionExercises'] as List<dynamic>?;
              final weightMap = rData['weightSelections'] as Map<String, dynamic>?;
              final repsMap = rData['repsSelections'] as Map<String, dynamic>?;
              final rpeMap = rData['rpeSelections'] as Map<String, dynamic>?;
              final setTypeMap = rData['setTypeSelections'] as Map<String, dynamic>?;
              final selectedIdx = rData['selectedIndex'] as int? ?? 0;
              final timerStarted = rData['timerStartedAt'] as String?;
              final sDate = timerStarted != null ? DateTime.tryParse(timerStarted) ?? DateTime.now() : DateTime.now();

              if (rawExercises != null && rawExercises.isNotEmpty) {
                final restoredEntries = <ExerciseEntry>[];
                for (final exRaw in rawExercises) {
                  final ex = Exercise.fromJson(exRaw as Map<String, dynamic>);
                  final sets = <SetEntry>[];
                  final w = weightMap != null && weightMap.containsKey(ex.id) ? (weightMap[ex.id] as num).toDouble() : 40.0;
                  final r = repsMap != null && repsMap.containsKey(ex.id) ? (repsMap[ex.id] as num).toInt() : 10;
                  final rpe = rpeMap != null && rpeMap.containsKey(ex.id) ? (rpeMap[ex.id] as num).toDouble() : 8.0;
                  SetType type = SetType.normal;
                  if (setTypeMap != null && setTypeMap.containsKey(ex.id)) {
                    try {
                      type = SetType.values.byName(setTypeMap[ex.id] as String);
                    } catch (_) {}
                  }
                  sets.add(SetEntry(
                    weight: w,
                    reps: r,
                    rpe: rpe,
                    setType: type,
                  ));

                  restoredEntries.add(ExerciseEntry(
                    exercise: ex,
                    sets: sets,
                  ));
                }

                final scheduledSplitDay = split.dayFor(sDate.weekday);
                _draftSession = WorkoutSession(
                  id: 'ws_recovered_${sDate.millisecondsSinceEpoch}',
                  date: sDate,
                  splitDayName: scheduledSplitDay?.name ?? 'Shoulders',
                  splitDayWeekday: scheduledSplitDay?.weekday,
                  entries: restoredEntries,
                  lastExerciseIndex: selectedIdx,
                );
                _draftStartedAt = sDate;
                debugPrint('[WorkoutService] Reconstructed draftSession with ${restoredEntries.length} entries from kynetix_workout_recovery');
              }
            } catch (e) {
              debugPrint('[WorkoutService] Error reconstructing draftSession from recovery: $e');
            }
          }
        }
      }
      // A draft left behind by a workout that was already saved is stale.
      if (_draftSession != null && _isAlreadySaved(_draftSession!)) {
        _draftSession = null;
        _draftStartedAt = null;
      }
      _sleepHours = ScopedPrefs.getDouble(prefs, _kSleepHours, _currentUserId);
      _hrvRmssd = ScopedPrefs.getDouble(prefs, _kHrvRmssd, _currentUserId);
      _hrvBaseline =
          ScopedPrefs.getDouble(prefs, _kHrvBaseline, _currentUserId);
    } catch (e) {
      // Only a total JSON decode failure reaches here — individual field
      // failures are caught above, preserving setup config.
      debugPrint('[WorkoutService] load error: $e, starting fresh');
      _split = null;
      _sessions = [];
      _customExercises = [];
      _draftSession = null;
      _draftStartedAt = null;
      _setupDone = false;
      _splitUpdatedAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
    _ready = true;
    final adopted = _adoptLoggedCustomExercises([..._sessions, ?_draftSession]);
    // One exercise, one history, before any screen reads it.
    final joined = _joinSameNames();
    final moved = _applyIdentity();
    _matchedLibrary = ExerciseLibraryService.instance.isInitialized;
    if (!_watchingLibrary) {
      _watchingLibrary = true;
      ExerciseLibraryService.instance.addListener(_onLibraryLoaded);
    }
    _publishCustomExercises();
    notifyListeners();
    if (adopted || joined || moved) await _persist();
    await _dropDuplicateSessions();
  }

  /// Wipes all workout splits, logged sessions, custom exercises, drafts, and setup configuration.
  /// Must be called during account switching (owner ID mismatch) so stale local
  /// data from a previous user is not shown to the newly authenticated user.
  Future<void> clearAll() async {
    // Land queued writes first so none can recreate the keys removed below.
    await flushPendingWrites();
    _lastWorkoutsChangedAt = DateTime.now();
    _deletedSessionIds.clear();
    _unconfirmedDeleteIds.clear();
    _unsyncedSessionIds.clear();
    _split = null;
    _sessions = [];
    _customExercises = [];
    _forgetIdentity();
    _publishCustomExercises();
    _draftSession = null;
    _draftStartedAt = null;
    _setupDone = false;
    _ready = false;
    _splitUpdatedAt = DateTime.fromMillisecondsSinceEpoch(0);
    _additionAcceptedCounts.clear();
    _additionIgnoredCounts.clear();
    _sleepHours = null;
    _hrvRmssd = null;
    _hrvBaseline = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_currentPrefKey);
      await prefs.remove(_kData);
      await prefs.remove(ScopedPrefs.key(_kSleepHours, _currentUserId));
      await prefs.remove(ScopedPrefs.key(_kHrvRmssd, _currentUserId));
      await prefs.remove(ScopedPrefs.key(_kHrvBaseline, _currentUserId));
      await prefs.remove(recoveryPrefKey);
      await prefs.remove(_kSleepHours);
      await prefs.remove(_kHrvRmssd);
      await prefs.remove(_kHrvBaseline);
      await prefs.remove(_kRecovery);
    } catch (e) {
      debugPrint('[WorkoutService] Clear data failed: $e');
    }
    _currentUserId = null;
    _ready = true;
    notifyListeners();
  }

  @visibleForTesting
  void resetReadyForTesting() {
    _ready = false;
  }

  // ── Persistence ──────────────────────────────────────────────────────────

  /// Each stored session's JSON, encoded once. A stored session is never
  /// changed in place (saving again replaces the object), so its text can be
  /// reused: a draft write (every logged set) encodes the draft and the small
  /// fields, not up to [_maxSessions] sessions on the UI thread.
  final Expando<String> _sessionJson = Expando<String>('sessionJson');

  String _encodedSession(WorkoutSession s) => _sessionJson[s] ??= jsonEncode(s.toJson());

  String _encodeState() {
    final head = jsonEncode({
      'setupDone': _setupDone,
      'split': split.toJson(),
      'splitUpdatedAt': _splitUpdatedAt.toIso8601String(),
      'customExercises': customExercisesJson,
      if (_draftSession != null) 'draftSession': _draftSession!.toJson(),
      if (_draftStartedAt != null)
        'draftStartedAt': _draftStartedAt!.toIso8601String(),
      'additionAcceptedCounts': _additionAcceptedCounts,
      'additionIgnoredCounts': _additionIgnoredCounts,
    });
    // `head` is a non-empty JSON object: splice the cached session texts in
    // as its last member, "sessions".
    final out = StringBuffer(head.substring(0, head.length - 1))..write(',"sessions":[');
    for (var i = 0; i < _sessions.length; i++) {
      if (i > 0) out.write(',');
      out.write(_encodedSession(_sessions[i]));
    }
    out.write(']}');
    return out.toString();
  }

  /// Freezes the queued write's payload now (before the in-memory state is
  /// flushed), so it still saves this user's data under this user's key.
  void _materializeQueuedWrite() {
    final queued = _queuedWrite;
    if (queued != null) queued.payload ??= _encodeState();
  }

  /// Completes once every write requested so far has finished (or failed).
  Future<void> flushPendingWrites() => _writeTail ?? Future<void>.value();

  Future<void> _runWrite(_PendingWorkoutWrite write) async {
    // Started: later calls queue a new write with the newer state.
    if (identical(_queuedWrite, write)) _queuedWrite = null;
    final jsonStr = write.payload ?? _encodeState();
    final override = debugWriteOverride;
    if (override != null) {
      await override(write.key, jsonStr);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(write.key, jsonStr);
    if (write.alsoLegacy) await prefs.setString(_kData, jsonStr);
    if (!ok) throw StateError('workout store write was rejected');
  }

  /// Queues a write of the current state. The storage key is fixed now; the
  /// state is encoded when the write starts (or when the session ends, see
  /// [clearMemory]), so a burst of calls becomes one write. Errors are logged;
  /// they only reach the caller with [rethrowErrors] (unawaited callers stay
  /// safe either way).
  Future<void> _persist({bool rethrowErrors = false}) {
    _lastWorkoutsChangedAt = DateTime.now();
    // Nothing loaded (signed out / mid-switch): writing now would replace the
    // stored data with an empty state.
    if (!_ready) return Future<void>.value();
    final key = _currentPrefKey;
    final queued = _queuedWrite;
    final Future<void> done;
    if (queued != null && queued.key == key && queued.payload == null) {
      done = queued.done;
    } else {
      final write =
          _PendingWorkoutWrite(key, alsoLegacy: _currentUserId == null);
      final busy = _writeTail;
      if (busy == null) {
        write.done = _runWrite(write);
      } else {
        _queuedWrite = write;
        write.done = busy.then((_) => _runWrite(write));
      }
      final tail = write.done.catchError((Object e) {
        debugPrint('[WorkoutService] persist error: $e');
      });
      _writeTail = tail;
      tail.whenComplete(() {
        if (identical(_writeTail, tail)) _writeTail = null;
      }).ignore();
      done = write.done;
    }
    return rethrowErrors ? done : done.catchError((Object _) {});
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, bool> splitCompletionThisWeek() {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    final start = DateTime(mon.year, mon.month, mon.day);
    final weekSessions = _sessions.where(
      (s) =>
          !s.isEmpty &&
          !s.date.isBefore(start) &&
          s.date.isBefore(start.add(const Duration(days: 7))),
    );
    final completed = <String, bool>{
      for (final day in trainingDays) day.name: false,
    };
    for (final session in weekSessions) {
      completed[session.splitDayName] = true;
    }
    return completed;
  }

  Future<void> updateSleepAndHrv({
    double? sleepHours,
    double? hrvRmssd,
    double? hrvBaseline,
  }) async {
    _sleepHours = sleepHours;
    _hrvRmssd = hrvRmssd;
    _hrvBaseline = hrvBaseline;

    final prefs = await SharedPreferences.getInstance();
    final uid = _currentUserId;
    final sleepKey = ScopedPrefs.key(_kSleepHours, uid);
    final rmssdKey = ScopedPrefs.key(_kHrvRmssd, uid);
    final baselineKey = ScopedPrefs.key(_kHrvBaseline, uid);
    if (sleepHours != null) {
      await prefs.setDouble(sleepKey, sleepHours);
    } else {
      await prefs.remove(sleepKey);
    }
    if (hrvRmssd != null) {
      await prefs.setDouble(rmssdKey, hrvRmssd);
    } else {
      await prefs.remove(rmssdKey);
    }
    if (hrvBaseline != null) {
      await prefs.setDouble(baselineKey, hrvBaseline);
    } else {
      await prefs.remove(baselineKey);
    }

    try {
      final report = RecoveryService.compute(RecoveryInput(
        sessions: _sessions,
        sleepData: SleepData(durationHours: sleepHours),
        hrvData: HrvData(rmssd: hrvRmssd, baselineRmssd: hrvBaseline),
      ));
      final score = report.overallReadiness;
      
      final historyRaw =
          ScopedPrefs.getString(prefs, _kReadinessHistory, uid);
      final Map<String, dynamic> history = historyRaw != null ? jsonDecode(historyRaw) : {};
      
      history[_dateKey(DateTime.now())] = score;
      
      final keys = history.keys.toList()..sort();
      if (keys.length > 30) {
        for (int i = 0; i < keys.length - 30; i++) {
          history.remove(keys[i]);
        }
      }
      await prefs.setString(
          ScopedPrefs.key(_kReadinessHistory, uid), jsonEncode(history));
    } catch (e) {
      debugPrint('[WorkoutService] Error updating readiness score history: $e');
    }

    notifyListeners();
  }

  /// Calculates the Acute-to-Chronic Workload Ratio (ACWR).
  double calculateAcwr({DateTime? now}) {
    now ??= DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    
    // Acute window: last 7 days (including today)
    final acuteCutoff = todayStart.subtract(const Duration(days: 7));
    
    // Chronic window: last 28 days (including today)
    final chronicCutoff = todayStart.subtract(const Duration(days: 28));

    double acuteVolume = 0.0;
    double chronicVolume = 0.0;

    for (final session in _sessions) {
      if (session.isEmpty) continue;
      
      final sessionDay = DateTime(session.date.year, session.date.month, session.date.day);
      if (sessionDay.isAfter(chronicCutoff) || sessionDay.isAtSameMomentAs(chronicCutoff)) {
        chronicVolume += session.totalWorkingVolume;
        if (sessionDay.isAfter(acuteCutoff) || sessionDay.isAtSameMomentAs(acuteCutoff)) {
          acuteVolume += session.totalWorkingVolume;
        }
      }
    }

    final acuteDaily = acuteVolume / 7.0;
    final chronicDaily = chronicVolume / 28.0;

    if (chronicDaily <= 0) return 1.0; // Baseline default ratio
    return acuteDaily / chronicDaily;
  }

  AcwrBand get acwrBand => acwrBandAt(DateTime.now());

  /// The band for [now]. A ratio needs a baseline: with no session three
  /// weeks back, a first fortnight of training would read as a huge spike.
  /// Below 0.8 is a lighter week than usual, not an extreme one.
  AcwrBand acwrBandAt(DateTime now) {
    final todayStart = DateTime(now.year, now.month, now.day);
    final baselineCutoff = todayStart.subtract(const Duration(days: 21));
    final hasBaseline = _sessions.any((s) => !s.isEmpty && s.date.isBefore(baselineCutoff));
    if (!hasBaseline) return AcwrBand.building;
    final chronicCutoff = todayStart.subtract(const Duration(days: 28));
    final recent = _sessions.any((s) => !s.isEmpty && !s.date.isBefore(chronicCutoff));
    if (!recent) return AcwrBand.low;
    final acwr = calculateAcwr(now: now);
    if (acwr < 0.8) return AcwrBand.low;
    if (acwr <= 1.3) return AcwrBand.normal;
    if (acwr > 1.3 && acwr <= 1.5) return AcwrBand.elevated;
    if (acwr > 1.5 && acwr <= 1.8) return AcwrBand.high;
    return AcwrBand.extreme;
  }

  List<String> recentImprovementHighlights({int limit = 3}) {
    final out = <String>[];
    final bySplit = <String, WorkoutSession>{};
    for (final session
        in _sessions.where((s) => !s.isEmpty).toList().reversed) {
      final prev = bySplit[session.splitDayName];
      if (prev != null) {
        final delta = compareWithPrevious(session, prev);
        final pr = delta.exerciseDeltas.where((d) => d.isPr).toList();
        if (pr.isNotEmpty) {
          out.add('${pr.first.exerciseName}: new PR');
        } else if (delta.isImprovement) {
          out.add('${session.splitDayName}: ${delta.volumeLabel}');
        }
      }
      bySplit[session.splitDayName] = session;
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Computes a list of all [PersonalRecord]s across all logged sessions.
  List<PersonalRecord> getPersonalRecords() {
    final registry = <String, PersonalRecord>{};

    for (final session in _sessions) {
      if (session.isEmpty) continue;
      final dateStr = _dateKey(session.date);

      for (final entry in session.entries) {
        if (entry.isSkipped || entry.sets.isEmpty) continue;
        final ex = entry.exercise;

        // Get or create current record for this exercise
        var rec = registry[ex.id] ?? PersonalRecord(
          exerciseId: ex.id,
          exerciseName: ex.name,
          bestWeight: 0.0,
          bestVolume: 0.0,
          bestEstimatedOneRepMax: 0.0,
          maxRepsAtWeight: {},
          maxRepsAtWeightDate: {},
        );

        double bestWeight = rec.bestWeight;
        String? bestWeightDate = rec.bestWeightDate;
        double bestVolume = rec.bestVolume;
        String? bestVolumeDate = rec.bestVolumeDate;
        double bestEstimated1RM = rec.bestEstimatedOneRepMax;
        String? bestEstimated1RMDate = rec.bestEstimatedOneRepMaxDate;
        final maxRepsAtWeight = Map<double, int>.from(rec.maxRepsAtWeight);
        final maxRepsAtWeightDate = Map<double, String>.from(rec.maxRepsAtWeightDate);

        for (final s in entry.sets) {
          if (s.weight > bestWeight) {
            bestWeight = s.weight;
            bestWeightDate = dateStr;
          }
          if (s.volume > bestVolume) {
            bestVolume = s.volume;
            bestVolumeDate = dateStr;
          }
          if (s.estimatedOneRepMax > bestEstimated1RM) {
            bestEstimated1RM = s.estimatedOneRepMax;
            bestEstimated1RMDate = dateStr;
          }

          final currentMaxReps = maxRepsAtWeight[s.weight] ?? 0;
          if (s.reps > currentMaxReps) {
            maxRepsAtWeight[s.weight] = s.reps;
            maxRepsAtWeightDate[s.weight] = dateStr;
          }
        }

        registry[ex.id] = PersonalRecord(
          exerciseId: ex.id,
          exerciseName: ex.name,
          bestWeight: bestWeight,
          bestWeightDate: bestWeightDate,
          bestVolume: bestVolume,
          bestVolumeDate: bestVolumeDate,
          bestEstimatedOneRepMax: bestEstimated1RM,
          bestEstimatedOneRepMaxDate: bestEstimated1RMDate,
          maxRepsAtWeight: maxRepsAtWeight,
          maxRepsAtWeightDate: maxRepsAtWeightDate,
        );
      }
    }

    return registry.values.toList();
  }

  /// Calculates week-over-week volume change percentage by muscle group.
  /// Returns a Map of muscleGroup -> % change from last week to this week.
  Map<String, double> getWeekOverWeekVolumeChangeByMuscle() {
    final now = DateTime.now();
    final todayMidnight = DateTime(now.year, now.month, now.day);
    final thisMonday = todayMidnight.subtract(Duration(days: now.weekday - 1));
    final lastMonday = thisMonday.subtract(const Duration(days: 7));
    
    final thisWeekStart = thisMonday;
    final thisWeekEnd = thisWeekStart.add(const Duration(days: 7));
    
    final lastWeekStart = lastMonday;
    final lastWeekEnd = lastWeekStart.add(const Duration(days: 7));
    
    final thisWeekVolume = <String, double>{};
    final lastWeekVolume = <String, double>{};
    
    for (final s in _sessions) {
      if (s.isEmpty) continue;
      final d = s.date;
      final isThisWeek = !d.isBefore(thisWeekStart) && d.isBefore(thisWeekEnd);
      final isLastWeek = !d.isBefore(lastWeekStart) && d.isBefore(lastWeekEnd);
      
      if (isThisWeek) {
        for (final entry in s.entries) {
          final muscle = entry.exercise.muscleGroup;
          thisWeekVolume[muscle] = (thisWeekVolume[muscle] ?? 0.0) + entry.workingVolume;
        }
      } else if (isLastWeek) {
        for (final entry in s.entries) {
          final muscle = entry.exercise.muscleGroup;
          lastWeekVolume[muscle] = (lastWeekVolume[muscle] ?? 0.0) + entry.workingVolume;
        }
      }
    }
    
    final results = <String, double>{};
    final allMuscles = {...thisWeekVolume.keys, ...lastWeekVolume.keys};
    for (final muscle in allMuscles) {
      final cur = thisWeekVolume[muscle] ?? 0.0;
      final prev = lastWeekVolume[muscle] ?? 0.0;
      if (prev > 0) {
        results[muscle] = ((cur - prev) / prev) * 100.0;
      } else if (cur > 0) {
        results[muscle] = 100.0;
      } else {
        results[muscle] = 0.0;
      }
    }
    return results;
  }

  /// Returns a Map of muscleGroup -> frequency (sessions/week avg) over the last 4 weeks.
  Map<String, double> getMuscleFrequencyTrends() {
    final now = DateTime.now();
    final todayMidnight = DateTime(now.year, now.month, now.day);
    final cutoff = todayMidnight.subtract(const Duration(days: 28));
    
    final counts = <String, int>{};
    for (final s in _sessions) {
      if (s.isEmpty || s.date.isBefore(cutoff)) continue;
      
      final seenMuscles = <String>{};
      for (final entry in s.entries) {
        if (!entry.isSkipped && entry.sets.isNotEmpty) {
          seenMuscles.add(entry.exercise.muscleGroup);
        }
      }
      for (final m in seenMuscles) {
        counts[m] = (counts[m] ?? 0) + 1;
      }
    }
    
    return counts.map((k, v) => MapEntry(k, v / 4.0));
  }

  /// Detects exercises where performance (top set weight and reps) has not progressed
  /// for at least 3 consecutive sessions spanning 3+ weeks.
  List<String> getPlateauedExercises() {
    final plateaus = <String>[];
    
    // Group history by exercise ID
    final exerciseHistory = <String, List<({DateTime date, ExerciseEntry entry})>>{};
    for (final s in _sessions.reversed) {
      if (s.isEmpty) continue;
      for (final e in s.entries) {
        if (e.isSkipped || e.sets.isEmpty) continue;
        exerciseHistory.putIfAbsent(e.exercise.id, () => []).add((date: s.date, entry: e));
      }
    }
    
    exerciseHistory.forEach((id, history) {
      if (history.length < 3) return;
      
      // Look at the latest session
      final latestEntry = history.first.entry;
      final latestTop = latestEntry.topWorkingSet ?? latestEntry.topSet;
      if (latestTop == null) return;
      
      // Find a session from roughly 3+ weeks (21+ days) ago
      final latestDate = history.first.date;
      int comparisonIndex = -1;
      for (int i = 1; i < history.length; i++) {
        if (latestDate.difference(history[i].date).inDays >= 21) {
          comparisonIndex = i;
          break;
        }
      }
      
      if (comparisonIndex != -1) {
        final compEntry = history[comparisonIndex].entry;
        final compTop = compEntry.topWorkingSet ?? compEntry.topSet;
        if (compTop != null) {
          if (latestTop.weight <= compTop.weight && latestTop.reps <= compTop.reps) {
            plateaus.add(latestEntry.exercise.name);
          }
        }
      }
    });
    
    return plateaus;
  }

  /// Returns true if the readiness score has been low (< 0.6) for the last 3 consecutive days.
  Future<bool> hasRecoveryDeterioration() async {
    final prefs = await SharedPreferences.getInstance();
    final raw =
        ScopedPrefs.getString(prefs, _kReadinessHistory, _currentUserId);
    if (raw == null) return false;
    
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final today = DateTime.now();
    
    int consecutiveLow = 0;
    for (int i = 0; i < 3; i++) {
      final day = today.subtract(Duration(days: i));
      final key = _dateKey(day);
      final score = map[key] as num?;
      if (score != null && score < 0.6) {
        consecutiveLow++;
      } else {
        break;
      }
    }
    return consecutiveLow >= 3;
  }
}
