import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A stored session that counts how often it is turned into JSON.
class _CountingSession extends WorkoutSession {
  _CountingSession(int i)
      : super(
          id: 'counting_$i',
          date: DateTime(2026, 11, 1 + i),
          splitDayName: 'Counted',
          entries: const [],
        );

  static int encodes = 0;

  @override
  Map<String, dynamic> toJson() {
    encodes++;
    return super.toJson();
  }
}

const _bench = Exercise(id: 'draft_bench', name: 'Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound);

WorkoutSession _draft(int sets) => WorkoutSession(
      id: 'ws_draft_42',
      date: DateTime(2026, 12, 20),
      splitDayName: 'Push',
      entries: [
        ExerciseEntry(
          exercise: _bench,
          sets: [for (var i = 0; i < sets; i++) SetEntry(weight: 60, reps: 8 + i)],
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WorkoutService.instance.clearAll();
  });

  test('a draft write re-encodes only the draft, never the stored sessions', () async {
    final svc = WorkoutService.instance;
    for (var i = 0; i < 3; i++) {
      await svc.saveSession(_CountingSession(i));
    }
    await svc.flushPendingWrites();
    final before = _CountingSession.encodes;

    for (var i = 1; i <= 5; i++) {
      await svc.saveDraftSession(_draft(i));
    }
    await svc.flushPendingWrites();
    expect(_CountingSession.encodes, before, reason: 'stored sessions are encoded once, not on every draft write');

    // The store still holds every session and the newest draft.
    final prefs = await SharedPreferences.getInstance();
    final data = jsonDecode(prefs.getString('workout_data_v2')!) as Map<String, dynamic>;
    final sessions = (data['sessions'] as List).cast<Map<String, dynamic>>();
    expect(sessions.map((s) => s['id']), ['counting_0', 'counting_1', 'counting_2']);
    final draft = WorkoutSession.fromJson(data['draftSession'] as Map<String, dynamic>);
    expect(draft.entries.single.sets.length, 5);
    expect(data['setupDone'], isA<bool>());
  });

  test('a stored session re-saved under its id is written fresh', () async {
    final svc = WorkoutService.instance;
    await svc.saveSession(WorkoutSession(id: 'resave', date: DateTime(2026, 12, 1), splitDayName: 'A', entries: const []));
    await svc.saveSession(WorkoutSession(id: 'resave', date: DateTime(2026, 12, 1), splitDayName: 'B', entries: const []));
    await svc.flushPendingWrites();
    final prefs = await SharedPreferences.getInstance();
    final data = jsonDecode(prefs.getString('workout_data_v2')!) as Map<String, dynamic>;
    final sessions = (data['sessions'] as List).cast<Map<String, dynamic>>();
    expect(sessions.single['splitDayName'], 'B');
  });

  test('mid-workout draft writes do not notify every service listener', () async {
    final svc = WorkoutService.instance;
    var heard = 0;
    void listener() => heard++;
    svc.addListener(listener);
    addTearDown(() => svc.removeListener(listener));

    await svc.saveDraftSession(_draft(1));
    expect(heard, 1, reason: 'a draft starting is news for the Train tab');

    var draftHeard = 0;
    void draftListener() => draftHeard++;
    svc.draftListenable.addListener(draftListener);
    addTearDown(() => svc.draftListenable.removeListener(draftListener));

    heard = 0;
    await svc.saveDraftSession(_draft(2));
    await svc.saveDraftSession(_draft(3));
    expect(heard, 0, reason: 'a set logged mid-workout must not rebuild every history screen');
    expect(draftHeard, 2, reason: 'draft listeners hear every write');

    await svc.saveDraftSession(_draft(3), announce: true);
    expect(heard, 1, reason: 'leaving the session hands the draft back to the app');

    heard = 0;
    await svc.clearDraftSession();
    expect(heard, 1);
  });
}
