import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/ui/k_rolling.dart';
import 'package:kynetix/widgets/exercise_progression_chart.dart';

// The progression chart: a held press picks a point with one tick, a
// sideways scrub ticks only every 12 px or more, a vertical drag is left to
// the page's scroll, and the read-out is a rolling number.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bench = Exercise(
    id: 'bench_press',
    name: 'Barbell Bench Press',
    muscleGroup: 'Chest',
    type: ExerciseType.barbellCompound,
  );

  /// [n] sessions a week apart, the weight climbing 2.5 kg each time.
  List<({DateTime date, ExerciseEntry entry})> history(int n) => [
        for (var i = 0; i < n; i++)
          (
            date: DateTime(2026, 1, 5).add(Duration(days: 7 * i)),
            entry: ExerciseEntry(
              exercise: bench,
              sets: [SetEntry(weight: 60 + 2.5 * i, reps: 8)],
            ),
          ),
      ];

  late int haptics;
  setUp(() {
    haptics = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics++;
        return null;
      },
    );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<Finder> pumpChart(WidgetTester tester, int n) async {
    tester.view.physicalSize = const Size(411, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              const SizedBox(height: 40),
              ExerciseProgressionChart(exerciseName: 'Barbell Bench Press', history: history(n)),
              const SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The plot is the chart's only CustomPaint with a fixed 72 px height.
    return find.byWidgetPredicate((w) => w is CustomPaint && w.size.height == 72);
  }

  testWidgets('a held press picks the nearest point, with one tick', (tester) async {
    final plot = await pumpChart(tester, 3);
    expect(find.byType(KRollingNumber), findsOneWidget);
    // Overall progress for the latest session is the default read-out.
    expect(find.bySemanticsLabel(RegExp(r'^[-+]?\d+(\.\d+)?% on 19 Jan')), findsOneWidget);

    final rect = tester.getRect(plot);
    final gesture = await tester.startGesture(Offset(rect.left + 8, rect.center.dy));
    await tester.pump(const Duration(milliseconds: 150)); // past the tap's press timeout
    expect(haptics, 1);
    expect(find.bySemanticsLabel(RegExp(r'^0% on 5 Jan')), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(haptics, 1, reason: 'one tick per touch');
    // The pick stays readable after the finger lifts.
    expect(find.bySemanticsLabel(RegExp(r'^0% on 5 Jan')), findsOneWidget);
  });

  testWidgets('a sideways scrub ticks only when points are 12 px apart', (tester) async {
    // 60 points across ~330 px: about 5.5 px between neighbours.
    final plot = await pumpChart(tester, 60);
    final rect = tester.getRect(plot);
    final gesture = await tester.startGesture(Offset(rect.left + 2, rect.center.dy));
    for (var x = rect.left + 2; x <= rect.right - 2; x += 3) {
      await gesture.moveTo(Offset(x, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 8));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    // A tick per point would be ~60; spaced at 12 px it is at most width/12.
    expect(haptics, greaterThan(1));
    expect(haptics, lessThanOrEqualTo((rect.width / 12).ceil() + 1));
    // The read-out names the picked point (the plot's own label names both
    // ends of the line, so match the read-out's shape exactly).
    expect(find.bySemanticsLabel(RegExp(r'^[-+]?\d+(\.\d+)?% on \d+ \w+')), findsOneWidget);
  });

  testWidgets('a vertical drag on the plot scrolls the page, it does not scrub', (tester) async {
    final plot = await pumpChart(tester, 3);
    final before = tester.getTopLeft(plot);
    await tester.drag(plot, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(plot).dy, lessThan(before.dy));
    expect(haptics, 0);
    expect(find.bySemanticsLabel(RegExp(r'^[-+]?\d+(\.\d+)?% on 19 Jan')), findsOneWidget);
  });

  testWidgets('switching metric rolls the read-out to the new value', (tester) async {
    await pumpChart(tester, 3);
    await tester.tap(find.text('Weight'));
    await tester.pump();
    expect(haptics, 1);
    await tester.pump(const Duration(milliseconds: 140)); // mid-glide
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('^65 kg on 19 Jan')), findsOneWidget);
  });
}
