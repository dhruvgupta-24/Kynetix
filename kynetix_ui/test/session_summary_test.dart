import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/session_summary.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// What a saved session says about itself, in plain words: only what changed,
// never "+0%", dates as "8 Dec", and the app's one rule for a new best.

const _bench = Exercise(id: 'bench', name: 'Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound);
const _fly = Exercise(id: 'fly', name: 'Cable Fly', muscleGroup: 'Chest', type: ExerciseType.cableMachine);
const _dip = Exercise(id: 'dip', name: 'Dip', muscleGroup: 'Triceps', type: ExerciseType.bodyweight);
const _plank = Exercise(id: 'plank', name: 'Plank', muscleGroup: 'Core', type: ExerciseType.bodyweight);

final _now = DateTime(2026, 12, 21);

SetEntry _s(double kg, int reps, [SetType type = SetType.normal]) => SetEntry(weight: kg, reps: reps, setType: type);

WorkoutSession _session(
  DateTime date,
  List<ExerciseEntry> entries, {
  int? minutes,
  List<Exercise>? planned,
  String day = 'Push',
}) =>
    WorkoutSession(
      id: 'ws_${date.toIso8601String()}',
      date: date,
      splitDayName: day,
      entries: entries,
      durationMinutes: minutes,
      plannedExercises: planned,
    );

void main() {
  group('words', () {
    test('dates carry the year only when it is not this one', () {
      expect(dayMonth(DateTime(2026, 12, 8), now: _now), '8 Dec');
      expect(dayMonth(DateTime(2025, 12, 8), now: _now), '8 Dec 2025');
      expect(longDate(DateTime(2026, 12, 21), now: _now), 'Monday 21 December');
    });

    test('a set reads the way it was done', () {
      expect(liftText(_s(57.5, 10)), '57.5 kg × 10');
      expect(liftText(const SetEntry(weight: 0, reps: 8, externalLoadKg: 10)), 'BW + 10 kg × 8');
      expect(liftText(const SetEntry(weight: 0, reps: 12, externalLoadKg: 0)), 'BW × 12');
      expect(liftText(_s(0, 12)), 'BW × 12', reason: 'saved with no load at all');
      expect(liftText(const SetEntry(weight: 40, reps: 10, durationSeconds: 75)), '1 min 15 s', reason: 'an old hold kept the weight dial');
      expect(liftText(const SetEntry(weight: 0, reps: 0, durationSeconds: 1680, distanceMeters: 5000)), '5 km in 28 min');
    });

    test('a wrapped line keeps a number with its unit and a day with its month', () {
      expect(unbroken('up 2.5 kg since 8 Dec'), 'up 2.5\u00A0kg since 8\u00A0Dec');
      expect(unbroken('Dip, BW + 10 kg × 8'), 'Dip, BW + 10\u00A0kg\u00A0×\u00A08');
    });
  });

  group('compared with last time', () {
    ExerciseEntry bench(double kg, {int sets = 2}) =>
        ExerciseEntry(exercise: _bench, sets: [for (var i = 0; i < sets; i++) _s(kg, 10)]);
    final before = _session(DateTime(2026, 12, 14), [bench(60)], minutes: 50);

    test('says only what changed, in words', () {
      expect(
        comparedWith(_session(_now, [bench(50, sets: 3)], minutes: 52), before, now: _now),
        '300 kg more, 1 more set and 2 min longer than Push on 14 Dec.',
      );
      expect(comparedWith(_session(_now, [bench(50)], minutes: 50), before, now: _now), '200 kg less than Push on 14 Dec.');
      expect(comparedWith(_session(_now, [bench(60)], minutes: 45), before, now: _now), '5 min shorter than Push on 14 Dec.');
    });

    test('a match is a match, not three zeros', () {
      expect(comparedWith(_session(_now, [bench(60)], minutes: 50), before, now: _now), 'Matched Push on 14 Dec, kilo for kilo.');
    });

    test('a session with no time logged is not compared on time', () {
      expect(comparedWith(_session(_now, [bench(60)]), before, now: _now), 'Matched Push on 14 Dec, kilo for kilo.');
    });

    test('bodyweight sessions compare reps', () {
      ExerciseEntry dips(int reps) => ExerciseEntry(exercise: _dip, sets: [SetEntry(weight: 0, reps: reps, externalLoadKg: 0)]);
      expect(
        comparedWith(_session(_now, [dips(12)]), _session(DateTime(2026, 12, 14), [dips(10)]), now: _now),
        '2 more reps than Push on 14 Dec.',
      );
      expect(headlineOf(_session(_now, [dips(12)])), (value: 12, unit: 'reps'));
    });
  });

  group('changes from the plan', () {
    final done = ExerciseEntry(exercise: _bench, sets: [_s(60, 10)]);

    test('a session that went to plan says nothing', () {
      expect(planChangesOf(_session(_now, [done], planned: const [_bench])), isEmpty);
      expect(planChangesOf(_session(_now, [done])), isEmpty);
    });

    test('skipped, swapped, added and not reached, each in a sentence', () {
      final s = _session(
        _now,
        [
          done,
          ExerciseEntry(exercise: _fly, isSkipped: true, skipReason: 'Time Constraint'),
          ExerciseEntry(
            exercise: _dip,
            sets: [_s(0, 12)],
            isSubstitution: true,
            substitutedForExerciseId: 'cgbp',
            substitutedForExerciseName: 'Close Grip Bench',
          ),
          ExerciseEntry(exercise: _plank, sets: const [SetEntry(weight: 0, reps: 0, durationSeconds: 60)], isTemporaryAddition: true),
        ],
        planned: const [
          _bench,
          _fly,
          Exercise(id: 'cgbp', name: 'Close Grip Bench', muscleGroup: 'Triceps', type: ExerciseType.barbellCompound),
          Exercise(id: 'raise', name: 'Lateral Raise', muscleGroup: 'Shoulders', type: ExerciseType.isolation),
        ],
      );
      expect([for (final c in planChangesOf(s)) c.text], [
        'Skipped Cable Fly. Short on time.',
        'Swapped Close Grip Bench for Dip.',
        'Added Plank.',
        "Didn't get to Lateral Raise.",
      ]);
    });
  });

  test('muscles count working sets, most first; warm-ups and skips are left out', () {
    final s = _session(_now, [
      ExerciseEntry(exercise: _dip, sets: [_s(0, 10)]),
      ExerciseEntry(exercise: _bench, sets: [_s(40, 10, SetType.warmUp), _s(60, 10), _s(70, 8), _s(50, 8, SetType.dropSet)]),
      ExerciseEntry(exercise: _fly, isSkipped: true),
    ]);
    expect(musclesOf(s), [(muscle: 'Chest', sets: 2), (muscle: 'Triceps', sets: 1)]);
  });

  group('how a lift is moving', () {
    ({DateTime date, ExerciseEntry entry}) log(int day, List<SetEntry> sets) =>
        (date: DateTime(2026, 12, day), entry: ExerciseEntry(exercise: _bench, sets: sets));

    test('up, down, the same, and how long it has been steady', () {
      expect(liftHistoryOf([log(8, [_s(60, 6)]), log(11, [_s(62.5, 6)])])!.summary(now: _now), 'Estimated max 75 kg, up 3 kg since 8 Dec');
      expect(liftHistoryOf([log(8, [_s(62.5, 6)]), log(11, [_s(60, 6)])])!.summary(now: _now), 'Estimated max 72 kg, down 3 kg since 8 Dec');
      expect(liftHistoryOf([log(8, [_s(60, 6)]), log(11, [_s(60, 6)])])!.summary(now: _now), 'Estimated max 72 kg, same as 8 Dec');
      expect(
        liftHistoryOf([log(1, [_s(55, 6)]), log(4, [_s(60, 6)]), log(8, [_s(60, 6)]), log(11, [_s(60, 6)])])!.summary(now: _now),
        'Estimated max 72 kg, steady since 4 Dec',
      );
      expect(liftHistoryOf([log(8, [_s(60, 6)])])!.summary(now: _now), 'Estimated max 72 kg, first time logged');
    });

    test('records are the sessions that beat everything before them, and stay on their session in a window', () {
      final h = liftHistoryOf([
        log(1, [_s(60, 6)]),
        log(4, [_s(65, 6)]),
        log(8, [_s(62.5, 6)]),
        log(11, [_s(70, 6)]),
      ])!;
      expect(h.records, {1, 3}, reason: 'the first lift is a baseline');
      expect(h.last(2).records, {1});
      expect(h.last(2).points.last.value, h.latest.value);
    });

    test('a skipped day and warm-ups are left out', () {
      final h = liftHistoryOf([
        log(8, [_s(60, 6)]),
        (date: DateTime(2026, 12, 11), entry: ExerciseEntry(exercise: _bench, isSkipped: true)),
        log(14, [_s(100, 6, SetType.warmUp), _s(62.5, 6)]),
      ])!;
      expect(h.points, hasLength(2));
      expect(h.changeText(3), '+3 kg');
    });

    test('moves without a load are judged by reps, holds by time', () {
      ({DateTime date, ExerciseEntry entry}) hold(int day, int seconds) => (
            date: DateTime(2026, 12, day),
            entry: ExerciseEntry(exercise: _plank, sets: [SetEntry(weight: 0, reps: 0, durationSeconds: seconds)]),
          );
      expect(liftHistoryOf([hold(8, 60), hold(11, 75)])!.summary(now: _now), 'Longest 1 min 15 s, up 15 s since 8 Dec');
      expect(liftHistoryOf([log(8, [_s(0, 10)]), log(11, [_s(0, 12)])])!.summary(now: _now), 'Most reps 12, up 2 reps since 8 Dec');
      final belt = liftHistoryOf([
        log(8, const [SetEntry(weight: 0, reps: 6, externalLoadKg: 10)]),
        log(11, const [SetEntry(weight: 0, reps: 6, externalLoadKg: 15)]),
      ])!;
      expect(belt.summary(now: _now), 'Estimated max BW + 18 kg, up 6 kg since 8 Dec');
    });
  });

  group('new bests', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      try {
        await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
      } catch (_) {}
    });
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await WorkoutService.instance.clearAll();
    });

    test('the best working set that beat every earlier session, with what it beat', () async {
      final svc = WorkoutService.instance;
      final first = _session(DateTime(2026, 12, 8), [ExerciseEntry(exercise: _bench, sets: [_s(60, 8)])]);
      final next = _session(DateTime(2026, 12, 14), [
        ExerciseEntry(exercise: _bench, sets: [_s(90, 8, SetType.warmUp), _s(62.5, 8), _s(65, 8), _s(80, 8, SetType.dropSet)]),
        ExerciseEntry(exercise: _fly, sets: [_s(20, 10)]),
      ]);
      await svc.saveSession(first);
      await svc.saveSession(next);

      expect(sessionBests(first, svc), isEmpty, reason: 'nothing to beat yet');
      final bests = sessionBests(next, svc);
      expect(bests, hasLength(1), reason: "the fly's first day is a baseline");
      expect(liftText(bests.single.set), '65 kg × 8', reason: 'never a warm-up or a drop');
      expect(liftText(bests.single.previous), '60 kg × 8');
      expect(previousOf(next, svc)!.id, first.id);
      expect(previousOf(first, svc), isNull);
    });
  });
}
