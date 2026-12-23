import '../models/workout_session.dart';
import '../models/workout_split.dart';

// ─── One exercise, whatever it has been called ────────────────────────────────
// History, bests and progress all hang on an exercise's id. The same lift can
// end up under several: the library lists it twice (the app's own entry and
// the dataset's), or a person makes "Forearm Machine" again because they did
// not find the first one.
//
// Nothing is rewritten to fix that. A merge is a rule, "this id is that
// exercise", applied to workouts as they load, and every entry remembers the
// id it was logged under. So the history reads as one, and any merge can be
// taken back.

/// Two ids that are one exercise, or (when [apart]) two the person said are
/// not, so the app never joins them again by itself.
class ExerciseMerge {
  const ExerciseMerge({required this.from, required this.into, required this.at, this.auto = false, this.apart = false});

  /// The exercise that is folded away, and the one it is.
  final Exercise from, into;
  final DateTime at;

  /// Joined by the app (same name), not by the person.
  final bool auto;
  final bool apart;

  /// Stored as the folded exercise with where it went, inside the person's
  /// custom exercises: older builds read it as the custom exercise it was.
  Map<String, dynamic> toJson() => {
        ...from.toJson(),
        'mergedInto': into.toJson(),
        'mergedAt': at.toUtc().toIso8601String(),
        if (auto) 'mergedAuto': true,
        if (apart) 'keptApart': true,
      };

