import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_session_screen.dart';
import 'package:kynetix/services/set_progression_trend.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/set_progression_badge.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  tearDown(() async {
    await WorkoutService.instance.clearDraftSession();
  });

  group('Set progression badge', () {
    Future<List<Text>> texts(WidgetTester tester, SetProgressionTrendResult trend) async {
      await tester.pumpWidget(MaterialApp(home: Center(child: SetProgressionBadge(trend: trend))));
      return tester.widgetList<Text>(find.byType(Text)).toList();
    }

    testWidgets('up is ink, never the protein colour, at 13 px in the number face', (tester) async {
      final up = SetProgressionTrend.evaluate(
        current: const SetEntry(weight: 62.5, reps: 8),
        previous: const SetEntry(weight: 60, reps: 8),
      )!;
      expect(up.direction, ProgressionDirection.up);
      for (final t in await texts(tester, up)) {
        expect(t.style!.color, isNot(KColor.protein));
        expect(t.style!.color, KColor.ink);
        expect(t.style!.fontSize, 13);
        expect(t.style!.fontFamily, KText.numSmall.fontFamily);
      }
      final box = tester.widget<Container>(find.byType(Container)).decoration as BoxDecoration;
      expect(box.borderRadius, KRadius.xs);
    });

    testWidgets('down wears the fat tint', (tester) async {
      final down = SetProgressionTrend.evaluate(
        current: const SetEntry(weight: 57.5, reps: 8),
        previous: const SetEntry(weight: 60, reps: 8),
      )!;
      for (final t in await texts(tester, down)) {
        expect(t.style!.color, KColor.fat);
      }
    });
  });

  testWidgets('skip reasons read in sentence case and are stored as before', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: WorkoutSessionScreen(
        splitDay: SplitDay(weekday: 3, name: 'Skip copy', exercises: const [
          Exercise(id: 'sk_press', name: 'Leg Press', muscleGroup: 'Quads', type: ExerciseType.cableMachine),
          Exercise(id: 'sk_curl', name: 'Leg Curl', muscleGroup: 'Hamstrings', type: ExerciseType.cableMachine),
        ]),
        date: DateTime.now(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Exercise actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip exercise'));
    await tester.pumpAndSettle();

    for (final title in ['Equipment Busy', 'Injury / Pain', 'Time Constraint', 'Intentional Deload']) {
      expect(find.text(title), findsNothing, reason: 'no Title Case in the sheet');
    }
    await tester.tap(find.text('Equipment busy'));
    await tester.pumpAndSettle();

    expect(find.text('Reason: Equipment busy'), findsOneWidget);
    final draft = WorkoutService.instance.draftSession!;
    expect(draft.entries.first.skipReason, 'Equipment Busy', reason: 'stored values are unchanged');
  });
}
