import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/widgets/exercise_media_widget.dart';
import 'package:kynetix/widgets/muscle_body_map.dart';

// A zoomable demo card is a Pressable that opens a route (not a dialog) where
// pinch-zoom moves the picture only.
void main() {
  setUpAll(() {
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
  });

  const bench = Exercise(
    id: 'bench_press',
    name: 'Bench Press',
    muscleGroup: 'Chest',
    type: ExerciseType.barbellCompound,
  );

  testWidgets('the card opens a zoom route; zoom wraps the picture, not the chrome', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: ExerciseMediaWidget(exercise: bench, height: 180)),
        ),
      ),
    );
    await tester.pump();

    // The card squashes under the finger and speaks as a button.
    final card = find.ancestor(
      of: find.byIcon(Icons.fullscreen_rounded),
      matching: find.byType(Pressable),
    );
    expect(card, findsOneWidget);
    expect(find.bySemanticsLabel('Expand exercise demonstration'), findsOneWidget);

    await tester.tap(card);
    await tester.pumpAndSettle();

    // A page route, not a Dialog.
    expect(find.byType(Dialog), findsNothing);
    expect(find.byTooltip('Close'), findsOneWidget);
    final viewer = find.byType(InteractiveViewer);
    expect(viewer, findsOneWidget);
    // The title and Close sit outside the zoomable area.
    expect(find.descendant(of: viewer, matching: find.text('Bench Press')), findsNothing);
    expect(find.descendant(of: viewer, matching: find.byTooltip('Close')), findsNothing);
    expect(find.text('Bench Press'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
