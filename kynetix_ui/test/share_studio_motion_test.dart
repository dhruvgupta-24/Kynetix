import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/ui/k_text_morph.dart';
import 'package:kynetix/widgets/workout_share_card.dart';

// Share studio motion: a swipe never rebuilds the five canvases, the page
// dots are ink and follow the scroll, the format change eases the frame's
// aspect, and Share waits while a backdrop cross-fade runs.

final _data = WorkoutShareData.fromSession(
  WorkoutSession(
    id: 'ws_share_motion',
    date: DateTime(2026, 12, 21),
    splitDayName: 'Push',
    entries: [
      ExerciseEntry(
        exercise: const Exercise(id: 'bench', name: 'Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound),
        sets: const [SetEntry(weight: 80, reps: 8), SetEntry(weight: 80, reps: 6)],
      ),
    ],
    durationMinutes: 52,
  ),
  duration: const Duration(minutes: 52),
  prCount: 0,
);

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.75;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(onPressed: () => showWorkoutShareSheet(context, _data), child: const Text('open')),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

ShareCanvas _canvas(WidgetTester tester, ShareTemplate t) => tester
    .widgetList<ShareCanvas>(find.byType(ShareCanvas))
    .firstWhere((c) => c.template == t);

Iterable<Container> _dots(WidgetTester tester) => tester.widgetList<Container>(find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.constraints?.maxHeight == 6 &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).borderRadius == BorderRadius.circular(3),
    ));

KButton _shareButton(WidgetTester tester) => tester.widget<KButton>(find.widgetWithText(KButton, 'Share'));

void main() {
  testWidgets('a swipe morphs the label and leaves the canvases alone', (tester) async {
    await _open(tester);
    final poster = _canvas(tester, ShareTemplate.poster);
    expect(tester.widget<KTextMorph>(find.byType(KTextMorph)).text, 'Poster');

    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<KTextMorph>(find.byType(KTextMorph)).text, 'Receipt');
    // Same widget object: the sheet did not rebuild its canvases.
    expect(identical(_canvas(tester, ShareTemplate.poster), poster), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('page dots are ink, never ember, and the centred one is long', (tester) async {
    await _open(tester);
    final dots = _dots(tester).toList();
    expect(dots, hasLength(ShareTemplate.values.length));
    for (final d in dots) {
      expect((d.decoration as BoxDecoration).color, isNot(KColor.ember));
    }
    final long = dots.where((d) => d.constraints!.maxWidth == 18).toList();
    expect(long, hasLength(1));
    expect((long.single.decoration as BoxDecoration).color, KColor.ink);
  });

  testWidgets('format change eases the frame aspect', (tester) async {
    await _open(tester);
    double aspect() => tester.widget<AspectRatio>(find.byType(AspectRatio).first).aspectRatio;
    final story = kShareStorySize.width / kShareStorySize.height;
    final post = kShareCardSize.width / kShareCardSize.height;
    expect(aspect(), closeTo(story, 1e-9));
    await tester.tap(find.text('Post'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(aspect(), greaterThan(story));
    expect(aspect(), lessThan(post));
    await tester.pumpAndSettle();
    expect(aspect(), closeTo(post, 1e-9));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Share waits while the backdrop cross-fades', (tester) async {
    await _open(tester);
    expect(_shareButton(tester).onTap, isNotNull);
    final target = KColor.isDark ? 'Paper' : 'Graphite';
    await tester.tap(find.text(target));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_shareButton(tester).onTap, isNull, reason: 'mid-fade the card is two backdrops at once');
    await tester.pumpAndSettle();
    expect(_shareButton(tester).onTap, isNotNull);
    // Settled: one canvas per card again.
    expect(find.byKey(const ValueKey('from')), findsNothing);
  });
}
