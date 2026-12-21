import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/exercise_library_service.dart';
import 'package:kynetix/services/user_exercise_preferences_service.dart';
import 'package:kynetix/widgets/exercise_picker_sheet.dart';
import 'package:kynetix/widgets/muscle_body_map.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The picker never moves rows under the thumb: a heart repaints in place
// (the order follows on the next open) and typing updates the rows in place
// instead of cross-fading a new list in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    MuscleBodyMap.setCachedGeometryForTesting({
      'front': {
        'viewBox': '0 0 100 100',
        'paths': {'chest': 'M 0 0 L 10 10 Z'}
      },
      'back': {
        'viewBox': '0 0 100 100',
        'paths': {'back': 'M 0 0 L 10 10 Z'}
      },
    });
    await ExerciseLibraryService.instance.initialize();
  });

  setUp(() {
    UserExercisePreferencesService.instance.seedForTesting(favorites: {}, history: {});
  });

  Widget picker({Key? key}) => MaterialApp(
        home: Scaffold(body: ExercisePickerSheet(key: key)),
      );

  Finder resultsList() => find.byWidgetPredicate(
        (w) => w is ListView && w.scrollDirection == Axis.vertical,
      );

  testWidgets('a heart repaints in place; the row moves on the next open', (tester) async {
    tester.view.physicalSize = const Size(411, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(picker(key: const ValueKey('first')));
    await tester.pumpAndSettle();

    // Nothing saved yet: one plain list, no section headers.
    expect(find.text('Favourites'), findsNothing);
    final firstRowName = tester
        .widgetList<Text>(find.descendant(of: resultsList(), matching: find.byType(Text)))
        .first
        .data!;
    final heart = find.byTooltip('Add to favourites').first;
    final before = tester.getTopLeft(find.text(firstRowName).first);

    await tester.tap(heart);
    await tester.pumpAndSettle();

    // The heart flipped, the list did not re-sort under the thumb.
    expect(find.byTooltip('Remove from favourites'), findsOneWidget);
    expect(find.text('Favourites'), findsNothing);
    expect(tester.getTopLeft(find.text(firstRowName).first), before);
    expect(
      UserExercisePreferencesService.instance.favorites,
      hasLength(1),
    );

    // Next open: it sits under Favourites.
    await tester.pumpWidget(picker(key: const ValueKey('second')));
    await tester.pumpAndSettle();
    expect(find.text('Favourites'), findsOneWidget);
    expect(find.byTooltip('Remove from favourites'), findsOneWidget);
  });

  testWidgets('typing updates the same list in place', (tester) async {
    await tester.pumpWidget(picker());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'squat');
    await tester.pumpAndSettle();
    final listElement = tester.element(resultsList());
    expect(find.textContaining('Squat'), findsWidgets);

    // A query with a different top hit: still the same list element (rows
    // update in place), not a new list faded in over the old one.
    await tester.enterText(find.byType(TextField), 'bench press');
    await tester.pumpAndSettle();
    expect(find.textContaining('Bench Press'), findsWidgets);
    expect(identical(tester.element(resultsList()), listElement), isTrue);
  });

  testWidgets('nothing under a filter offers to clear it, not a match ""', (tester) async {
    await tester.pumpWidget(picker());
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Chest ('));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'zzzznonexistent');
    await tester.pumpAndSettle();

    expect(find.text('Nothing matches "zzzznonexistent" with these filters'), findsOneWidget);
    expect(find.textContaining('match ""'), findsNothing);
    final clear = find.widgetWithText(KButton, 'Clear filters');
    expect(clear, findsOneWidget);

    await tester.ensureVisible(clear);
    await tester.pumpAndSettle();
    await tester.tap(clear);
    await tester.pumpAndSettle();

    // The filter is off; the query alone still finds nothing, so the way
    // forward is making your own.
    final chest = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Chest'));
    expect(chest.selected, isFalse);
    expect(find.text('No catalog exercises match "zzzznonexistent"'), findsOneWidget);
    expect(find.widgetWithText(KButton, 'Create a custom exercise'), findsOneWidget);
  });

  testWidgets('the create bar speaks and works for a screen reader', (tester) async {
    await tester.pumpWidget(picker());
    await tester.pumpAndSettle();
    expect(find.text('Create a custom exercise'), findsOneWidget);
    final node = tester.getSemantics(find.bySemanticsLabel('Create a custom exercise'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
  });

  testWidgets('chips drop their counts while a query is in', (tester) async {
    await tester.pumpWidget(picker());
    await tester.pumpAndSettle();
    expect(find.textContaining('All ('), findsWidgets);

    await tester.enterText(find.byType(TextField), 'row');
    await tester.pumpAndSettle();
    expect(find.textContaining('All ('), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'All'), findsNWidgets(2));
    expect(find.widgetWithText(ChoiceChip, 'Chest'), findsOneWidget);
  });
}
