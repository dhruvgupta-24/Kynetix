import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/workout_setup_screen.dart';
import 'package:kynetix/services/workout_service.dart';

// Setup screen behaviour from the Train polish round: system back walks the
// questionnaire backwards instead of leaving it, the seven days share one
// sliding ink thumb with one selected day for screen readers, the choice
// tiles answer a screen reader's tap, and removing an exercise offers Undo.

Future<void> _openSetup(WidgetTester tester, {bool editMode = false}) async {
  tester.view.physicalSize = const Size(411, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => WorkoutSetupScreen(editMode: editMode)),
            ),
            child: const Text('open setup'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open setup'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('system back on a later step goes to the step before, then out', (tester) async {
    await _openSetup(tester);
    expect(find.text('Experience level'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('How many days?'), findsOneWidget);
    expect(find.text('Experience level'), findsNothing);

    // Android back: the setup stays open and shows step 1 again.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(WorkoutSetupScreen), findsOneWidget);
    expect(find.text('Experience level'), findsOneWidget);
    expect(find.text('How many days?'), findsNothing);

    // On the first step back leaves setup.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(WorkoutSetupScreen), findsNothing);
    expect(find.text('open setup'), findsOneWidget);
  });

  testWidgets('edit mode closes on back from the customize step', (tester) async {
    await _openSetup(tester, editMode: true);
    expect(find.text('Edit training split'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(WorkoutSetupScreen), findsNothing);
  });

  testWidgets('weekday tabs: one selected day, a tap moves it, screen readers can tap', (tester) async {
    final semantics = tester.ensureSemantics();
    await _openSetup(tester, editMode: true);
    final split = WorkoutService.instance.split;
    String label(int wd, String short) =>
        '$short, ${(split.dayFor(wd)?.isRestDay ?? true) ? 'rest day' : 'training day'}';

    final mon = find.bySemanticsLabel(label(1, 'Mon'));
    final tue = find.bySemanticsLabel(label(2, 'Tue'));
    expect(tester.getSemantics(mon), isSemantics(isButton: true, isSelected: true, hasTapAction: true));
    expect(tester.getSemantics(tue), isSemantics(isButton: true, isSelected: false, hasTapAction: true));

    await tester.tap(find.text('Tue'));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(mon), isSemantics(isSelected: false));
    expect(tester.getSemantics(tue), isSemantics(isSelected: true));
    // Every day keeps a 48dp target.
    expect(tester.getSize(find.text('Tue')).height, lessThan(48));
    expect(tester.getRect(tue).height, greaterThanOrEqualTo(48));
    semantics.dispose();
  });

  testWidgets('choice tiles keep a tap action for screen readers', (tester) async {
    final semantics = tester.ensureSemantics();
    await _openSetup(tester);
    final tile = find.bySemanticsLabel(RegExp(r'^Beginner\.'));
    expect(tile, findsOneWidget);
    expect(tester.getSemantics(tile), isSemantics(isButton: true, hasTapAction: true));
    semantics.dispose();
  });

  testWidgets('removing an exercise offers Undo that puts it back in place', (tester) async {
    await _openSetup(tester, editMode: true);
    // Monday is a training day in the default split, with its exercises.
    final removeButtons = find.byWidgetPredicate(
      (w) => w is IconButton && (w.tooltip ?? '').startsWith('Remove '),
    );
    expect(removeButtons, findsWidgets);
    final first = tester.widget<IconButton>(removeButtons.first);
    final name = first.tooltip!.substring('Remove '.length);
    final before = find.byWidgetPredicate(
      (w) => w is IconButton && (w.tooltip ?? '').startsWith('Remove '),
    ).evaluate().length;

    await tester.tap(removeButtons.first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove $name'), findsNothing);
    expect(find.text('Removed $name'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove $name'), findsOneWidget);
    final after = find.byWidgetPredicate(
      (w) => w is IconButton && (w.tooltip ?? '').startsWith('Remove '),
    ).evaluate().length;
    expect(after, before);
    // Back at the top of the list, where it was.
    expect(tester.widget<IconButton>(removeButtons.first).tooltip, 'Remove $name');
  });
}
