import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_history_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_sparkline.dart';
import 'package:kynetix/widgets/session_exercise_card.dart';
import 'package:kynetix/widgets/session_summary.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// A session's own page: what it moved, what changed since last time and from
// the plan (only when something did), its new bests, and every lift with its
// sets and where it stands. No tags on ordinary sets, no "+0%", no "e1RM".

const _bench = Exercise(id: 'bench', name: 'Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound);
const _fly = Exercise(id: 'fly', name: 'Cable Fly', muscleGroup: 'Chest', type: ExerciseType.cableMachine, supersetGroupId: 'a');
const _raise = Exercise(id: 'raise', name: 'Lateral Raise', muscleGroup: 'Shoulders', type: ExerciseType.isolation, supersetGroupId: 'a');
const _plank = Exercise(id: 'plank', name: 'Plank', muscleGroup: 'Core', type: ExerciseType.bodyweight);
const _dip = Exercise(id: 'dip', name: 'Dip', muscleGroup: 'Triceps', type: ExerciseType.bodyweight);

final _today = DateTime.now();
DateTime _at(int ago) => DateTime(_today.year, _today.month, _today.day, 18).subtract(Duration(days: ago));
SetEntry _s(double kg, int reps, [SetType type = SetType.normal]) => SetEntry(weight: kg, reps: reps, setType: type);

WorkoutSession _push(int ago, double kg, {int? minutes = 50, List<ExerciseEntry> more = const [], List<Exercise>? planned}) =>
    WorkoutSession(
      id: 'ws_$ago',
      date: _at(ago),
      splitDayName: 'Push',
      entries: [
        ExerciseEntry(exercise: _bench, sets: [_s(40, 10, SetType.warmUp), _s(kg, 10), _s(kg, 8)]),
        ...more,
      ],
      durationMinutes: minutes,
      plannedExercises: planned,
    );

Future<void> _open(WidgetTester tester, WorkoutSession session, {Size size = const Size(411, 2600), double scale = 1, bool still = false}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: still),
      child: child!,
    ),
    home: SessionDetailPage(session: session, service: WorkoutService.instance),
  ));
  if (still) {
    await tester.pump();
  } else {
    await tester.pumpAndSettle();
  }
}

Finder _says(String text) => find.byWidgetPredicate((w) => w is Text && w.data == unbroken(text));

