import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/exercise_definition.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/exercise_duplicates.dart';
import 'package:kynetix/services/exercise_identity.dart';
import 'package:kynetix/services/exercise_library_service.dart';
import 'package:kynetix/services/user_exercise_preferences_service.dart';
import 'package:kynetix/services/workout_service.dart';

// One exercise, one history: the library lists nothing twice, copies a person
// made join by themselves, near misses are only suggested, and every merge
// can be taken back with nothing lost.

Exercise _custom(int n, String name, String muscle, [ExerciseType type = ExerciseType.cableMachine]) =>
    Exercise(id: 'custom_$n', name: name, muscleGroup: muscle, type: type);

var _n = 0;
WorkoutSession _day(int ago, Map<Exercise, List<(double, int)>> done, {String name = 'Gym'}) {
  final date = DateTime(2026, 12, 20).subtract(Duration(days: ago));
  return WorkoutSession(
    id: 'ws_${1766000000000 + _n++}',
    date: date,
    splitDayName: name,
    durationMinutes: 40,
    entries: [
      for (final e in done.entries)
        ExerciseEntry(exercise: e.key, sets: [for (final (w, r) in e.value) SetEntry(weight: w, reps: r)]),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = WorkoutService.instance;
  final lib = ExerciseLibraryService.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await lib.initialize();
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await svc.clearAll();
    await svc.initForUser('person');
  });
  tearDown(() => svc.clearAll());

  /// The account as an older build left it: written to disk, then loaded.
  Future<void> load(List<Exercise> customs, List<WorkoutSession> sessions, {WorkoutSplit? split}) async {
    final prefs = await SharedPreferences.getInstance();
    await svc.flushPendingWrites();
    svc.clearMemory();
    await prefs.setString(
      'workout_data_v2_person',
      jsonEncode({
        'setupDone': true,
        if (split != null) 'split': split.toJson(),
        'customExercises': [for (final e in customs) e.toJson()],
        'sessions': [for (final s in sessions) s.toJson()],
      }),
    );
    await svc.initForUser('person');
  }

  group('the library', () {
    test('lists every exercise once, by demo and by name', () {
      final byGif = <String, List<ExerciseDefinition>>{};
      for (final d in lib.catalog) {
        if (d.gifRef != null) byGif.putIfAbsent(d.gifRef!, () => []).add(d);
      }
      final twice = {for (final e in byGif.entries) if (e.value.length > 1) e.key: [for (final d in e.value) d.id]};
      // The close-grip row is its own exercise; the dataset films it as the
      // seated row it is a handle away from.
      expect(twice.values.toList(), [
        ['seated_cable_row', 'close_grip_cable_row'],
      ]);
      final names = <String, List<String>>{};
      for (final d in lib.catalog) {
        names.putIfAbsent(d.displayName.toLowerCase(), () => []).add(d.id);
      }
      expect({for (final e in names.entries) if (e.value.length > 1) e.key: e.value}, isEmpty);
    });

    test('no entry is lost: every folded id still opens the exercise it is', () {
      for (final e in ExerciseIdentity.libraryTwins.entries) {
        final d = lib.getById(e.key);
        expect(d, isNotNull, reason: e.key);
        expect(d!.id, ExerciseIdentity.instance.idOf(e.key));
      }
      for (final id in ExerciseIdentity.planExercises.keys) {
        expect(lib.getById(id)?.gifRef, isNotNull, reason: id);
      }
    });

    test('the plan exercises people could not find are found, by either name', () {
      for (final (q, id) in [
        ('machine preacher curl', 'machine_preacher_curl'),
        ('lever preacher curl', 'machine_preacher_curl'),
        ('rod tricep pushdown', 'rod_tricep_pushdown'),
        ('wide grip seated row', 'wide_grip_seated_row'),
        ('machine shoulder press', 'machine_shoulder_press'),
        ('incline bench press', 'incline_bench_press'),
        ('flat bench press', 'bench_press'),
        ('lever seated fly', 'pec_dec'),
      ]) {
        final top = lib.search(query: q, limit: 3).map((d) => d.id).toList();
        expect(top, contains(id), reason: q);
      }
    });

    test('a plan still counts as untouched, whichever id an old copy holds', () {
      expect(isUnchangedDevelopersChoice(developersChoiceSplit), isTrue);
      expect(isUnchangedDevelopersChoice(ExerciseIdentity.instance.canonicalSplit(developersChoiceSplit)), isTrue);
    });
  });

  group('names', () {
    test('the same name in any spelling', () {
      for (final (a, b) in [
        ('Pull Ups', 'Pull-ups'),
        ('Pullups', 'pull up'),
        ('Wide Grip Seated Rows', 'Wide Grip Seated Row'),
        ('DB Curl', 'Dumbell Curls'),
        ('Cable Flyes', 'cable fly'),
        ('Triceps Push-Down', 'Tricep Pushdown'),
        ('T-Bar Row', 't bar rows'),
      ]) {
        expect(ExerciseDuplicates.nameKey(a), ExerciseDuplicates.nameKey(b), reason: '$a / $b');
      }
    });
    test('different exercises stay different', () {
      for (final (a, b) in [
        ('Leg Press', 'Leg Curl'),
        ('Incline Bench Press', 'Bench Press'),
        ('Cable Row', 'Cable Rows Wide'),
        ('Seated Calf Raise', 'Standing Calf Raise'),
      ]) {
        expect(ExerciseDuplicates.nameKey(a), isNot(ExerciseDuplicates.nameKey(b)));
      }
      double like(String a, String b) => ExerciseDuplicates.likeness(ExerciseDuplicates.words(a), ExerciseDuplicates.words(b));
      expect(like('Smith Incline Press', 'Smith Incline Bench Press'), greaterThan(0.72));
      expect(like('Smith Calf Raises', 'Smith Standing Leg Calf Raise'), greaterThan(like('Smith Calf Raises', 'Smith Reverse Calf Raise')));
      expect(like('Smith Shoulder Press', 'Dumbbell Shoulder Press'), 0);
      expect(like('Cable Wave Fky', 'Cable Wave Fly'), greaterThan(0.9));
      expect(like('Leg Press', 'Leg Curl'), 0);
      expect(like('Hammer Curl', 'Cable Curl'), 0);
    });
  });

  group('a log full of copies', () {
    final forearm = [for (var i = 0; i < 3; i++) _custom(100 + i, 'Forearm Machine', 'Forearms')];
    final dragon = [for (var i = 0; i < 2; i++) _custom(200 + i, 'Decline Dragon Fly', 'Core', ExerciseType.bodyweight)];
    final pullUps = [for (var i = 0; i < 3; i++) _custom(300 + i, 'Pull Ups', 'Back', ExerciseType.bodyweight)];
    final flat = _custom(400, 'Flat Bench Press', 'Chest', ExerciseType.barbellCompound);
    final preacher = _custom(401, 'Machine Preacher Curl', 'Biceps');
    final rows = _custom(402, 'Wide Grip Seated Rows', 'Other');
    final smith = _custom(403, 'Smith Incline Press', 'Chest', ExerciseType.barbellCompound);
    final ohExtension = _custom(404, 'Preacher Curl', 'Biceps', ExerciseType.isolation);
    final customs = [...forearm, ...dragon, ...pullUps, flat, preacher, rows, smith, ohExtension];
    const lever = Exercise(id: '0592', name: 'Lever Preacher Curl', muscleGroup: 'Biceps', type: ExerciseType.cableMachine);

    List<WorkoutSession> sessions() => [
          _day(40, {forearm[0]: [(10, 12), (10, 10)], flat: [(60, 8)]}),
          _day(30, {forearm[1]: [(12.5, 12)], dragon[0]: [(0, 8)]}),
          _day(20, {forearm[2]: [(15, 12)], dragon[1]: [(0, 9)], preacher: [(20, 10)]}),
          _day(10, {forearm[2]: [(17.5, 10)], lever: [(22.5, 10)], rows: [(50, 10)], flat: [(70, 8)]}),
        ];

    test('joins into one history each, with every set', () async {
      await load(customs, sessions());
      expect(svc.customExercises.map((e) => e.name).toList(), ['Forearm Machine', 'Decline Dragon Fly', 'Smith Incline Press', 'Preacher Curl']);

      // The copy logged most is the one that stays.
      final machine = svc.historyFor(forearm[2].id, limit: null);
      expect(machine, hasLength(4));
      expect([for (final h in machine) for (final s in h.entry.sets) s.weight]..sort(), [10, 10, 12.5, 15, 17.5]);
      expect(svc.exerciseBests(forearm[2].id).maxWeight, 17.5);
      for (final e in forearm) {
        expect(ExerciseIdentity.instance.idOf(e.id), forearm[2].id);
      }
      expect(svc.historyFor(dragon[0].id, limit: null), hasLength(2));

      // Copies of library exercises, and the library's own twin.
      expect(svc.historyFor('bench_press', limit: null), hasLength(2));
      expect(svc.historyFor('machine_preacher_curl', limit: null), hasLength(2));
      expect(svc.historyFor('wide_grip_seated_row', limit: null).single.entry.exercise.muscleGroup, 'Back', reason: 'the copy said Other');
      expect(svc.sessions.expand((s) => s.entries).expand((e) => e.sets), hasLength(12), reason: 'no set lost');
    });

    test('is settled for good: loading again changes nothing', () async {
      await load(customs, sessions());
      await svc.flushPendingWrites();
      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().firstWhere((k) => k == 'workout_data_v2_person');
      final first = prefs.getString(key);
      svc.clearMemory();
      expect(ExerciseIdentity.instance.isEmpty, isTrue, reason: 'another account starts clean');
      await svc.initForUser('person');
      await svc.flushPendingWrites();
      expect(svc.historyFor(forearm[2].id, limit: null), hasLength(4));
      expect(prefs.getString(key), first);
    });

    test('a near miss is a question; a name that fits two exercises is left alone', () async {
      await load(customs, sessions());
      final asked = {for (final d in svc.duplicateSuggestions) d.from.name: d.into.name};
      expect(asked['Smith Incline Press'], 'Smith Incline Bench Press');
      expect(asked.keys, isNot(contains('Preacher Curl')), reason: 'barbell, dumbbell or cable: the app cannot know');
      expect(svc.historyFor(smith.id, limit: null), isEmpty);
    });

    test('gym words for one movement are asked about, never joined', () async {
      final skull = _custom(600, 'Dumbell Skull Crusher', 'Triceps', ExerciseType.dumbbell);
      final calf = _custom(601, 'Smith Calf Raises', 'Calves', ExerciseType.barbellCompound);
      final row = _custom(602, 'Close Grip Seated Cable Row', 'Back');
      final odd = _custom(603, 'Forearm Machine', 'Forearms');
      final low = _custom(604, 'Low To High Cable Fky', 'Chest'), low2 = _custom(605, 'Low To High Cable Fly', 'Chest');
      await load([skull, calf, row, odd, low, low2], [_day(1, {skull: [(10, 10)], calf: [(40, 12)], row: [(50, 10)]})]);
      expect(svc.historyFor('close_grip_cable_row', limit: null), hasLength(1), reason: 'Back and Upper Back are one muscle');
      expect({for (final d in svc.duplicateSuggestions) d.from.name: d.into.id}, {
        'Dumbell Skull Crusher': '0351',
        'Smith Calf Raises': '0773',
        'Low To High Cable Fky': '0179',
        'Low To High Cable Fly': '0179',
      });
    });

    test('saying they are different gives the workouts back, and sticks', () async {
      await load(customs, sessions());
      await svc.keepApart(forearm[0], forearm[2]);
      expect(svc.historyFor(forearm[0].id, limit: null), hasLength(1));
      expect(svc.historyFor(forearm[2].id, limit: null), hasLength(3));
      expect(svc.customExercises.map((e) => e.id), contains(forearm[0].id));
      await svc.flushPendingWrites();
      svc.clearMemory();
      await svc.initForUser('person');
      expect(svc.historyFor(forearm[0].id, limit: null), hasLength(1), reason: 'not joined again on the next start');
    });

    test('merging by hand, and across a chain', () async {
      await load(customs, sessions());
      await svc.mergeExercises([(from: svc.customExercises.firstWhere((e) => e.name == 'Decline Dragon Fly'), into: forearm[2])]);
      expect(svc.historyFor(forearm[2].id, limit: null).length, 4, reason: 'both in the same two workouts');
      // A workout already on screen still asks under the old id.
      expect(svc.historyFor(dragon[1].id, limit: null), hasLength(4));
      expect(svc.bestSetEver(dragon[1].id)?.weight, 17.5);
      // A ring is refused.
      await svc.mergeExercises([(from: forearm[2], into: dragon[0])]);
      expect(ExerciseIdentity.instance.idOf(forearm[2].id), forearm[2].id);
      expect(svc.sessions.expand((s) => s.entries).expand((e) => e.sets), hasLength(12));
    });

    test('an answer can be taken back: the question is open again, nothing moved for good', () async {
      await load(customs, sessions());
      final typo = _custom(500, 'Cable Wave Fky', 'Chest'), right = _custom(501, 'Cable Wave Fly', 'Chest');
      await svc.addCustomExercise(typo);
      await svc.addCustomExercise(right);
      await svc.saveSession(_day(2, {typo: [(12, 12)]}));
      await svc.saveSession(_day(1, {right: [(15, 12)]}));
      DuplicateSuggestion? ask() => svc.duplicateSuggestions.where((d) => d.from.id == typo.id).firstOrNull;
      expect(ask()?.into.id, right.id);

      await svc.mergeExercises([(from: typo, into: right)]);
      expect(svc.historyFor(right.id, limit: null), hasLength(2));
      expect(svc.workoutsWith(typo.id), 2, reason: 'either id answers with the one history');
      await svc.takeBackExerciseRule(typo);
      expect(svc.historyFor(typo.id, limit: null).single.entry.exercise.name, 'Cable Wave Fky');
      expect(svc.historyFor(right.id, limit: null), hasLength(1));
      expect(ask(), isNotNull);

      await svc.keepApart(typo, right);
      expect(ask(), isNull);
      await svc.takeBackExerciseRule(typo);
      expect(ask(), isNotNull);
    });

    test('a workout merged on one phone and split on another goes back there', () async {
      await load(customs, sessions());
      final merged = svc.sessions.firstWhere((s) => s.entries.any((e) => e.loggedAs == forearm[0].id));
      await svc.keepApart(forearm[0], forearm[2]);
      expect(
        ExerciseIdentity.instance.canonicalSession(merged).entries.map((e) => e.exercise.id),
        contains(forearm[0].id),
      );
    });

    test('new merges are announced once', () async {
      await load(customs, sessions());
      expect(svc.newMerges, svc.exerciseMerges.length);
      expect(svc.newMerges, greaterThan(5));
      svc.markMergesSeen();
      expect(svc.newMerges, 0);
      await pumpEventQueue();
      await svc.flushPendingWrites();
      svc.clearMemory();
      await svc.initForUser('person');
      expect(svc.newMerges, 0);
    });

    test('making it again gives back the one there is', () async {
      await load(customs, sessions());
      final again = await svc.addCustomExercise(_custom(999, 'forearm machines', 'Forearms'));
      expect(again.id, forearm[2].id);
      final own = await svc.addCustomExercise(_custom(998, 'Hack squat', 'Quads'));
      expect(own.id, 'hack_squat');
      expect(svc.customExercises, hasLength(4));
      expect(svc.closeTo('Forearm Machin', 'Forearms')?.id, forearm[2].id);
      final fresh = await svc.addCustomExercise(_custom(997, 'Zercher Carry', 'Core'));
      expect(fresh.id, 'custom_997');
    });

    test('the merges travel in the split row, and an old copy cannot undo them', () async {
      await load(customs, sessions());
      final row = jsonDecode(jsonEncode(svc.customExercisesJson)) as List<dynamic>;
      final split = svc.split;
      // A new phone: the cloud's workouts still carry the old ids.
      svc.clearMemory();
      await (await SharedPreferences.getInstance()).clear();
      await svc.initForUser('person');
      await svc.loadSplitAndCustomExercisesFromCloud(split, WorkoutService.readCustomExercises(row));
      await svc.bulkImportCloudSessions(sessions());
      expect(svc.historyFor(forearm[2].id, limit: null), hasLength(4));
      expect(svc.customExercises, hasLength(4));
      // An older build wrote the row without the merges: they stay.
      await svc.loadSplitAndCustomExercisesFromCloud(split, WorkoutService.readCustomExercises([for (final e in customs) e.toJson()]));
      expect(svc.customExercises, hasLength(4));
      expect(svc.historyFor(forearm[2].id, limit: null), hasLength(4));
    });

    test('the split lists it once a day, and a rename reaches the history', () async {
      await load(
        customs,
        sessions(),
        split: WorkoutSplit(id: 'custom_1', name: 'Mine', days: [
          SplitDay(weekday: 1, name: 'Arms', exercises: [forearm[0], forearm[1], preacher, lever]),
        ]),
      );
      expect(svc.split.days.first.exercises.map((e) => e.id), [forearm[2].id, 'machine_preacher_curl']);
      await svc.renameCustomExercise(forearm[2].id, 'Forearm curl machine');
      expect(svc.historyFor(forearm[2].id, limit: null).map((h) => h.entry.exercise.name).toSet(), {'Forearm curl machine'});
      expect(svc.split.days.first.exercises.first.name, 'Forearm curl machine');
    });
  });

  test('both names in one workout become one entry with all its sets', () {
    final a = _custom(1, 'Chest Dip', 'Chest', ExerciseType.bodyweight);
    ExerciseIdentity.instance.add(ExerciseMerge(
      from: a,
      into: const Exercise(id: 'chest_dip', name: 'Chest Dip', muscleGroup: 'Chest', type: ExerciseType.bodyweight),
      at: DateTime(2026),
    ));
    final s = _day(1, {
      const Exercise(id: 'chest_dip', name: 'Chest Dip', muscleGroup: 'Chest', type: ExerciseType.bodyweight): [(0, 10)],
      a: [(0, 8), (0, 7)],
    });
    final one = ExerciseIdentity.instance.canonicalSession(s);
    expect(one.entries, hasLength(1));
    expect(one.entries.single.sets.map((x) => x.reps), [10, 8, 7]);
    expect(identical(ExerciseIdentity.instance.canonicalSession(one), one), isTrue, reason: 'nothing left to do');
  });

  test('hearts and uses follow the merge', () {
    final prefs = UserExercisePreferencesService.instance;
    prefs.seedForTesting(
      favorites: {'0652', 'custom_5'},
      history: {
        '0652': ExerciseUsageRecord(exerciseId: '0652', selectionCount: 2, lastUsedAt: DateTime(2026, 12, 1)),
        'pullups': ExerciseUsageRecord(exerciseId: 'pullups', selectionCount: 3, lastUsedAt: DateTime(2026, 11, 1)),
      },
    );
    ExerciseIdentity.instance.add(ExerciseMerge(
      from: _custom(5, 'Pull Up', 'Back'),
      into: const Exercise(id: 'pullups', name: 'Pull-ups', muscleGroup: 'Back', type: ExerciseType.bodyweight),
      at: DateTime(2026),
    ));
    expect(prefs.favorites, {'pullups'});
    expect(prefs.usageHistory['pullups']!.selectionCount, 5);
    expect(prefs.usageHistory['pullups']!.lastUsedAt, DateTime(2026, 12, 1));
  });
}
