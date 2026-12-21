import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_history_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Workout history polish: the session date flies into the session's page
// (and closing history never flings it elsewhere), a first-ever lift is not
// a PR, calendar days are full-size targets, and nothing overflows at 2x.

const _bench = Exercise(
  id: 'bench',
  name: 'Bench Press',
  muscleGroup: 'Chest',
  type: ExerciseType.barbellCompound,
);

WorkoutSession _session(String id, DateTime date, double kg) => WorkoutSession(
      id: id,
      date: date,
      splitDayName: 'Push',
      entries: [
        ExerciseEntry(exercise: _bench, sets: [SetEntry(weight: kg, reps: 8)]),
      ],
      durationMinutes: 50,
    );

Future<void> _seed(List<WorkoutSession> sessions) async {
  for (final s in sessions) {
    await WorkoutService.instance.saveSession(s);
  }
}

Future<void> _pumpHistory(WidgetTester tester, {double textScale = 1.0}) async {
  tester.view.physicalSize = const Size(411, 1800);
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const WorkoutHistoryScreen()),
            ),
            child: const Text('Open history'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Open history'));
  await tester.pumpAndSettle();
}

Future<void> _openSessionsTab(WidgetTester tester) async {
  await tester.tap(find.text('Sessions'));
  await tester.pumpAndSettle();
}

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

  testWidgets('the row date flies into the session page and back; closing history flies nothing', (tester) async {
    final day = DateTime.now().subtract(const Duration(days: 1));
    await _seed([_session('ws_hero_1', DateTime(day.year, day.month, day.day, 18), 60)]);
    await _pumpHistory(tester);
    await _openSessionsTab(tester);

    expect(find.byType(SessionHero), findsOneWidget, reason: 'only the session rows carry the hero');
    await tester.tap(find.byType(SessionHero));
    // Mid-flight: the shuttle lays both faces out without errors.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Planned vs. executed'), findsOneWidget);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();

    // Leaving history: its heroes are switched off before the pop's flight.
    await tester.pageBack();
    await tester.pump();
    final mode = tester.widget<HeroMode>(find.ancestor(
      of: find.byType(SessionHero),
      matching: find.byType(HeroMode),
    ).first);
    expect(mode.enabled, isFalse);
    await tester.pumpAndSettle();
    expect(find.text('Open history'), findsOneWidget);
  });

  testWidgets('a first-ever lift sets the baseline; only a later better lift is a PR', (tester) async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 9));
    await _seed([
      _session('ws_first', first.add(const Duration(hours: 18)), 60),
      _session('ws_better', first.add(const Duration(days: 3, hours: 18)), 70),
    ]);
    await _pumpHistory(tester);
    await _openSessionsTab(tester);

    expect(find.text('1 PR'), findsOneWidget, reason: 'the 70 kg session beat the 60 kg one; the first lift is no PR');
  });

  testWidgets('calendar days are 48 dp targets', (tester) async {
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, 1, 18);
    await _seed([_session('ws_cal', day, 60)]);
    await _pumpHistory(tester);
    await _openSessionsTab(tester);

    final cell = find.ancestor(of: find.text('1').first, matching: find.byType(GestureDetector)).first;
    expect(tester.getSize(cell).height, greaterThanOrEqualTo(48));
  });

  testWidgets('analytics (achievements included) and sessions lay out at 2x text without overflow', (tester) async {
    final now = DateTime.now();
    await _seed([
      for (var i = 0; i < 4; i++)
        _session('ws_a$i', DateTime(now.year, now.month, now.day, 18).subtract(Duration(days: 2 * i + 1)), 60.0 + i * 2.5),
    ]);
    await _pumpHistory(tester, textScale: 2.0);
    await tester.dragUntilVisible(
      find.text('Achievements'),
      find.byType(CustomScrollView).first,
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await _openSessionsTab(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the e1RM chart: a touch reads one session with one tick, a vertical swipe never leaves it stuck', (tester) async {
    final now = DateTime.now();
    await _seed([
      for (var i = 0; i < 5; i++)
        _session('ws_c$i', DateTime(now.year, now.month, now.day, 18).subtract(Duration(days: 3 * (5 - i))), 60.0 + i * 2.5),
    ]);
    var ticks = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') ticks++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await _pumpHistory(tester);
    // Visit Sessions and come back: KSegmented (lib/ui) only creates its
    // thumb controller on a change, and creating it in dispose asserts.
    await _openSessionsTab(tester);
    await tester.tap(find.text('Analytics'));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('Recent e1RM change'),
      find.byType(CustomScrollView).first,
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recent e1RM change'));
    await tester.pumpAndSettle();
    const hint = 'Touch and drag to inspect each session';
    expect(find.text(hint), findsOneWidget);

    final plot = find.byWidgetPredicate((w) => w is CustomPaint && w.painter.runtimeType.toString() == '_LineChartPainter');
    expect(plot, findsOneWidget);

    ticks = 0;
    final hold = await tester.startGesture(tester.getCenter(plot));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text(hint), findsNothing, reason: 'a held touch reads the session under it');
    expect(ticks, 1, reason: 'one tick when the finger lands');
    await hold.up();
    await tester.pump();
    expect(find.text(hint), findsOneWidget, reason: 'lifting the finger clears the readout');

    final swipe = await tester.startGesture(tester.getCenter(plot));
    await tester.pump(const Duration(milliseconds: 150));
    await swipe.moveBy(const Offset(0, -40));
    await swipe.moveBy(const Offset(0, -40));
    await tester.pump();
    await swipe.up();
    await tester.pumpAndSettle();
    expect(find.text(hint), findsOneWidget, reason: 'losing the touch to the sheet scroll clears the readout');
  });
}