void main() {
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

  testWidgets('a session that went to plan says what it moved, and nothing about the plan', (tester) async {
    final semantics = tester.ensureSemantics();
    final before = _push(10, 100, planned: const [_bench]);
    final session = _push(3, 102.5, planned: const [_bench]);
    await WorkoutService.instance.saveSession(before);
    await WorkoutService.instance.saveSession(session);
    await _open(tester, session);

    expect(find.bySemanticsLabel('1,845 kilograms moved'), findsOneWidget);
    expect(_says('45 kg more than Push on ${dayMonth(before.date)}.'), findsOneWidget);
    expect(find.textContaining('Planned'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('e1RM'), findsNothing);
    expect(find.text('Trained'), findsNothing);
    expect(find.text('Completed'), findsNothing);
    expect(find.text('W'), findsNothing, reason: 'ordinary sets carry their number only');
    expect(find.text('Warm-up'), findsOneWidget);

    // The new best, the way the finish screen says it.
    expect(find.text('New best'), findsNWidgets(2), reason: 'its heading, and the lift itself');
    expect(find.text('beat 100 kg × 10'), findsOneWidget);
    expect(_says('Estimated max 136.7 kg, up 3.3 kg since ${dayMonth(before.date)}'), findsOneWidget);
    final line = tester.widget<KSparkline>(find.byType(KSparkline));
    expect(line.marks, {1}, reason: 'the first session is the baseline');
    expect(find.bySemanticsLabel('Set 1, 102.5 kg, 10 reps, new best'), findsOneWidget);
    expect(find.bySemanticsLabel('Warm-up, 40 kg, 10 reps'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('what changed from the plan is a short list; holds, drops and supersets read right', (tester) async {
    final session = _push(
      1,
      60,
      planned: const [_bench, _dip],
      more: [
        ExerciseEntry(exercise: _dip, isSkipped: true, skipReason: 'Equipment Busy'),
        ExerciseEntry(exercise: _fly, sets: [_s(20, 12), _s(15, 10, SetType.dropSet)], isTemporaryAddition: true),
        ExerciseEntry(exercise: _raise, sets: [_s(10, 15)], isSubstitution: true, substitutedForExerciseName: 'Face Pull'),
        ExerciseEntry(exercise: _plank, sets: const [SetEntry(weight: 0, reps: 0, durationSeconds: 75)], notes: 'Hips stayed up'),
      ],
    );
    await WorkoutService.instance.saveSession(session);
    await _open(tester, session);

    expect(find.text('Skipped Dip. Equipment busy.'), findsOneWidget);
    expect(find.text('Added Cable Fly.'), findsOneWidget);
    expect(find.text('Swapped Face Pull for Lateral Raise.'), findsOneWidget);
    expect(find.byType(SessionExerciseCard), findsNWidgets(4), reason: 'a skipped lift has nothing to show');
    expect(find.text('Superset with Lateral Raise'), findsOneWidget);
    expect(find.text('Superset with Cable Fly'), findsOneWidget);
    expect(find.text('Drop'), findsOneWidget);
    expect(find.text('1 min 15 s'), findsNWidgets(2), reason: 'the figure and its row, never 0 kg × 0 reps');
    expect(find.text('Hips stayed up'), findsOneWidget);
    expect(find.text('The first Push in your log.'), findsOneWidget);
  });

  testWidgets('a held finger reads one session off the line, and lifting it brings the summary back', (tester) async {
    for (final (ago, kg) in [(12, 60.0), (9, 62.5), (6, 61.0)]) {
      await WorkoutService.instance.saveSession(_push(ago, kg));
    }
    final session = _push(3, 65);
    await WorkoutService.instance.saveSession(session);
    await _open(tester, session);

    final summary = _says('Estimated max 86.7 kg, up 5.3 kg since ${dayMonth(_at(6))}');
    expect(summary, findsOneWidget);
    final chart = tester.getRect(find.byType(KSparkline));
    final finger = await tester.startGesture(Offset(chart.left + 10, chart.center.dy));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_says('${dayMonth(_at(12))}: estimated max 80 kg, 60 kg × 10'), findsOneWidget);
    await finger.moveTo(Offset(chart.left + chart.width / 3, chart.center.dy));
    await tester.pump();
    await finger.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(_says('${dayMonth(_at(9))}: estimated max 83.3 kg, 62.5 kg × 10'), findsOneWidget);
    await finger.up();
    await tester.pumpAndSettle();
    expect(summary, findsOneWidget);
  });

  testWidgets('share opens the share studio; a session with no time logged has nothing true to share', (tester) async {
    await _open(tester, _push(3, 60, minutes: null));
    expect(find.byTooltip('Share workout'), findsNothing);
    expect(find.text('min'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _open(tester, _push(3, 60));
    expect(find.byTooltip('Share workout'), findsOneWidget);
    expect(find.byTooltip('Delete workout'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
  });

  testWidgets('reduced motion shows the bars at full length on the first frame', (tester) async {
    await _open(tester, _push(3, 80), still: true);
    await tester.pump();
    final bars = tester.widgetList<LoadBar>(find.descendant(of: find.byType(SessionExerciseCard), matching: find.byType(LoadBar)));
    expect([for (final b in bars) b.share], [0.5, 1, 1], reason: 'the 40 kg warm-up is half the 80 kg sets');
    final painted = tester.widgetList<CustomPaint>(
      find.descendant(of: find.byType(SessionExerciseCard), matching: find.descendant(of: find.byType(LoadBar), matching: find.byType(CustomPaint))),
    );
    expect([for (final p in painted) (p.painter! as dynamic).share], [0.5, 1, 1]);
  });

  for (final (width, scale) in [(320.0, 1.0), (320.0, 2.0), (411.0, 1.5)]) {
    testWidgets('lays out at ${width.toInt()} px and ${scale}x text without overflow', (tester) async {
      await WorkoutService.instance.saveSession(_push(9, 100));
      final session = _push(
        2,
        102.5,
        more: [
          ExerciseEntry(
            exercise: _dip,
            sets: const [SetEntry(weight: 0, reps: 10, externalLoadKg: 12.5), SetEntry(weight: 0, reps: 12, externalLoadKg: 0)],
          ),
          ExerciseEntry(exercise: _fly, sets: [_s(20, 12), _s(15, 10, SetType.dropSet), _s(12.5, 10, SetType.dropSet)]),
          ExerciseEntry(exercise: _raise, isSkipped: true),
        ],
      ).copyWith(status: WorkoutStatus.partial, notes: 'Left shoulder felt fine on incline.');
      await WorkoutService.instance.saveSession(session);
      await _open(tester, session, size: Size(width, 5000), scale: scale);
      expect(tester.takeException(), isNull);
      expect(find.text('Partial'), findsOneWidget);
      expect(find.text('BW + 12.5 kg'), findsWidgets);
    });
  }
}