  static ExerciseMerge? fromJson(Map<String, dynamic> j) {
    final into = j['mergedInto'];
    if (into is! Map<String, dynamic>) return null;
    final from = Exercise.fromJson(j), target = Exercise.fromJson(into);
    if (from.id.isEmpty || target.id.isEmpty || from.id == target.id) return null;
    return ExerciseMerge(
      from: from,
      into: target,
      at: DateTime.tryParse(j['mergedAt'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
      auto: j['mergedAuto'] == true,
      apart: j['keptApart'] == true,
    );
  }
}

class ExerciseIdentity {
  ExerciseIdentity._();
  static final ExerciseIdentity instance = ExerciseIdentity._();

  /// Library entries that are the same exercise twice: the dataset's entry
  /// and the app's own, checked to share the demo, the equipment and the
  /// grip. The app's own wins: it has the name people use, and most history.
  static const Map<String, String> libraryTwins = {
    'flat_bench_press': 'bench_press', '0025': 'bench_press', '0047': 'incline_bench_press',
    '0314': 'incline_db_press', '0030': 'close_grip_bench', '0596': 'pec_dec',
    '0188': 'cable_chest_fly', '0251': 'chest_dip', '0814': 'dips',
    '0032': 'deadlift', '0085': 'rdl', '0043': 'squat', '0743': 'hack_squat',
    '0739': 'leg_press', '0585': 'leg_extension', '0586': 'leg_curl',
    '0605': 'standing_calf', '0594': 'calf_raise', '0598': 'adductor_machine',
    '0027': 'bb_row', '0292': 'db_row', '0606': 'tbar_row', '0861': 'seated_cable_row',
    '0218': 'wide_grip_seated_row', '0198': 'lat_pulldown', '0652': 'pullups',
    '0238': 'cable_pullover', '0406': 'shrugs',
    '1457': 'ohp', '2137': 'arnold_press', '0405': 'db_shoulder_press',
    '0869': 'machine_shoulder_press', '0334': 'lateral_raise', '0178': 'cable_lateral_raise',
    '0233': 'face_pull', '0602': 'rear_delt_fly',
    '0031': 'bb_curl', '0313': 'hammer_curl', '0315': 'incline_db_curl', '0868': 'cable_curl',
    '0592': 'machine_preacher_curl', '0200': 'tri_pushdown', '0201': 'rod_tricep_pushdown',
    '1722': 'overhead_tri_ext', '0060': 'skullcrusher',
    // The dataset's own repeats: one name twice, or one lift filmed from
    // another side.
    '1371': '0088', '1680': '0422', '2800': '2799', '2802': '2801', '1288': '1286',
    '1461': 'squat', '1462': 'squat', '1463': 'leg_press', '1464': 'leg_press',
    '1765': '0437', '2292': '0376', '0304': '0305', '1439': '0580', '0513': '0514',
    '0416': '0294', '0429': '0382', '1654': '0382', '0434': '0432',
    // An id only old logs carry.
    'db_curl': '0294',
  };

  /// Exercises of the app's own plans that the catalog file does not list,
  /// and the dataset entry whose details (muscles, steps, demo) they take.
  /// Without them "machine preacher curl" found nothing, and people made
  /// their own.
  static const Map<String, String> planExercises = {
    'incline_bench_press': '0047',
    'wide_grip_seated_row': '0218',
    'close_grip_cable_row': '0861',
    'machine_preacher_curl': '0592',
    'machine_shoulder_press': '0869',
    'rod_tricep_pushdown': '0201',
  };

  /// This account's merges, by the id folded away.
  final Map<String, ExerciseMerge> _merges = {};

  Iterable<ExerciseMerge> get rules => _merges.values;

  /// Merges in force, newest first.
  List<ExerciseMerge> get merges =>
      _merges.values.where((m) => !m.apart).toList()..sort((a, b) => b.at.compareTo(a.at));

  /// Changes whenever a rule does.
  int get revision => _revision;
  int _revision = 0;

  bool get isEmpty => _merges.isEmpty;

  void clear() {
    if (_merges.isEmpty) return;
    _merges.clear();
    _revision++;
  }

  /// Adds [rule] unless a newer one about the same exercise is known. Never
  /// lets two exercises point at each other.
  bool add(ExerciseMerge rule) {
    final known = _merges[rule.from.id];
    if (known != null && !rule.at.isAfter(known.at)) return false;
    if (!rule.apart && idOf(rule.into.id) == rule.from.id) return false;
    _merges[rule.from.id] = rule;
    _revision++;
    return true;
  }

  /// The person said [fromId] is its own exercise after all.
  ExerciseMerge? separate(String fromId, {DateTime? at}) {
    final m = _merges[fromId];
    if (m == null || m.apart) return null;
    _merges[fromId] = ExerciseMerge(from: m.from, into: m.into, at: at ?? DateTime.now(), auto: m.auto, apart: true);
    _revision++;
    return m;
  }

  /// Drops what is known about [fromId]: neither merged nor kept apart.
  ExerciseMerge? forget(String fromId) {
    final m = _merges.remove(fromId);
    if (m != null) _revision++;
    return m;
  }

  bool keptApart(String fromId) => _merges[fromId]?.apart ?? false;

  /// The id [id]'s history lives under.
  String idOf(String id) {
    var at = id;
    // A chain is at most a few steps; the cap only guards a bad file.
    for (var i = 0; i < 12; i++) {
      final rule = _merges[at];
      final next = rule != null && !rule.apart ? rule.into.id : libraryTwins[at];
      if (next == null || next == at) return at;
      at = next;
    }
    return at;
  }

  /// [e] as the one exercise it is, keeping what belongs to its place in a
  /// plan or a workout (sets, reps, notes, superset).
  Exercise canonical(Exercise e) {
    final id = idOf(e.id);
    if (id == e.id) return e;
    final def = _definition(id);
    return Exercise(
      id: id,
      name: def?.name ?? e.name,
      muscleGroup: def?.muscleGroup ?? e.muscleGroup,
      type: def?.type ?? e.type,
      defaultRepMin: e.defaultRepMin ?? def?.defaultRepMin,
      defaultRepMax: e.defaultRepMax ?? def?.defaultRepMax,
      defaultTargetSets: e.defaultTargetSets ?? def?.defaultTargetSets,
      notes: e.notes ?? def?.notes,
      executionMode: def?.executionMode ?? e.executionMode,
      supersetGroupId: e.supersetGroupId,
    );
  }

  /// The app's own name for it first, so a lift reads the same whichever
  /// copy it came from.
  Exercise? _definition(String id) {
    final own = _own[id];
    if (own != null) return own;
    for (final m in _merges.values) {
      if (!m.apart && m.into.id == id) return m.into;
    }
    return inCatalog?.call(id);
  }

  /// Looks an exercise up in the loaded catalog (set by the library).
  Exercise? Function(String id)? inCatalog;

  static final Map<String, Exercise> _own = {for (final e in deduplicatedLibrary) e.id: e};

  /// [s] with every exercise under its one id. The same object when nothing
  /// changes, so what is cached against it stays good.
  WorkoutSession canonicalSession(WorkoutSession logged) {
    var changed = false;
    var s = logged;
    // Logged under an exercise that has since been split off again (here or
    // on another phone): it goes back to it.
    for (final e in logged.entries) {
      final rule = _merges[e.loggedAs];
      if (rule == null || !rule.apart || idOf(rule.from.id) == e.exercise.id) continue;
      s = givenBack(s, rule.from);
      changed = true;
    }
    final entries = <ExerciseEntry>[];
    for (final e in s.entries) {
      final ex = canonical(e.exercise);
      final instead = e.substitutedForExerciseId;
      final insteadId = instead == null ? null : idOf(instead);
      if (identical(ex, e.exercise) && insteadId == instead) {
        entries.add(e);
        continue;
      }
      changed = true;
      final moved = !identical(ex, e.exercise);
      final next = e.copyWith(
        exercise: ex,
        substitutedForExerciseId: insteadId,
        loggedAs: moved ? (e.loggedAs ?? e.exercise.id) : e.loggedAs,
      );
      // Logged under both names in one workout: one entry, all its sets.
      final twin = moved ? entries.indexWhere((x) => x.exercise.id == ex.id) : -1;
      if (twin < 0) {
        entries.add(next);
      } else {
        entries[twin] = _joined(entries[twin], next);
      }
    }
    final planned = s.plannedExercises;
    List<Exercise>? plan = planned;
    if (planned != null && planned.any((e) => idOf(e.id) != e.id)) {
      changed = true;
      plan = _distinct(planned.map(canonical));
    }
    return changed ? s.copyWith(entries: entries, plannedExercises: plan) : s;
  }

  static ExerciseEntry _joined(ExerciseEntry a, ExerciseEntry b) {
    final notes = {for (final n in [a.notes, b.notes]) if (n != null && n.trim().isNotEmpty) n.trim()}.join('\n');
    // A skipped entry beside a done one: it was done.
    final done = a.isSkipped ? b : a;
    return done.copyWith(
      logicalSets: [...a.logicalSets, ...b.logicalSets],
      notes: notes.isEmpty ? null : notes,
      isSkipped: a.isSkipped && b.isSkipped,
    );
  }

  static List<Exercise> _distinct(Iterable<Exercise> list) {
    final seen = <String>{};
    return [for (final e in list) if (seen.add(e.id)) e];
  }

  /// [split] with every exercise under its one id, listed once a day.
  WorkoutSplit canonicalSplit(WorkoutSplit split) {
    if (split.days.every((d) => d.exercises.every((e) => idOf(e.id) == e.id))) return split;
    return WorkoutSplit(
      id: split.id,
      name: split.name,
      days: [
        for (final d in split.days)
          SplitDay(weekday: d.weekday, name: d.name, exercises: _distinct(d.exercises.map(canonical))),
      ],
    );
  }

  /// [s] with the entries logged under [from]'s id given back to it.
  static WorkoutSession givenBack(WorkoutSession s, Exercise from) {
    if (!s.entries.any((e) => e.loggedAs == from.id)) return s;
    return s.copyWith(entries: [
      for (final e in s.entries)
        e.loggedAs == from.id
            ? e.copyWith(
                exercise: from.copyWith(notes: e.exercise.notes, supersetGroupId: e.exercise.supersetGroupId),
                loggedAs: '',
              )
            : e,
    ]);
  }
}
