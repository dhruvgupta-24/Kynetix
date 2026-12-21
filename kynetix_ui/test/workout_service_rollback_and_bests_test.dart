import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _squat = Exercise(id: 'rb_squat', name: 'Back Squat', muscleGroup: 'Quads', type: ExerciseType.barbellCompound);
const _custom = Exercise(id: 'custom_rb_sled', name: 'Sled Push', muscleGroup: 'Quads', type: ExerciseType.bodyweight);

WorkoutSession _session(String id, String day, {List<ExerciseEntry> entries = const [], DateTime? date}) =>
    WorkoutSession(id: id, date: date ?? DateTime(2026, 12, 1), splitDayName: day, entries: entries);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
  });

  setUp(() async {
    WorkoutService.debugWriteOverride = null;
    SharedPreferences.setMockInitialValues({});
    await WorkoutService.instance.clearAll();
  });

  tearDown(() => WorkoutService.debugWriteOverride = null);

  group('saveSession rolls back when the disk write fails', () {
    test('a failed edit leaves the stored version, a failed add leaves nothing', () async {
      final svc = WorkoutService.instance;
      await svc.saveSession(_session('rb_edit', 'Legs'));
      await svc.flushPendingWrites();

      WorkoutService.debugWriteOverride = (key, json) async => throw StateError('disk full');
      var heard = 0;
      void listener() => heard++;
      svc.addListener(listener);
      addTearDown(() => svc.removeListener(listener));

      await expectLater(svc.saveSession(_session('rb_edit', 'Legs, edited')), throwsStateError);
      expect(svc.sessions.single.splitDayName, 'Legs', reason: 'the edit never reached the disk');

      await expectLater(
        svc.saveSession(_session('rb_new', 'Push', entries: [
          ExerciseEntry(exercise: _custom, sets: const [SetEntry(weight: 0, reps: 10, externalLoadKg: 40)]),
        ])),
        throwsStateError,
      );
      expect(svc.sessions.map((s) => s.id), ['rb_edit']);
      expect(svc.unsyncedSessionIds, isNot(contains('rb_new')));
      expect(svc.customExercises.map((e) => e.id), isNot(contains('custom_rb_sled')));
      expect(heard, 2, reason: 'listeners hear the rollback, so nothing keeps showing the failed save');
    });

    test('a failed finish keeps the draft it was finishing', () async {
      final svc = WorkoutService.instance;
      final draft = _session('ws_draft_77', 'Pull', entries: [
        ExerciseEntry(exercise: _squat, sets: const [SetEntry(weight: 100, reps: 5)]),
      ]);
      await svc.saveDraftSession(draft);
      await svc.flushPendingWrites();

      WorkoutService.debugWriteOverride = (key, json) async => throw StateError('disk full');
      await expectLater(
        svc.saveSession(_session(WorkoutService.finishedIdFor(draft.id), 'Pull', entries: draft.entries)),
        throwsStateError,
      );
      expect(svc.draftSession?.id, 'ws_draft_77');
      expect(svc.draftStartedAt, isNotNull);
      expect(svc.sessions, isEmpty);
    });
  });

  group('Bests look at the whole history', () {
    test('a best older than the recent window still counts', () async {
      final svc = WorkoutService.instance;
      // The heaviest squat is the oldest of twelve sessions.
      for (var i = 0; i < 12; i++) {
        await svc.saveSession(_session(
          'rb_best_$i',
          'Legs',
          date: DateTime(2026, 1, 1).add(Duration(days: i * 3)),
          entries: [
            ExerciseEntry(exercise: _squat, sets: [
              SetEntry(weight: i == 0 ? 180 : 100, reps: i == 1 ? 15 : 5),
              const SetEntry(weight: 200, reps: 1, setType: SetType.warmUp),
            ]),
          ],
        ));
      }
      expect(svc.historyFor(_squat.id), hasLength(10), reason: 'the default stays the recent window');
      expect(svc.historyFor(_squat.id, limit: null), hasLength(12));

      final bests = svc.exerciseBests(_squat.id);
      expect(bests.hasLogs, isTrue);
      expect(bests.maxWeight, 180, reason: 'warm-ups never count as bests');
      expect(bests.maxReps, 15);
      expect(bests.bestE1rm, closeTo(const SetEntry(weight: 180, reps: 5).estimatedOneRepMax, 0.001));

      expect(svc.exerciseBests('never_logged').hasLogs, isFalse);
    });
  });
}
