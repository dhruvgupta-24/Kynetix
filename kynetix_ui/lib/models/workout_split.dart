import 'dart:convert';

import '../data/exercise_classification.dart';

// ─── ExerciseType ─────────────────────────────────────────────────────────────
//
// Used to drive progression logic:
//   barbellCompound → +2.5 kg increments when earned
//   dumbbell        → +2 kg increments (nearest DB increment)
//   cableMachine    → +5 kg stack increments
//   isolation       → reps-first before weight jump
//   bodyweight      → reps first, then added load
//
// The type is derived by ExerciseClassifier (data/exercise_classification.dart),
// which also gives the honest UI label: a leg press is a machine, not a cable,
// and a barbell curl is a barbell isolation lift, not a compound.
//
// This matters: don't suggest the same progression for a deadlift and a
// cable lateral raise. The type drives coaching, not just labelling.

enum ExerciseType {
  barbellCompound, // index 0
  dumbbell, // index 1
  cableMachine, // index 2
  isolation, // index 3
  bodyweight, // index 4, rep-first progression
}

enum ExerciseExecutionMode {
  weightReps,
  bodyweightReps,
  weightedBodyweight,
  timed,
  cardio,
}

// ─── Exercise ─────────────────────────────────────────────────────────────────

class Exercise {
  final String id;
  final String name;
  final String muscleGroup;
  final ExerciseType type;
  final int? defaultRepMin;
  final int? defaultRepMax;
  final int? defaultTargetSets;
  final String? notes;
  final ExerciseExecutionMode executionMode;
  final String? supersetGroupId;

  const Exercise({
    required this.id,
    required this.name,
    required this.muscleGroup,
    required this.type,
    this.defaultRepMin,
    this.defaultRepMax,
    this.defaultTargetSets,
    this.notes,
    this.executionMode = ExerciseExecutionMode.weightReps,
    this.supersetGroupId,
  });

  int get targetSets => defaultTargetSets ?? 3;
  int get prescribedWorkingSets => targetSets;

  int get targetRepMin =>
      defaultRepMin ??
      switch (type) {
        ExerciseType.barbellCompound => 5,
        ExerciseType.dumbbell => 8,
        ExerciseType.cableMachine => 10,
        ExerciseType.isolation => 10,
        ExerciseType.bodyweight => 8,
      };

  int get targetRepMax =>
      defaultRepMax ??
      switch (type) {
        ExerciseType.barbellCompound => 8,
        ExerciseType.dumbbell => 12,
        ExerciseType.cableMachine => 15,
        ExerciseType.isolation => 15,
        ExerciseType.bodyweight => 15,
      };

  String get repRangeLabel => '$targetRepMin-$targetRepMax reps';

  /// Resolves the runtime execution mode, falling back to smart exercise inference
  /// if executionMode is at its default weightReps value.
  ExerciseExecutionMode get effectiveExecutionMode {
    if (executionMode != ExerciseExecutionMode.weightReps) return executionMode;
    final n = name.toLowerCase();
    final mg = muscleGroup.toLowerCase();
    if (n.contains('plank') ||
        n.contains('dead hang') ||
        n.contains('wall sit') ||
        n.contains('hollow hold') ||
        n.contains('hollow body')) {
      return ExerciseExecutionMode.timed;
    }
    if (mg == 'cardio' ||
        n.contains('cardio') ||
        n.contains('running') ||
        n.contains('treadmill') ||
        n.contains('cycling') ||
        n.contains('rowing')) {
      return ExerciseExecutionMode.cardio;
    }
    if (type == ExerciseType.bodyweight) {
      return ExerciseExecutionMode.bodyweightReps;
    }
    return ExerciseExecutionMode.weightReps;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'muscleGroup': muscleGroup,
    'type': type.index,
    'defaultTargetSets': targetSets,
    if (defaultRepMin != null) 'defaultRepMin': defaultRepMin,
    if (defaultRepMax != null) 'defaultRepMax': defaultRepMax,
    if (notes != null && notes!.trim().isNotEmpty) 'notes': notes,
    if (executionMode != ExerciseExecutionMode.weightReps)
      'executionMode': executionMode.name,
    if (supersetGroupId != null && supersetGroupId!.isNotEmpty)
      'supersetGroupId': supersetGroupId,
  };

