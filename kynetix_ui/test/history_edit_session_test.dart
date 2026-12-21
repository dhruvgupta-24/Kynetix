import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_history_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Editing a past session: what the rows show is what gets saved, a session
// without a duration keeps none, and a failed save is said once, with a way
// to try again, instead of a spinner that never stops.

const _bench = Exercise(
  id: 'bench',
  name: 'Bench Press',
  muscleGroup: 'Chest',
  type: ExerciseType.barbellCompound,
);

WorkoutSession _session({int? minutes = 50}) => WorkoutSession(
      id: 'ws_edit_1',
      date: DateTime(2026, 12, 14, 18),
      splitDayName: 'Push',
      entries: [
        ExerciseEntry(exercise: _bench, sets: const [
          SetEntry(weight: 60, reps: 10),
          SetEntry(weight: 70, reps: 8),
          SetEntry(weight: 80, reps: 6),
        ]),
      ],
      durationMinutes: minutes,
    );

/// Every text field's text, in screen order: duration, notes, then each set
/// row's kg and reps.
List<String> _fieldTexts(WidgetTester tester) => tester
    .widgetList<EditableText>(find.byType(EditableText))
    .map((e) => e.controller.text)
    .toList();

Future<void> _openEditor(WidgetTester tester, WorkoutSession session) async {
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: SessionDetailPage(session: session, service: WorkoutService.instance),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
  expect(find.text('Edit session'), findsOneWidget);
}

Future<void> _closeToasts(WidgetTester tester) async {
  KToaster.hide();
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

  tearDown(() => WorkoutService.debugWriteOverride = null);

  testWidgets('removing a middle set: the rows show the sets that are left, and that is what is saved', (tester) async {
    await _openEditor(tester, _session());
    final before = _fieldTexts(tester);
    // duration, notes, then 3 x (kg, reps)
    expect(before, hasLength(2 + 6));
    expect(double.parse(before[2]), 60);
    expect(double.parse(before[4]), 70);
    expect(double.parse(before[6]), 80);

    await tester.tap(find.byTooltip('Remove set 2'));
    await tester.pumpAndSettle();

    final after = _fieldTexts(tester);
    expect(after, hasLength(2 + 4));
    final shown = [
      (double.parse(after[2]), int.parse(after[3])),
      (double.parse(after[4]), int.parse(after[5])),
    ];
    expect(shown, [(60.0, 10), (80.0, 6)], reason: 'the second row must show the third set, not the removed one');

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    final saved = WorkoutService.instance.sessions.singleWhere((s) => s.id == 'ws_edit_1');
    expect(saved.entries.single.sets.map((s) => (s.weight, s.reps)).toList(), shown);
    await _closeToasts(tester);
  });

  testWidgets('a session with no duration keeps none: the field is empty and saves null', (tester) async {
    await _openEditor(tester, _session(minutes: null));
    expect(_fieldTexts(tester).first, isEmpty, reason: 'no made-up 45 minutes');

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    final saved = WorkoutService.instance.sessions.singleWhere((s) => s.id == 'ws_edit_1');
    expect(saved.durationMinutes, isNull);
    await _closeToasts(tester);
  });

  testWidgets('a failed save is said once with Try again, the spinner stops, and a retry saves once', (tester) async {
    var writes = 0;
    var fail = true;
    WorkoutService.debugWriteOverride = (key, json) async {
      writes++;
      if (fail) throw StateError('disk full');
    };
    await _openEditor(tester, _session());

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(writes, 1, reason: 'one save attempt per tap');
    expect(find.text('Edit session'), findsOneWidget, reason: 'the editor stays open with the edits');
    expect(find.text('Try again'), findsOneWidget);
    final button = tester.widget<KButton>(find.widgetWithText(KButton, 'Save changes'));
    expect(button.loading, isFalse, reason: 'the spinner must not stick after a failure');

    var notified = 0;
    void count() => notified++;
    WorkoutService.instance.addListener(count);
    addTearDown(() => WorkoutService.instance.removeListener(count));

    fail = false;
    writes = 0;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('Edit session'), findsNothing, reason: 'a good save closes the editor');
    expect(writes, 1, reason: 'the detail page must not save the session a second time');
    expect(notified, 1);
    expect(find.text('Changes saved.'), findsOneWidget);
    await _closeToasts(tester);
  });

  group('Deleting a workout', () {
    testWidgets('one tap deletes it and closes the page; Undo brings back the same session', (tester) async {
      final svc = WorkoutService.instance;
      await svc.saveSession(_session());
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('History list'))));
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => SessionDetailPage(session: _session(), service: svc)));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Delete workout'));
      await tester.pumpAndSettle();
      expect(find.text('History list'), findsOneWidget, reason: 'the page closes');
      expect(svc.sessions.map((s) => s.id), isNot(contains('ws_edit_1')));
      expect(svc.isSessionDeleted('ws_edit_1'), isTrue, reason: 'a tombstone keeps sync from bringing it back');
      expect(find.text('Workout deleted'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(svc.isSessionDeleted('ws_edit_1'), isFalse);
      final back = svc.sessions.singleWhere((s) => s.id == 'ws_edit_1');
      expect(back.entries.single.sets.map((x) => '${x.weight}x${x.reps}'), ['60.0x10', '70.0x8', '80.0x6']);
      expect(back.durationMinutes, 50);
      await _closeToasts(tester);
    });
  });
}
