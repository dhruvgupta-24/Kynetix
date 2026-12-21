import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/exercise_definition.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/exercise_detail_sheet.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_rolling.dart';
import 'package:kynetix/widgets/muscle_body_map.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The detail sheet works its bests out once per change of saved history: a
// live workout's draft saves (one per logged set) don't rescan it, a saved
// session does, and the numbers show as they are (no count up from 0).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
    MuscleBodyMap.setCachedGeometryForTesting({
      'front': {
        'viewBox': '0 0 100 100',
        'paths': {'chest': 'M 0 0 L 10 10 Z'}
      },
      'back': {
        'viewBox': '0 0 100 100',
        'paths': {'back': 'M 0 0 L 10 10 Z'}
      },
    });
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WorkoutService.instance.clearAll();
  });

  const def = ExerciseDefinition(
    id: 'test_press',
    name: 'Test Press',
    category: 'Chest',
    bodyPart: 'Chest',
    equipment: 'Dumbbell',
    equipmentGroup: 'Dumbbell',
    targetMuscle: 'Chest',
    muscleGroup: 'Chest',
    instructions: ['Press.'],
    exerciseType: ExerciseType.dumbbell,
  );
  const press = Exercise(
    id: 'test_press',
    name: 'Test Press',
    muscleGroup: 'Chest',
    type: ExerciseType.dumbbell,
  );

  WorkoutSession session(String id, double kg) => WorkoutSession(
        id: id,
        date: DateTime(2026, 12, 1, 18),
        splitDayName: 'Push',
        entries: [
          ExerciseEntry(exercise: press, sets: [SetEntry(weight: kg, reps: 8)]),
        ],
        durationMinutes: 50,
      );

  testWidgets('a draft save does not rescan history; a saved session does', (tester) async {
    tester.view.physicalSize = const Size(411, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: ExerciseDetailSheet(definition: def, showAddButton: false)),
    ));
    await tester.pump();
    expect(find.textContaining('Nothing logged for this one yet'), findsOneWidget);
    final computes = ExerciseDetailSheet.debugBestsComputes;

    // A live workout saves its draft after every set.
    await tester.runAsync(() => WorkoutService.instance.saveDraftSession(session('ws_draft_1', 40)));
    await tester.runAsync(() => WorkoutService.instance.saveDraftSession(session('ws_draft_1', 42.5)));
    await tester.pump();
    expect(ExerciseDetailSheet.debugBestsComputes, computes,
        reason: 'draft saves must not rescan the history');

    // A finished session lands in history: the bests follow.
    await tester.runAsync(() => WorkoutService.instance.saveSession(session('ws_1', 45)));
    await tester.pump();
    // Past the panel's cross-fade from the empty line to the numbers.
    await tester.pump(const Duration(milliseconds: 400));
    expect(ExerciseDetailSheet.debugBestsComputes, computes + 1);
    expect(find.text('Best weight'), findsOneWidget);
    expect(find.bySemanticsLabel('45.0 kg'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bests show as they are on open, through the rolling number', (tester) async {
    tester.view.physicalSize = const Size(411, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => WorkoutService.instance.saveSession(session('ws_2', 60)));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: ExerciseDetailSheet(definition: def, showAddButton: false)),
    ));
    await tester.pump();
    // Same first frame as the last: nothing counts up from 0.
    expect(find.byType(KRollingNumber), findsNWidgets(3));
    expect(find.bySemanticsLabel('60.0 kg'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
