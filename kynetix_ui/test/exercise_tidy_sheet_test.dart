import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_setup_screen.dart' show showCreateCustomExerciseSheet;
import 'package:kynetix/services/exercise_library_service.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/exercise_picker_sheet.dart';
import 'package:kynetix/widgets/exercise_tidy_sheet.dart';

import 'support/real_render.dart';

// The merge screens: what was tidied is said once, a close match is a
// question with two answers and a way back, and a name that is taken is
// offered before a second copy exists.

const _forearm = Exercise(id: 'custom_1', name: 'Forearm Machine', muscleGroup: 'Forearms', type: ExerciseType.cableMachine);
const _forearm2 = Exercise(id: 'custom_2', name: 'Forearm Machine', muscleGroup: 'Forearms', type: ExerciseType.cableMachine);
const _smith = Exercise(id: 'custom_3', name: 'Smith Incline Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound);
const _fky = Exercise(id: 'custom_4', name: 'Low To High Cable Fky', muscleGroup: 'Chest', type: ExerciseType.cableMachine);
const _fly = Exercise(id: 'custom_5', name: 'Low To High Cable Fly', muscleGroup: 'Chest', type: ExerciseType.cableMachine);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = WorkoutService.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await loadRealFonts();
    await ExerciseLibraryService.instance.initialize();
  });

  WorkoutSession day(int n, Exercise e) => WorkoutSession(
        id: 'ws_$n',
        date: DateTime(2026, 12, n),
        splitDayName: 'Gym',
        durationMinutes: 30,
        entries: [ExerciseEntry(exercise: e, sets: [SetEntry(weight: 20.0 + n, reps: 10)])],
      );

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
        await svc.clearAll();
        await svc.initForUser('person');
        await svc.loadSplitAndCustomExercisesFromCloud(svc.split, const [_forearm, _forearm2, _smith, _fky, _fly]);
        await svc.bulkImportCloudSessions([day(1, _forearm), day(2, _forearm2), day(3, _smith), day(4, _fky), day(5, _fly)]);
      });

  Future<void> tapAnd(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.tap(f);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
  }

  Widget opener(void Function(BuildContext) open) => Scaffold(
        body: Builder(builder: (context) => Center(child: TextButton(onPressed: () => open(context), child: const Text('open')))),
      );

  for (final scale in [1.0, 2.0]) {
    testWidgets('the picker says what was tidied, once, and leads to the merges (text x$scale)', (tester) async {
      await seed(tester);
      await pumpReal(tester, opener(showExercisePickerSheet), textScale: scale, settle: false);
      await tapAnd(tester, find.text('open'));
      expect(find.text('Tidied up 1 duplicate'), findsOneWidget);
      if (scale == 1) expect(find.text('Forearm Machine'), findsOneWidget, reason: 'listed once');
      await tapAnd(tester, find.text('Tidied up 1 duplicate'));
      expect(find.text('One exercise, one history'), findsOneWidget);
      expect(find.text('Same exercise?'), findsOneWidget);
      expect(svc.newMerges, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('merge, undo, keep apart, split off', (tester) async {
    await seed(tester);
    await pumpReal(tester, opener(showExerciseTidySheet), settle: false);
    await tapAnd(tester, find.text('open'));
    expect(svc.duplicateSuggestions, hasLength(2));

    await tapAnd(tester, find.bySemanticsLabel('Merge Low To High Cable Fky into Low To High Cable Fly'));
    expect(svc.historyFor(_fly.id, limit: null), hasLength(2));
    expect(find.textContaining('One history now.'), findsOneWidget);
    await tapAnd(tester, find.text('Undo'));
    expect(svc.historyFor(_fly.id, limit: null), hasLength(1));
    expect(svc.duplicateSuggestions, hasLength(2), reason: 'the question is open again');

    await tapAnd(tester, find.bySemanticsLabel(RegExp('Keep Smith Incline Press apart')));
    expect(svc.duplicateSuggestions, hasLength(1));

    await tapAnd(tester, find.bySemanticsLabel(RegExp(r'^Forearm Machine\. 1 copy joined, 2 workouts together')));
    await tapAnd(tester, find.bySemanticsLabel(RegExp('Split Forearm Machine off')));
    expect(svc.workoutsWith(_forearm.id), 1);
    expect(svc.workoutsWith(_forearm2.id), 1);
    await tester.pump(const Duration(seconds: 20));
  });

  testWidgets('merge all', (tester) async {
    await seed(tester);
    await pumpReal(tester, opener(showExerciseTidySheet), settle: false);
    await tapAnd(tester, find.text('open'));
    await tapAnd(tester, find.text('Merge all 2'));
    expect(svc.duplicateSuggestions, isEmpty);
    expect(svc.exerciseMerges, hasLength(3));
    await tapAnd(tester, find.text('Undo'));
    expect(svc.duplicateSuggestions, hasLength(2));
    await tester.pump(const Duration(seconds: 20));
  });

  testWidgets('a taken name is offered before a second copy is made', (tester) async {
    await seed(tester);
    Exercise? got;
    await pumpReal(
      tester,
      opener((c) async => got = await showCreateCustomExerciseSheet(c, name: 'forearm machine')),
      settle: false,
    );
    await tapAnd(tester, find.text('open'));
    expect(find.text('This one exists. 2 workouts logged.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Forearm machin');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Did you mean this one? 2 workouts logged.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Zercher carry');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Use it'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'forearm machines');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 400));
    await tapAnd(tester, find.text('Use it'));
    expect(got?.id, svc.customExercises.firstWhere((e) => e.name == 'Forearm Machine').id);
    expect(svc.customExercises, hasLength(4));
  });
}
