import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_session_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Regression tests for the live workout session audit (rest timer, steppers,
// logging feedback, saves, journal rows, touch targets).
void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  tearDown(() async {
    WorkoutService.debugWriteOverride = null;
    await WorkoutService.instance.clearDraftSession();
  });

  Future<void> pumpSession(WidgetTester tester, List<Exercise> exercises, {String name = 'Live fixes'}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: WorkoutSessionScreen(
        splitDay: SplitDay(weekday: 2, name: name, exercises: exercises),
        date: DateTime.now(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  group('Rest belongs to the session', () {
    testWidgets('rest keeps running when auto-advance moves to the next exercise', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'rc_row', name: 'Seated Row', muscleGroup: 'Back', type: ExerciseType.cableMachine, defaultTargetSets: 1),
        Exercise(id: 'rc_pull', name: 'Lat Pulldown', muscleGroup: 'Back', type: ExerciseType.cableMachine, defaultTargetSets: 2),
      ]);

      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      expect(find.text('Skip'), findsOneWidget, reason: 'logging the set starts the rest');

      // The exercise is done, so the session glides to the next one.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(find.text('Exercise 2 of 2'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget, reason: 'the rest that logging started must survive the move');
    });

    testWidgets('rest keeps running across a swipe to another exercise', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'rs_a', name: 'Leg Press', muscleGroup: 'Quads', type: ExerciseType.cableMachine, defaultTargetSets: 3),
        Exercise(id: 'rs_b', name: 'Leg Curl', muscleGroup: 'Hamstrings', type: ExerciseType.cableMachine, defaultTargetSets: 3),
      ]);

      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      expect(find.text('Skip'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.text('Exercise 2 of 2'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
    });
  });
}