  /// The saved type is only a hint: older splits and sessions were saved
  /// without one (and then re-saved as a barbell lift), so the type is
  /// re-derived from the exercise itself. Sets, ids and names are untouched.
  factory Exercise.fromJson(Map<String, dynamic> j) {
    final id = j['id'] as String? ?? '';
    final name = j['name'] as String? ?? '';
    final muscleGroup = j['muscleGroup'] as String? ?? '';
    final kind = ExerciseClassifier.classify(
      id: id,
      name: name,
      muscle: muscleGroup,
      storedType: _parseExerciseType(j['type']),
    );
    return Exercise(
      id: id,
      name: name,
      muscleGroup: muscleGroup,
      type: kind.type,
      defaultRepMin: _parseInt(j['defaultRepMin']),
      defaultRepMax: _parseInt(j['defaultRepMax']),
      defaultTargetSets: _parseInt(j['defaultTargetSets'] ?? j['target_sets']) ?? 3,
      notes: j['notes'] as String?,
      executionMode: _parseExecutionMode(
        j['executionMode'] as String?,
        name: name,
        type: kind.type,
        muscleGroup: muscleGroup,
        weighted: kind.isWeighted,
      ),
      supersetGroupId: j['supersetGroupId'] as String?,
    );
  }

  /// The stored type, or null when it is missing or unreadable.
  static ExerciseType? _parseExerciseType(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) {
      return ExerciseType.values[raw.clamp(0, ExerciseType.values.length - 1)];
    }
    if (raw is String) {
      final parsedInt = int.tryParse(raw);
      if (parsedInt != null) {
        return ExerciseType.values[parsedInt.clamp(0, ExerciseType.values.length - 1)];
      }
      try {
        return ExerciseType.values.byName(raw);
      } catch (_) {}
    }
    return null;
  }

  static int? _parseInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }

  static ExerciseExecutionMode _parseExecutionMode(
    String? raw, {
    String? name,
    ExerciseType? type,
    String? muscleGroup,
    bool weighted = false,
  }) {
    if (raw != null) {
      try {
        return ExerciseExecutionMode.values.byName(raw);
      } catch (_) {}
    }
    final n = (name ?? '').toLowerCase();
    final mg = (muscleGroup ?? '').toLowerCase();
    if (n.contains('plank') ||
        n.contains('dead hang') ||
        n.contains('wall sit') ||
        n.contains('hollow hold') ||
        n.contains('hollow body')) {
      return ExerciseExecutionMode.timed;
    }
    if (mg == 'cardio' ||
        n.contains('cardio') ||
        n.contains('running') ||
        n.contains('treadmill') ||
        n.contains('cycling') ||
        n.contains('rowing')) {
      return ExerciseExecutionMode.cardio;
    }
    if (type == ExerciseType.bodyweight) {
      return weighted
          ? ExerciseExecutionMode.weightedBodyweight
          : ExerciseExecutionMode.bodyweightReps;
    }
    return ExerciseExecutionMode.weightReps;
  }

  @override
  bool operator ==(Object other) => other is Exercise && other.id == id;
  @override
  int get hashCode => id.hashCode;

  Exercise copyWith({
    String? id,
    String? name,
    String? muscleGroup,
    ExerciseType? type,
    int? defaultRepMin,
    int? defaultRepMax,
    int? defaultTargetSets,
    String? notes,
    ExerciseExecutionMode? executionMode,
    String? supersetGroupId,
  }) => Exercise(
    id: id ?? this.id,
    name: name ?? this.name,
    muscleGroup: muscleGroup ?? this.muscleGroup,
    type: type ?? this.type,
    defaultRepMin: defaultRepMin ?? this.defaultRepMin,
    defaultRepMax: defaultRepMax ?? this.defaultRepMax,
    defaultTargetSets: defaultTargetSets ?? this.defaultTargetSets,
    notes: notes ?? this.notes,
    executionMode: executionMode ?? this.executionMode,
    supersetGroupId: supersetGroupId ?? this.supersetGroupId,
  );
}

// ─── SplitDay ─────────────────────────────────────────────────────────────────

class SplitDay {
  /// weekday matches DateTime.weekday: 1=Monday … 7=Sunday
  final int weekday;
  final String name;
  final List<Exercise> exercises;

  const SplitDay({
    required this.weekday,
    required this.name,
    required this.exercises,
  });

  bool get isRestDay => exercises.isEmpty;

  SplitDay copyWith({String? name, List<Exercise>? exercises}) => SplitDay(
    weekday: weekday,
    name: name ?? this.name,
    exercises: exercises ?? this.exercises,
  );

  Map<String, dynamic> toJson() => {
    'weekday': weekday,
    'name': name,
    'exercises': exercises.map((e) => e.toJson()).toList(),
  };

