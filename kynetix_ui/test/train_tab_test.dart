import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_history_screen.dart';
import 'package:kynetix/screens/workout_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The Train tab: a paused workout can be discarded and brought back, the
// tab's sections keep their state while scrolling, its entrance plays the
// first time the tab is actually seen, and it does not recompute its
// dashboard while it is hidden or covered.

const _bench = Exercise(
  id: 'bench',
  name: 'Bench Press',
  muscleGroup: 'Chest',
  type: ExerciseType.barbellCompound,
);

WorkoutSession _draft() => WorkoutSession(
      id: 'ws_draft_1766300000000',
      date: DateTime.now(),
      splitDayName: 'Push',
      entries: [
        ExerciseEntry(exercise: _bench, sets: const [SetEntry(weight: 60, reps: 8)]),
      ],
    );

/// Opacity of every fade between [finder] and the screen.
List<double> _fadesAbove(WidgetTester tester, Finder finder) => tester
    .widgetList<FadeTransition>(find.ancestor(of: finder, matching: find.byType(FadeTransition)))
    .map((f) => f.opacity.value)
    .toList();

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
    await WorkoutService.instance.saveSplit(developersChoiceSplit);
  });

  testWidgets('discarding a paused workout offers Undo, which brings it back', (tester) async {
    final svc = WorkoutService.instance;
    final started = DateTime.now().subtract(const Duration(minutes: 25));
    await tester.runAsync(() => svc.saveDraftSession(_draft(), startedAt: started));

    await tester.pumpWidget(const MaterialApp(home: WorkoutScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Workout in progress'), findsOneWidget);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(svc.draftSession, isNull);
    expect(find.text('Workout in progress'), findsNothing);
    expect(find.text('Workout discarded'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(svc.draftSession?.id, 'ws_draft_1766300000000');
    expect(svc.draftStartedAt, started, reason: 'the elapsed time keeps counting from the real start');
    expect(find.text('Workout in progress'), findsOneWidget);
  });

  testWidgets('scrolling away and back never replays an entrance', (tester) async {
    tester.view.physicalSize = const Size(400, 520);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: WorkoutScreen()));
    await tester.pumpAndSettle();
    final pos = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    // The bottom of the page is far enough that the week section leaves the
    // viewport and its cache.
    expect(pos.maxScrollExtent, greaterThan(1000));

    pos.jumpTo(pos.maxScrollExtent);
    await tester.pump();
    pos.jumpTo(0);
    await tester.pump();
    expect(find.text('This week'), findsOneWidget);
    expect(_fadesAbove(tester, find.text('This week')), everyElement(1.0));
  });

  testWidgets('the entrance plays the first time the tab is seen, then never again', (tester) async {
    var visible = false;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        // The shell builds every tab at start with the inactive ones muted.
        return TickerMode(enabled: visible, child: const WorkoutScreen());
      }),
    ));
    await tester.pump(const Duration(seconds: 2));

    rebuild(() => visible = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_fadesAbove(tester, find.text('Train')).any((o) => o > 0 && o < 1), isTrue,
        reason: 'the tab was built hidden; its entrance must wait to be seen, then play');
    await tester.pumpAndSettle();
    expect(_fadesAbove(tester, find.text('Train')), everyElement(1.0));

    // Leaving and coming back does not replay it.
    rebuild(() => visible = false);
    await tester.pump();
    rebuild(() => visible = true);
    await tester.pump();
    expect(_fadesAbove(tester, find.text('Train')), everyElement(1.0));
  });

  testWidgets('once the title scrolls away a compact Train bar takes over, and it goes back to the top', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: WorkoutScreen()));
    await tester.pumpAndSettle();
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp(r'^Train, .*Back to top$')), findsNothing);

    final pos = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    pos.jumpTo(400);
    await tester.pump();
    final bar = find.bySemanticsLabel(RegExp(r'^Train, .*Back to top$'));
    expect(bar, findsOneWidget);

    await tester.tap(bar);
    await tester.pumpAndSettle();
    expect(pos.pixels, 0);
    expect(find.bySemanticsLabel(RegExp(r'^Train, .*Back to top$')), findsNothing);
    semantics.dispose();
  });

  testWidgets('the last workout opens its page with the date flying in, and back', (tester) async {
    final svc = WorkoutService.instance;
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    await tester.runAsync(() => svc.saveSession(WorkoutSession(
          id: 'ws_1766000000000',
          date: yesterday,
          splitDayName: 'Push',
          entries: [
            ExerciseEntry(exercise: _bench, sets: const [SetEntry(weight: 60, reps: 8)]),
          ],
          durationMinutes: 50,
        )));

    await tester.pumpWidget(const MaterialApp(home: WorkoutScreen()));
    await tester.pumpAndSettle();
    // The whole card opens the workout.
    final details = find.text('Last workout');
    await tester.scrollUntilVisible(details, 300, scrollable: find.byType(Scrollable).first);
    // Mid-screen: clear of the compact bar at the top and the screen's edge.
    Scrollable.ensureVisible(tester.element(details), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(find.byType(Hero), findsOneWidget, reason: 'one session hero on the tab');

    await tester.tap(details);
    // Through the flight frame by frame: the shuttle must lay out cleanly.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.byType(SessionDetailPage), findsOneWidget);
    // The page's header carries the same tag, so the date had somewhere to land.
    final landing = find.descendant(of: find.byType(SessionDetailPage), matching: find.byType(Hero));
    expect(landing, findsOneWidget);
    expect(tester.widget<Hero>(landing).tag, SessionHero.tagFor('ws_1766000000000'));

    await tester.pageBack();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.byType(SessionDetailPage), findsNothing);
    expect(find.text('Last workout'), findsOneWidget);
  });

  for (final (width, scale) in [(320.0, 1.0), (320.0, 2.0), (411.0, 1.5)]) {
    testWidgets('lays out at ${width.toInt()} px and ${scale}x text without overflow', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      final overflows = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (details) {
        final msg = details.exceptionAsString();
        if (msg.contains('overflowed')) overflows.add(msg);
        previous?.call(details);
      };
      addTearDown(() => FlutterError.onError = previous);

      await tester.runAsync(() => WorkoutService.instance.saveDraftSession(_draft()));
      await tester.pumpWidget(const MaterialApp(home: WorkoutScreen()));
      await tester.pumpAndSettle();
      final pos = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      // Walk the whole page so every section lays out at least once on screen.
      for (var y = 0.0; y < pos.maxScrollExtent; y += 300) {
        pos.jumpTo(y);
        await tester.pump();
      }
      expect(overflows, isEmpty);
    });
  }

  testWidgets('a hidden tab marks itself stale instead of recomputing, and catches up when shown', (tester) async {
    final svc = WorkoutService.instance;
    var visible = true;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return TickerMode(enabled: visible, child: const WorkoutScreen());
      }),
    ));
    await tester.pumpAndSettle();
    final before = WorkoutScreen.debugDashboardComputes;

    // Covered by the live session: every logged set notifies the service.
    rebuild(() => visible = false);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => svc.updateSleepAndHrv(sleepHours: 6.0 + i));
      await tester.pump();
    }
    expect(WorkoutScreen.debugDashboardComputes, before, reason: 'no dashboard work while nobody can see it');

    rebuild(() => visible = true);
    await tester.pump();
    expect(WorkoutScreen.debugDashboardComputes, before + 1, reason: 'one catch-up when the tab shows again');
    await tester.pumpAndSettle();
    expect(find.textContaining('8.0 h', skipOffstage: false), findsOneWidget,
        reason: 'the catch-up shows the latest data');
  });
}
