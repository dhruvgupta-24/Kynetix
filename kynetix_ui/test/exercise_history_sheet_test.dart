import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_session_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/session_exercise_card.dart' show LiftTrend;
import 'package:kynetix/widgets/session_summary.dart';

// Mid-workout: a lift's own history, in plain words with its line, and one
// plan card whose sets tick off as they are logged.

const _press = Exercise(
  id: 'zq_press',
  name: 'DB Shoulder Press',
  muscleGroup: 'Shoulders',
  type: ExerciseType.dumbbell,
  defaultTargetSets: 3,
);

void main() {
  final svc = WorkoutService.instance;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await svc.init();
  });
  tearDown(() => svc.clearAll());

  WorkoutSession day(int ago, List<SetEntry> sets) {
    final date = DateTime.now().subtract(Duration(days: ago));
    return WorkoutSession(
      id: 'ws_${date.millisecondsSinceEpoch}',
      date: date,
      splitDayName: 'Shoulders',
      entries: [ExerciseEntry(exercise: _press, sets: sets)],
      durationMinutes: 40,
    );
  }

  Future<void> open(WidgetTester tester, {double scale = 1}) async {
    tester.view.physicalSize = const Size(1236, 2751);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: WorkoutSessionScreen(
        splitDay: const SplitDay(weekday: 3, name: 'Shoulders', exercises: [_press]),
        date: DateTime.now(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Exercise history').first);
    await tester.pumpAndSettle();
  }

  testWidgets('shows the best, the line, and sets that share a weight', (tester) async {
    await tester.runAsync(() async {
      await svc.saveSession(day(21, const [SetEntry(weight: 18, reps: 10), SetEntry(weight: 18, reps: 9)]));
      await svc.saveSession(day(14, const [SetEntry(weight: 20, reps: 10), SetEntry(weight: 20, reps: 9), SetEntry(weight: 20, reps: 8)]));
      await svc.saveSession(day(7, const [
        SetEntry(weight: 10, reps: 12, setType: SetType.warmUp),
        SetEntry(weight: 20, reps: 9),
        SetEntry(weight: 17.5, reps: 12),
      ]));
    });
    await open(tester);
    expect(find.text('Your best, ${dayMonth(DateTime.now().subtract(const Duration(days: 14)))}'), findsOneWidget);
    expect(find.byType(LiftTrend), findsOneWidget);
    expect(find.text('20 kg × 10, 9, 8'), findsOneWidget);
    expect(find.text('20 kg × 9'), findsOneWidget);
    expect(find.text('17.5 kg × 12'), findsOneWidget);
    expect(find.textContaining('10 kg × 12'), findsNothing, reason: 'warm-ups are not the story');
    expect(find.textContaining('1RM'), findsNothing);
    expect(find.textContaining('→'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no history says so; large text fits', (tester) async {
    await open(tester);
    expect(find.text('No history yet. Your first set starts it.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => svc.saveSession(day(7, const [SetEntry(weight: 20, reps: 9), SetEntry(weight: 17.5, reps: 12)])));
    await open(tester, scale: 2);
    expect(find.text('Last sessions'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