  factory SplitDay.fromJson(Map<String, dynamic> j) => SplitDay(
    weekday: j['weekday'] as int? ?? 1,
    name: j['name'] as String? ?? '',
    exercises: (j['exercises'] as List<dynamic>? ?? [])
        .map((e) => Exercise.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

// ─── WorkoutSplit ─────────────────────────────────────────────────────────────

class WorkoutSplit {
  final String id;
  final String name;
  final List<SplitDay> days;

  const WorkoutSplit({
    required this.id,
    required this.name,
    required this.days,
  });

  SplitDay? dayFor(int weekday) {
    for (final d in days) {
      if (d.weekday == weekday) return d;
    }
    return null;
  }

  WorkoutSplit copyWith({String? name, List<SplitDay>? days}) =>
      WorkoutSplit(id: id, name: name ?? this.name, days: days ?? this.days);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'days': days.map((d) => d.toJson()).toList(),
  };

  /// Splits saved before the rename still carry the old display name; show
  /// the current one. Only the label changes; the id stays as saved.
  static String _displayName(String? id, String? name) {
    if (id == developersChoiceId && name == _legacyDevelopersChoiceName) {
      return developersChoiceName;
    }
    return name ?? 'My Split';
  }

  factory WorkoutSplit.fromJson(Map<String, dynamic> j) => WorkoutSplit(
    id: j['id'] as String? ?? '',
    name: _displayName(j['id'] as String?, j['name'] as String?),
    days: (j['days'] as List<dynamic>? ?? [])
        .map((d) => SplitDay.fromJson(d as Map<String, dynamic>))
        .toList(),
  );

  String encode() => jsonEncode(toJson());
}

// ─── Exercise library ─────────────────────────────────────────────────────────
//
// Curated defaults for each common split day.
// Reflects hypertrophy-oriented training — realistic for a natty lifter
// doing 6-day PPL+Legs style programming.
//
// Grouped by day type so the setup screen can look up by day name.

const Map<String, List<Exercise>> exerciseLibraryByDay = {
  'Chest + Triceps': [
    Exercise(
      id: 'bench_press',
      name: 'Bench Press',
      muscleGroup: 'Chest',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'incline_db_press',
      name: 'Incline DB Press',
      muscleGroup: 'Chest',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'cable_chest_fly',
      name: 'Cable Chest Fly',
      muscleGroup: 'Chest',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'pec_dec',
      name: 'Pec Dec',
      muscleGroup: 'Chest',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'tri_pushdown',
      name: 'Tricep Pushdown',
      muscleGroup: 'Triceps',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'overhead_tri_ext',
      name: 'Overhead Tricep Extension',
      muscleGroup: 'Triceps',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'dips',
      name: 'Dips',
      muscleGroup: 'Triceps',
      type: ExerciseType.bodyweight,
    ),
  ],
  'Back + Biceps': [
    Exercise(
      id: 'lat_pulldown',
      name: 'Lat Pulldown',
      muscleGroup: 'Back',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'seated_cable_row',
      name: 'Seated Cable Row',
      muscleGroup: 'Back',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'tbar_row',
      name: 'T-Bar Row',
      muscleGroup: 'Back',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'bb_row',
      name: 'Barbell Row',
      muscleGroup: 'Back',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'cable_pullover',
      name: 'Cable Pullover',
      muscleGroup: 'Lats',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'bb_curl',
      name: 'Barbell Curl',
      muscleGroup: 'Biceps',
      type: ExerciseType.isolation,
    ),
    Exercise(
      id: 'incline_db_curl',
      name: 'Incline DB Curl',
      muscleGroup: 'Biceps',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'hammer_curl',
      name: 'Hammer Curl',
      muscleGroup: 'Biceps',
      type: ExerciseType.dumbbell,
    ),
  ],
  'Shoulders': [
    Exercise(
      id: 'db_shoulder_press',
      name: 'DB Shoulder Press',
      muscleGroup: 'Shoulders',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'lateral_raise',
      name: 'Lateral Raise',
      muscleGroup: 'Shoulders',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'cable_lateral_raise',
      name: 'Cable Lateral Raise',
      muscleGroup: 'Shoulders',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'face_pull',
      name: 'Face Pull',
      muscleGroup: 'Rear Delts',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'rear_delt_fly',
      name: 'Rear Delt Fly',
      muscleGroup: 'Rear Delts',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'shrugs',
      name: 'Shrugs',
      muscleGroup: 'Traps',
      type: ExerciseType.dumbbell,
    ),
  ],
  'Legs': [
    Exercise(
      id: 'leg_extension',
      name: 'Leg Extension',
      muscleGroup: 'Quads',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'leg_press',
      name: 'Leg Press',
      muscleGroup: 'Quads',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'hack_squat',
      name: 'Hack Squat',
      muscleGroup: 'Quads',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'leg_curl',
      name: 'Leg Curl',
      muscleGroup: 'Hamstrings',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'rdl',
      name: 'Romanian Deadlift',
      muscleGroup: 'Hamstrings',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'adductor_machine',
      name: 'Adductor Machine',
      muscleGroup: 'Adductors',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'calf_raise',
      name: 'Seated Calf Raise',
      muscleGroup: 'Calves',
      type: ExerciseType.cableMachine,
    ),
  ],
  'Push': [
    Exercise(
      id: 'bench_press',
      name: 'Bench Press',
      muscleGroup: 'Chest',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'ohp',
      name: 'Overhead Press',
      muscleGroup: 'Shoulders',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'incline_db_press',
      name: 'Incline DB Press',
      muscleGroup: 'Chest',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'cable_chest_fly',
      name: 'Cable Chest Fly',
      muscleGroup: 'Chest',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'lateral_raise',
      name: 'Lateral Raise',
      muscleGroup: 'Shoulders',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'tri_pushdown',
      name: 'Tricep Pushdown',
      muscleGroup: 'Triceps',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'overhead_tri_ext',
      name: 'Overhead Tricep Extension',
      muscleGroup: 'Triceps',
      type: ExerciseType.cableMachine,
    ),
  ],
  'Pull': [
    Exercise(
      id: 'pullups',
      name: 'Pull-ups',
      muscleGroup: 'Back',
      type: ExerciseType.bodyweight,
    ),
    Exercise(
      id: 'lat_pulldown',
      name: 'Lat Pulldown',
      muscleGroup: 'Back',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'seated_cable_row',
      name: 'Seated Cable Row',
      muscleGroup: 'Back',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'bb_row',
      name: 'Barbell Row',
      muscleGroup: 'Back',
      type: ExerciseType.barbellCompound,
    ),
    Exercise(
      id: 'cable_pullover',
      name: 'Cable Pullover',
      muscleGroup: 'Lats',
      type: ExerciseType.cableMachine,
    ),
    Exercise(
      id: 'bb_curl',
      name: 'Barbell Curl',
      muscleGroup: 'Biceps',
      type: ExerciseType.isolation,
    ),
    Exercise(
      id: 'hammer_curl',
      name: 'Hammer Curl',
      muscleGroup: 'Biceps',
      type: ExerciseType.dumbbell,
    ),
    Exercise(
      id: 'face_pull',
      name: 'Face Pull',
      muscleGroup: 'Rear Delts',
      type: ExerciseType.cableMachine,
    ),
  ],
};

// Full exercise library (union of all days) — used by the exercise picker.
final List<Exercise> fullExerciseLibrary = [
  ...exerciseLibraryByDay.values.expand((e) => e),
  ..._dcExtras,
  // Extra exercises not in default days
  const Exercise(
    id: 'deadlift',
    name: 'Deadlift',
    muscleGroup: 'Back',
    type: ExerciseType.barbellCompound,
  ),
  const Exercise(
    id: 'squat',
    name: 'Squat',
    muscleGroup: 'Quads',
    type: ExerciseType.barbellCompound,
  ),
  const Exercise(
    id: 'cable_curl',
    name: 'Cable Curl',
    muscleGroup: 'Biceps',
    type: ExerciseType.cableMachine,
  ),
  const Exercise(
    id: 'skullcrusher',
    name: 'Skull Crusher',
    muscleGroup: 'Triceps',
    type: ExerciseType.isolation,
  ),
  const Exercise(
    id: 'close_grip_bench',
    name: 'Close-Grip Bench',
    muscleGroup: 'Triceps',
    type: ExerciseType.barbellCompound,
  ),
  const Exercise(
    id: 'arnold_press',
    name: 'Arnold Press',
    muscleGroup: 'Shoulders',
    type: ExerciseType.dumbbell,
  ),
  const Exercise(
    id: 'db_row',
    name: 'DB Row',
    muscleGroup: 'Back',
    type: ExerciseType.dumbbell,
  ),
  const Exercise(
    id: 'chest_dip',
    name: 'Chest Dip',
    muscleGroup: 'Chest',
    type: ExerciseType.bodyweight,
  ),
  const Exercise(
    id: 'standing_calf',
    name: 'Standing Calf Raise',
    muscleGroup: 'Calves',
    type: ExerciseType.cableMachine,
  ),
];

// Remove duplicate IDs from the full library.
List<Exercise> get deduplicatedLibrary {
  final seen = <String>{};
  return fullExerciseLibrary.where((e) => seen.add(e.id)).toList();
}

// ─── Kynetix Pick (internally "Developer's Choice") ─────────────────────────
//
// The split the person who builds Kynetix actually runs: a bro split for the
// first half of the week, push/pull to hit everything twice, Sunday off.
// Shown to users as "Kynetix Pick"; the id and Dart names keep the old
// wording so saved splits and lookups are untouched.
// Every new account starts on it. Edits are saved per user (WorkoutService
// keys the split by user id), so changing it never touches anyone else.

const developersChoiceId = 'developers_choice';
const developersChoiceName = 'Kynetix Pick';

/// The display name splits were saved with before the rename.
const _legacyDevelopersChoiceName = "Developer's Choice";

/// Exercises the Developer's Choice uses that the day library doesn't list.
const _dcExtras = <Exercise>[
  // The bench press under the name and id older plans gave it.
  Exercise(id: 'flat_bench_press', name: 'Flat Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound),
  Exercise(id: 'incline_bench_press', name: 'Incline Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound),
  Exercise(id: 'close_grip_cable_row', name: 'Close Grip Seated Cable Row', muscleGroup: 'Back', type: ExerciseType.cableMachine),
  Exercise(id: 'wide_grip_seated_row', name: 'Wide Grip Seated Row', muscleGroup: 'Back', type: ExerciseType.cableMachine),
  Exercise(id: 'machine_preacher_curl', name: 'Machine Preacher Curl', muscleGroup: 'Biceps', type: ExerciseType.cableMachine),
  Exercise(id: 'machine_shoulder_press', name: 'Machine Shoulder Press', muscleGroup: 'Shoulders', type: ExerciseType.cableMachine),
  Exercise(id: 'rod_tricep_pushdown', name: 'Rod Tricep Pushdown', muscleGroup: 'Triceps', type: ExerciseType.cableMachine),
];

Exercise _ex(String id) => fullExerciseLibrary.firstWhere((e) => e.id == id);

WorkoutSplit get developersChoiceSplit => WorkoutSplit(
  id: developersChoiceId,
  name: developersChoiceName,
  days: [
    SplitDay(weekday: 1, name: 'Chest + Triceps', exercises: [
      _ex('bench_press'), _ex('incline_db_press'), _ex('cable_chest_fly'),
      _ex('pec_dec'), _ex('tri_pushdown'), _ex('overhead_tri_ext'),
    ]),
    SplitDay(weekday: 2, name: 'Back + Biceps', exercises: [
      _ex('lat_pulldown'), _ex('close_grip_cable_row'), _ex('tbar_row'),
      _ex('cable_pullover'), _ex('incline_db_curl'), _ex('machine_preacher_curl'),
    ]),
    SplitDay(weekday: 3, name: 'Shoulders', exercises: [
      _ex('db_shoulder_press'), _ex('cable_lateral_raise'), _ex('face_pull'),
      _ex('lateral_raise'), _ex('shrugs'),
    ]),
    SplitDay(weekday: 4, name: 'Legs', exercises: [
      _ex('leg_extension'), _ex('leg_press'), _ex('leg_curl'),
      _ex('adductor_machine'), _ex('calf_raise'),
    ]),
    SplitDay(weekday: 5, name: 'Push', exercises: [
      _ex('incline_bench_press'), _ex('cable_chest_fly'), _ex('machine_shoulder_press'),
      _ex('cable_lateral_raise'), _ex('rod_tricep_pushdown'), _ex('skullcrusher'),
    ]),
    SplitDay(weekday: 6, name: 'Pull', exercises: [
      _ex('pullups'), _ex('wide_grip_seated_row'), _ex('tbar_row'),
      _ex('rear_delt_fly'), _ex('bb_curl'), _ex('hammer_curl'),
    ]),
    const SplitDay(weekday: 7, name: 'Rest Day', exercises: []),
  ],
);

/// True when [split] still matches the Developer's Choice day for day.
bool isUnchangedDevelopersChoice(WorkoutSplit split) {
  String sig(WorkoutSplit s) => s.days
      .map((d) => '${d.weekday}:${d.name}:${d.exercises.map((e) => e.id).join(',')}')
      .join('|');
  return sig(split) == sig(developersChoiceSplit);
}

/// The split every account starts on.
WorkoutSplit get defaultWorkoutSplit => developersChoiceSplit;
