import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_session_screen.dart';
import 'package:kynetix/config/app_theme.dart' show KButton;
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/k_success_check.dart';
import 'package:kynetix/widgets/k_ticking_text.dart';
import 'package:kynetix/config/app_theme.dart' show KColor, KMotion;
import 'package:kynetix/ui/k_rolling.dart';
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

  Future<void> pumpSession(
    WidgetTester tester,
    List<Exercise> exercises, {
    String name = 'Live fixes',
    Size size = const Size(1080, 2400),
  }) async {
    tester.view.physicalSize = size;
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

  group('Timed and cardio consoles', () {
    const plank = Exercise(
      id: 'live_plank',
      name: 'Plank',
      muscleGroup: 'Core',
      type: ExerciseType.bodyweight,
      defaultTargetSets: 1,
      executionMode: ExerciseExecutionMode.timed,
    );

    testWidgets('each +15s tap moves the hold and the logged set keeps it', (tester) async {
      await pumpSession(tester, const [plank], name: 'Hold steppers');
      expect(find.text('60 seconds'), findsOneWidget);

      for (var i = 0; i < 4; i++) {
        await tester.tap(find.text('+15s'));
        await tester.pump();
      }
      expect(find.text('120 seconds'), findsOneWidget, reason: 'four +15s taps add a minute, not 15 s once');

      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Finish workout'));
      await tester.pumpAndSettle();
      final set = WorkoutService.instance.lastSessionFor('Hold steppers')!.entries.single.sets.single;
      expect(set.durationSeconds, 120);
    });

    testWidgets('stopping the hold timer shows the time it measured', (tester) async {
      await pumpSession(tester, const [plank], name: 'Hold stopwatch');
      await tester.tap(find.text('Start timer'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 7));
      await tester.tap(find.byIcon(Icons.stop_circle_rounded));
      await tester.pump();
      expect(find.text('7 seconds'), findsOneWidget);
    });

    testWidgets('cardio steppers move the duration and distance', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpSession(tester, const [
        Exercise(
          id: 'live_run',
          name: 'Treadmill Run',
          muscleGroup: 'Cardio',
          type: ExerciseType.bodyweight,
          defaultTargetSets: 1,
          executionMode: ExerciseExecutionMode.cardio,
        ),
      ], name: 'Cardio steppers');
      expect(find.bySemanticsLabel(RegExp('15m 00s')), findsOneWidget);

      await tester.tap(find.text('+1m'));
      await tester.pump();
      await tester.tap(find.text('+1m'));
      await tester.pump();
      await tester.tap(find.text('+500m'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('17m 00s')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'2\.50 km')), findsOneWidget);
      semantics.dispose();
    });
  });

  group('Logging feedback never waits for storage', () {
    testWidgets('the haptic fires in the tap handler and the draft is written after the frame', (tester) async {
      final log = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') log.add('haptic');
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpSession(tester, const [
        Exercise(id: 'fb_press', name: 'Chest Press', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 3),
      ], name: 'Feedback first');
      log.clear();
      WorkoutService.debugWriteOverride = (key, json) async => log.add('write');

      await tester.tap(find.text('Log set 1'));
      expect(log, isNotEmpty, reason: 'the tap itself must be felt');
      expect(log.first, 'haptic', reason: 'the buzz comes before any storage write');

      await tester.pump();
      expect(log, containsAllInOrder(<String>['haptic', 'write']), reason: 'the draft still saves, right after the frame');
      expect(find.text('Skip'), findsOneWidget, reason: 'the rest is up in the same frame as the set');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    });
  });

  group('Saves', () {
    testWidgets('a dial change writes only the small recovery copy, not the workout store', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'dial_deck', name: 'Pec Deck', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 3),
      ], name: 'Dial saves');
      final writes = <String>[];
      WorkoutService.debugWriteOverride = (key, json) async => writes.add(key);

      await tester.tap(find.text('+2.5'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(writes, isEmpty, reason: 'no set, note or exercise changed, so the store is not rewritten');
      final prefs = await SharedPreferences.getInstance();
      final recovery = jsonDecode(prefs.getString(WorkoutService.instance.recoveryPrefKey)!) as Map<String, dynamic>;
      expect((recovery['weightSelections'] as Map).containsKey('dial_deck'), isTrue);
    });

    testWidgets('session notes still reach the draft', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'notes_deck', name: 'Pec Deck', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 3),
      ], name: 'Note saves');
      await tester.enterText(find.widgetWithText(TextField, 'Energy, niggles, rest, anything worth remembering'), 'Shoulder felt tight');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(WorkoutService.instance.draftSession?.notes, 'Shoulder felt tight');
    });
  });

  group('Journal rows', () {
    const deck = Exercise(id: 'jr_deck', name: 'Pec Deck', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 5);

    /// Journal row texts ("40 kg  ×  10 reps"), top to bottom.
    List<Finder> rows(WidgetTester tester) {
      final f = find.textContaining('  ×  ');
      final list = List.generate(f.evaluate().length, f.at);
      list.sort((a, b) => tester.getTopLeft(a).dy.compareTo(tester.getTopLeft(b).dy));
      return list;
    }

    /// True while the row holding [text] is fading in.
    bool entering(WidgetTester tester, Finder text) {
      final fades = find.ancestor(of: text, matching: find.byType(FadeTransition));
      return fades.evaluate().any((e) => (e.widget as FadeTransition).opacity.value < 1);
    }

    Future<void> logThree(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        if (i > 0) {
          await tester.tap(find.text('+2.5'));
          await tester.pump();
        }
        await tester.tap(find.text('Log set ${i + 1}'));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('Undo of a middle set brings its own row back, not the last one', (tester) async {
      await pumpSession(tester, const [deck], name: 'Journal undo', size: const Size(1080, 4800));
      await logThree(tester);
      final before = rows(tester).map((f) => (f.evaluate().single.widget as Text).data).toList();
      expect(before, hasLength(3));

      await tester.tap(find.byIcon(Icons.remove_circle_rounded).at(1));
      await tester.pumpAndSettle();
      expect(rows(tester), hasLength(2));

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final after = rows(tester);
      expect(after.map((f) => (f.evaluate().single.widget as Text).data).toList(), before,
          reason: 'the set goes back where it was');
      expect(entering(tester, after[1]), isTrue, reason: 'the restored middle row is the one that enters');
      expect(entering(tester, after[2]), isFalse, reason: 'the last row stays put');
      await tester.pumpAndSettle();
    });

    testWidgets('Undo does not replay the set-logged moment on the Log button', (tester) async {
      await pumpSession(tester, const [deck], name: 'Journal undo flash', size: const Size(1080, 4800));
      await logThree(tester);
      await tester.tap(find.byIcon(Icons.remove_circle_rounded).at(0));
      await tester.pumpAndSettle();
      expect(find.byType(KSuccessCheck), findsNothing);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(KSuccessCheck), findsNothing, reason: 'putting a set back is not logging one');
      await tester.pumpAndSettle();
    });
  });

  group('Touch targets and finger-down feedback', () {
    const fly = Exercise(id: 'tt_fly', name: 'Cable Fly', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 4);

    testWidgets('the live score and the last-time chip are 48dp tall', (tester) async {
      await tester.runAsync(() => WorkoutService.instance.saveSession(WorkoutSession(
            id: 'tt_last',
            date: DateTime.now().subtract(const Duration(days: 3)),
            splitDayName: 'Targets',
            entries: [
              ExerciseEntry(exercise: fly, sets: const [SetEntry(weight: 15, reps: 12), SetEntry(weight: 15, reps: 10)]),
            ],
          )));
      addTearDown(() => tester.runAsync(() => WorkoutService.instance.deleteSession('tt_last')));
      await pumpSession(tester, const [fly], name: 'Targets');

      expect(tester.getSize(find.byKey(const Key('workout_live_score'))).height, greaterThanOrEqualTo(48));
      expect(find.byKey(const Key('ghost_previous_set')), findsOneWidget);
      expect(tester.getSize(find.byKey(const Key('ghost_previous_set'))).height, greaterThanOrEqualTo(48));
      final kyno = find.byKey(const Key('ghost_kyno_target'));
      if (kyno.evaluate().isNotEmpty) {
        expect(tester.getSize(kyno).height, greaterThanOrEqualTo(48));
      }
    });

    testWidgets('remove-set buttons press on finger-down and work for screen readers', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpSession(tester, const [fly], name: 'Press feedback', size: const Size(1080, 4800));
      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();

      final remove = find.byIcon(Icons.remove_circle_rounded);
      final gesture = await tester.startGesture(tester.getCenter(remove));
      // Past the tap-down deadline, then one frame into the squash.
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump(const Duration(milliseconds: 60));
      final pressed = find
          .ancestor(of: remove, matching: find.byType(ScaleTransition))
          .evaluate()
          .any((e) => (e.widget as ScaleTransition).scale.value < 1);
      expect(pressed, isTrue, reason: 'the button squashes the frame the finger lands');
      await gesture.cancel();
      await tester.pumpAndSettle();

      final node = tester.getSemantics(find.bySemanticsLabel('Remove set 1'));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue,
          reason: 'TalkBack must be able to activate it');
      semantics.dispose();
    });
  });

  group('The set-logged moment lives in the thumb', () {
    testWidgets('the Log button says the set is logged, then offers the next one; no floating pill', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpSession(tester, const [
        Exercise(id: 'cm_row', name: 'Cable Row', muscleGroup: 'Back', type: ExerciseType.cableMachine, defaultTargetSets: 4),
      ], name: 'Commit moment');

      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      // The letters have rolled in (about 480 ms) and the 720 ms hold is on.
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Set 1 logged'), findsOneWidget);
      expect(find.bySemanticsLabel('Set 1 logged'), findsOneWidget, reason: 'the button label is a live region');
      expect(find.textContaining('Breathe'), findsNothing, reason: 'no second, floating confirmation');

      await tester.pumpAndSettle();
      expect(find.text('Log set 2'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('Rest over', () {
    const press = Exercise(id: 'ro_press', name: 'Shoulder Press', muscleGroup: 'Shoulders', type: ExerciseType.cableMachine, defaultTargetSets: 4);

    List<String> recordPlatform(WidgetTester tester) {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate' || call.method == 'SystemSound.play') {
          calls.add('${call.method}:${call.arguments}');
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      return calls;
    }

    void lifecycle(WidgetTester tester, List<AppLifecycleState> states) {
      for (final s in states) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
    }

    testWidgets('back from a frozen app with no rest left: the rest ends quietly', (tester) async {
      final calls = recordPlatform(tester);
      var now = DateTime(2026, 12, 21, 10);
      WorkoutSessionScreen.debugClock = () => now;
      addTearDown(() => WorkoutSessionScreen.debugClock = DateTime.now);
      await pumpSession(tester, const [press], name: 'Frozen rest');

      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      expect(find.text('Skip'), findsOneWidget);
      calls.clear();

      lifecycle(tester, const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      now = now.add(const Duration(minutes: 5));
      lifecycle(tester, const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await tester.pump();
      expect(find.text('Skip'), findsNothing, reason: 'nothing is left, so no 1 s countdown restarts');

      await tester.pump(const Duration(seconds: 4));
      expect(calls.where((c) => c.contains('heavyImpact')), isEmpty,
          reason: 'the alarm already rang in the pocket; no second buzz');
      await tester.pumpAndSettle();
      // Resuming wakes Supabase's token refresh timer; this test owns none.
      Supabase.instance.client.auth.stopAutoRefresh();
    });

    testWidgets('rest over in the app buzzes without the silent alert sound', (tester) async {
      final calls = recordPlatform(tester);
      await pumpSession(tester, const [press], name: 'Rest over cue');
      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      calls.clear();

      await tester.pump(const Duration(minutes: 6));
      await tester.pump(const Duration(seconds: 4));
      expect(calls.where((c) => c.contains('heavyImpact')), isNotEmpty, reason: 'rest over is felt');
      expect(calls.where((c) => c.contains('SystemSoundType.alert')), isEmpty,
          reason: 'the alert sound does nothing on Android or iOS');
      await tester.pumpAndSettle();
    });
  });

  group('Finish screen', () {
    testWidgets('one tap shows the whole receipt at once; Done and Share are KButtons', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'fs_curl', name: 'Cable Curl', muscleGroup: 'Biceps', type: ExerciseType.cableMachine, defaultTargetSets: 1),
      ], name: 'Finish receipt');
      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Finish workout'));
      await tester.pump();
      // The summary has faded over the session; its intro is still running.
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Saved to your log'));
      await tester.pump();
      final fades = find.ancestor(of: find.text('The work'), matching: find.byType(FadeTransition));
      expect(fades, findsWidgets);
      for (final e in fades.evaluate()) {
        expect((e.widget as FadeTransition).opacity.value, 1.0, reason: 'a tap jumps the receipt to its end state');
      }

      expect(find.widgetWithText(KButton, 'Done'), findsOneWidget);
      expect(find.byKey(const Key('share_workout_button')), findsOneWidget);
      expect(tester.widget(find.byKey(const Key('share_workout_button'))), isA<KButton>());
      await tester.pumpAndSettle();
    });
  });

  group('Rest bar', () {
    const row = Exercise(id: 'rb_row', name: 'Machine Row', muscleGroup: 'Back', type: ExerciseType.cableMachine, defaultTargetSets: 4);

    KTickingText restDigits(WidgetTester tester) => tester
        .widgetList<KTickingText>(find.byType(KTickingText))
        .firstWhere((t) => (t.semanticsLabel ?? '').startsWith('Rest time remaining'));

    testWidgets('grows in, turns the accent for the last 3 s, then says the real next set', (tester) async {
      await pumpSession(tester, const [row], name: 'Rest bar moment');
      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Mid-entrance: the bar is growing in, not popped in whole.
      final sizes = find.ancestor(of: find.text('Skip'), matching: find.byType(SizeTransition));
      expect(sizes.evaluate().any((e) => (e.widget as SizeTransition).sizeFactor.value < 1), isTrue);
      await tester.pumpAndSettle();
      expect(restDigits(tester).style.color, KColor.textPrimary);

      // Count down to the last three seconds.
      for (var i = 0; i < 400 && restDigits(tester).text != '00:03'; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(restDigits(tester).text, '00:03');
      expect(restDigits(tester).style.color, KColor.ember, reason: 'the last three seconds wear the accent');

      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.textContaining(RegExp(r'^Go: set 2, .+ × \d+$')), findsOneWidget);
      expect(find.text('Skip'), findsNothing, reason: 'nothing to adjust once the rest is over');

      await tester.tap(find.textContaining('Go: set 2'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Go: set'), findsNothing, reason: 'a tap clears the Go line');
    });

    testWidgets('the Go line folds away by itself after a moment', (tester) async {
      await pumpSession(tester, const [row], name: 'Rest bar hold');
      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 400 && restDigits(tester).text != '00:01'; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.textContaining('Go: set 2'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.textContaining('Go: set'), findsNothing);
    });

    testWidgets('with the keyboard up the dock folds to a small rest pill', (tester) async {
      await pumpSession(tester, const [row], name: 'Rest keyboard');
      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();
      expect(find.text('Log set 2'), findsOneWidget);

      tester.view.viewInsets = const FakeViewPadding(bottom: 700);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      expect(find.text('Log set 2'), findsNothing, reason: 'the dock gives the keyboard room');
      expect(find.text('Skip'), findsNothing);
      expect(restDigits(tester).text, isNot('00:00'), reason: 'the rest countdown stays on screen');

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text('Log set 2'), findsOneWidget);
    });
  });

  group('Dial and readout', () {
    const deck = Exercise(id: 'dr_deck', name: 'Pec Deck', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 4);

    /// The hero readout's rolling numbers (weight, reps), in tree order.
    List<KRollingNumber> heroNumbers(WidgetTester tester) => tester
        .widgetList<KRollingNumber>(find.byType(KRollingNumber))
        .where((n) => (n.style.fontSize ?? 0) >= 30)
        .toList();

    testWidgets('a dragged wheel moves the readout at once; a stepper tap rolls it', (tester) async {
      await pumpSession(tester, const [deck], name: 'Readout timing');
      final wheel = find.byType(ListWheelScrollView).first;
      final gesture = await tester.startGesture(tester.getCenter(wheel));
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump();
      // Plain digits while the wheel is driven: nothing rolls behind it.
      expect(heroNumbers(tester), isEmpty, reason: 'the readout keeps up with the wheel');
      await gesture.up();
      await tester.pumpAndSettle();

      await tester.tap(find.text('+5').first);
      await tester.pump();
      expect(heroNumbers(tester).first.duration, KMotion.quick);
      await tester.pumpAndSettle();
    });

    testWidgets('a fast fling does not rattle: ticks are spaced and far fewer than detents', (tester) async {
      final semantics = tester.ensureSemantics();
      final tickTimes = <int>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          tickTimes.add(tester.binding.clock.now().microsecondsSinceEpoch ~/ 1000);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpSession(tester, const [deck], name: 'Wheel ticks');
      double weight() => double.parse(RegExp(r'([\d.]+) kilograms')
          .firstMatch(tester.getSemantics(find.bySemanticsLabel(RegExp(r'^Next set: '))).label)!
          .group(1)!);
      final before = weight();
      tickTimes.clear();

      await tester.fling(find.byType(ListWheelScrollView).first, const Offset(0, -400), 4000);
      // Real frames are ~16 ms apart.
      for (var i = 0; i < 150; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      final detents = ((weight() - before).abs() / 0.5).round();
      expect(detents, greaterThanOrEqualTo(20), reason: 'the fling crossed plenty of detents');
      expect(tickTimes, isNotEmpty);
      expect(tickTimes.length, lessThan(detents ~/ 2), reason: 'one tick per 0.5 kg detent is a rattle');
      for (var i = 1; i < tickTimes.length; i++) {
        expect(tickTimes[i] - tickTimes[i - 1], greaterThanOrEqualTo(50), reason: 'ticks are at least 50 ms apart');
      }
      semantics.dispose();
    });

    testWidgets('the readout holds still as the weight crosses 100 kg', (tester) async {
      await pumpSession(tester, const [deck], name: 'Readout slots');
      // The readout's units (18 px), not the header's "kg" meta.
      final kg = find.byWidgetPredicate((w) => w is Text && w.data == ' kg' && w.style?.fontSize == 18);
      final reps = find.byWidgetPredicate((w) => w is Text && w.data == ' reps' && w.style?.fontSize == 18);
      expect(kg, findsOneWidget);
      // Walk the weight up past 100 with the +5 stepper.
      Rect? kgAt, repsAt;
      for (var i = 0; i < 14; i++) {
        await tester.tap(find.text('+5').first);
        await tester.pumpAndSettle();
        final k = tester.getRect(kg.first), r = tester.getRect(reps.first);
        if (kgAt != null) {
          expect(k, kgAt, reason: 'the unit never shifts as digits are added');
          expect(r, repsAt);
        }
        kgAt = k;
        repsAt = r;
      }
      expect(find.ancestor(of: kg.first, matching: find.byType(FittedBox)), findsNothing, reason: 'nothing shrinks to fit');
    });

    testWidgets('large text stacks the readout on two lines without shrinking or overflow', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpSession(tester, const [deck], name: 'Readout large text', size: const Size(720, 2400));
      expect(tester.takeException(), isNull);
      final kg = find.byWidgetPredicate((w) => w is Text && w.data == ' kg' && w.style?.fontSize == 18);
      final reps = find.byWidgetPredicate((w) => w is Text && w.data == ' reps' && w.style?.fontSize == 18);
      final kgTop = tester.getTopLeft(kg).dy;
      final repsTop = tester.getTopLeft(reps).dy;
      expect(repsTop, greaterThan(kgTop + 10), reason: 'weight on one line, reps on the next');
      expect(find.ancestor(of: kg, matching: find.byType(FittedBox)), findsNothing);
    });
  });

  group('Removing an exercise', () {
    testWidgets('lives in the exercise menu, not beside Log set, and Undo brings it back whole', (tester) async {
      await pumpSession(tester, const [
        Exercise(id: 'rm_press', name: 'Incline Press', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 4),
        Exercise(id: 'rm_fly', name: 'Cable Fly', muscleGroup: 'Chest', type: ExerciseType.cableMachine, defaultTargetSets: 4),
      ], name: 'Soft remove');
      expect(find.byIcon(Icons.delete_outline_rounded), findsNothing, reason: 'no destructive button beside the thumb');

      await tester.tap(find.text('Log set 1'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Exercise actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from today'));
      await tester.pumpAndSettle();
      expect(find.text('Exercise 1 of 1'), findsOneWidget);
      expect(find.text('Incline Press'), findsNothing);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Exercise 1 of 2'), findsOneWidget, reason: 'back at its own place');
      expect(find.text('Log set 2'), findsOneWidget, reason: 'with the set it had');
    });
  });

  group('Smaller things', () {
    const lat = Exercise(id: 'sm_lat', name: 'Lat Pulldown', muscleGroup: 'Back', type: ExerciseType.cableMachine, defaultTargetSets: 2);

    testWidgets('the progress bar glides to its new value instead of jumping', (tester) async {
      await pumpSession(tester, const [lat], name: 'Progress glide');
      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final mid = tester.widget<LinearProgressIndicator>(find.byKey(const Key('workout_progress_bar'))).value!;
      expect(mid, greaterThan(0));
      expect(mid, lessThan(0.5), reason: 'still on its way to 50%');
      await tester.pumpAndSettle();
      expect(tester.widget<LinearProgressIndicator>(find.byKey(const Key('workout_progress_bar'))).value, 0.5);
    });

    testWidgets('a tap dismisses the record strip', (tester) async {
      await tester.runAsync(() => WorkoutService.instance.saveSession(WorkoutSession(
            id: 'sm_pr_last',
            date: DateTime.now().subtract(const Duration(days: 4)),
            splitDayName: 'Record strip',
            entries: [
              ExerciseEntry(exercise: lat, sets: const [SetEntry(weight: 20, reps: 5)]),
            ],
          )));
      addTearDown(() => tester.runAsync(() => WorkoutService.instance.deleteSession('sm_pr_last')));
      await pumpSession(tester, const [lat], name: 'Record strip');
      // Load well past last time's 20 kg x 5.
      for (var i = 0; i < 12; i++) {
        await tester.tap(find.text('+5').first);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('Log set 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('New personal record'), findsOneWidget);

      await tester.tap(find.text('New personal record'));
      await tester.pumpAndSettle();
      expect(find.text('New personal record'), findsNothing);
    });

    testWidgets('a scroll that comes to rest is remembered for recovery', (tester) async {
      await pumpSession(tester, const [lat], name: 'Scroll memory');
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final prefs = await SharedPreferences.getInstance();
      final recovery = jsonDecode(prefs.getString(WorkoutService.instance.recoveryPrefKey)!) as Map<String, dynamic>;
      expect((recovery['scrollOffsets'] as Map)['sm_lat'] as num, greaterThan(100));
    });
  });
}
