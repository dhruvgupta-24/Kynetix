import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/workout_service.dart';

// The all-time PR count on the Train tab rebuilds on every logged set. It
// must give exactly what the per-entry rule (isPersonalRecord) gives, in one
// pass over history.

int _slowCount(WorkoutService svc) {
  var n = 0;
  for (final session in svc.sessions) {
    for (final entry in session.entries) {
      final top = entry.topProgressionSet ?? entry.topWorkingSet ?? entry.topSet;
      if (top == null) continue;
      if (svc.isPersonalRecord(top, entry.exercise.id, session.date)) n++;
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WorkoutService.instance.clearAll();
  });

  final exercises = [
    for (final (id, name) in [('bench_press', 'Bench'), ('squat', 'Squat'), ('row', 'Row')])
      Exercise(id: id, name: name, muscleGroup: 'Chest', type: ExerciseType.barbellCompound),
  ];

  test('same count as the per-entry rule, ties and same-moment sessions included', () async {
    final rng = Random(7);
    final start = DateTime(2026, 1, 1, 18);
    for (var i = 0; i < 120; i++) {
      // Every 10th session shares its moment with the one before.
      final date = start.add(Duration(days: i - (i % 10 == 9 ? 1 : 0)));
      await WorkoutService.instance.saveSession(WorkoutSession(
        id: 's$i',
        date: date,
        splitDayName: 'Day',
        entries: [
          for (final ex in exercises)
            if (rng.nextInt(4) != 0)
              ExerciseEntry(exercise: ex, sets: [
                for (var k = 0; k < 3; k++)
                  SetEntry(weight: 40 + rng.nextInt(8) * 5.0, reps: 5 + rng.nextInt(4), setType: SetType.normal),
              ]),
        ],
      ));
    }
    final svc = WorkoutService.instance;
    expect(svc.sessions.length, 120);
    final slow = _slowCount(svc);
    expect(slow, greaterThan(0));
    expect(svc.countPersonalRecords(), slow);
  });

  test('a first-ever set is a baseline, not a PR', () async {
    await WorkoutService.instance.saveSession(WorkoutSession(
      id: 'only',
      date: DateTime(2026, 2, 1),
      splitDayName: 'Day',
      entries: [ExerciseEntry(exercise: exercises.first, sets: const [SetEntry(weight: 100, reps: 5, setType: SetType.normal)])],
    ));
    expect(WorkoutService.instance.countPersonalRecords(), 0);
  });
}
