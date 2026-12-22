import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/ai_coach_screen.dart';
import 'package:kynetix/services/kyno_coaching_insight_service.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/user_session_coordinator.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_brand_intro.dart';
import 'package:kynetix/widgets/kyno_avatar.dart';
import 'package:kynetix/widgets/kyno_insight_copy.dart';
import 'package:kynetix/widgets/settling_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_render.dart';

// The Kyno tab before the first message: nothing is drawn through the words,
// Kyno is there and pays attention, and what it noticed is said plainly. Plus
// the way streamed words arrive.

const _lift = Exercise(
  id: 'overhead_tricep_extension',
  name: 'Overhead Tricep Extension',
  muscleGroup: 'Triceps',
  type: ExerciseType.dumbbell,
  defaultTargetSets: 3,
  defaultRepMin: 8,
  defaultRepMax: 12,
);

Future<void> _log(List<(int, double, int)> sessions) async {
  final now = DateTime.now();
  for (final (daysAgo, kg, reps) in sessions) {
    final d = now.subtract(Duration(days: daysAgo));
    await WorkoutService.instance.saveSession(WorkoutSession(
      id: 'session_$daysAgo',
      date: d,
      splitDayName: 'Push',
      durationMinutes: 45,
      entries: [
        ExerciseEntry(exercise: _lift, sets: [SetEntry(weight: kg, reps: reps, setType: SetType.normal)]),
      ],
    ));
  }
}

/// Kyno's own figure (not the small face that heads each reply).
final _kyno = find.byWidgetPredicate((w) => w is KynoAvatar && w.showBody);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserSessionCoordinator.instance.clearAllUserServices();
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Dhruv',
      age: 25,
      gender: 'Male',
      height: 175,
      weight: 70,
      workoutDaysMin: 4,
      workoutDaysMax: 5,
      goal: kMaintenance,
    );
  });
  tearDown(() async => UserSessionCoordinator.instance.clearAllUserServices());

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    double textScale = 1,
    List<({bool fromUser, String text})> thread = const [],
  }) async {
    await pumpReal(
      tester,
      AiCoachScreen(key: UniqueKey(), dateKey: '', embedded: true, debugThread: thread),
      size: size,
      textScale: textScale,
      settle: false,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('no drawing crosses the words at any text size', (tester) async {
    for (final size in [const Size(412, 915), const Size(360, 640)]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await show(tester, size: size, textScale: scale);
        expect(tester.takeException(), isNull, reason: '$size x$scale');
        expect(find.byType(KShearWordmark), findsNothing, reason: 'the watermark that struck the paragraph out');
        final kyno = tester.getRect(_kyno);
        for (final e in find.byType(Text).evaluate()) {
          final box = e.renderObject! as RenderBox;
          final words = box.localToGlobal(Offset.zero) & box.size;
          expect(words.deflate(1).overlaps(kyno), isFalse, reason: '"${(e.widget as Text).data}" at x$scale, $size');
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('one Kyno at a time: on the page first, in the header once you talk', (tester) async {
    await show(tester);
    expect(_kyno, findsOneWidget);
    expect(tester.widget<KynoAvatar>(_kyno).size, greaterThan(100));

    await show(tester, thread: const [
      (fromUser: true, text: 'How much protein is left?'),
      (fromUser: false, text: '48 g. Paneer and curd would do it.'),
    ]);
    expect(_kyno, findsOneWidget);
    expect(tester.widget<KynoAvatar>(_kyno).size, lessThan(50));

    // A new chat brings it back (and leaves this shared thread empty).
    await tester.tap(find.byTooltip('New chat'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(_kyno, findsOneWidget);
    expect(tester.widget<KynoAvatar>(_kyno).size, greaterThan(100));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('its eyes go to the box when you tap it and follow the cursor', (tester) async {
    await show(tester);
    expect(tester.widget<KynoAvatar>(_kyno).gaze, isNull);
    KynoAvatar kyno() => tester.widget<KynoAvatar>(_kyno);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.pump();
    expect(kyno().mood, KynoMood.listening);
    expect(kyno().gaze!.dy, greaterThan(0.5), reason: 'down, at the composer');
    final empty = kyno().gaze!.dx;
    expect(empty, lessThan(0), reason: 'the cursor starts at the left and Kyno stands on the right');

    await tester.enterText(find.byType(TextField), 'What should I eat tonight');
    await tester.pump();
    await tester.pump();
    expect(kyno().gaze!.dx, greaterThan(empty));

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();
    expect(kyno().gaze, isNull);
    expect(kyno().mood, isNot(KynoMood.listening));
    await tester.pumpWidget(const SizedBox());
  });

  group('what Kyno noticed', () {
    KynoCoachingInsight insight() => KynoCoachingInsightService.instance
        .evaluateInsightsForCurrentUser(ignoreCooldown: true)
        .firstWhere((i) => i.title.startsWith(_lift.name));

    test('a lift going up, in plain words and without naming it twice', () async {
      await _log([(8, 17.1, 10), (5, 18, 10), (1, 19.5, 10)]);
      final i = insight();
      expect(i.title, 'Overhead Tricep Extension is moving up');
      expect(plainInsightEvidence(title: i.title, evidence: i.evidence), 'Your estimated max went from 22.8 to 26 kg.');
      expect(i.evidence, startsWith('Overhead Tricep Extension: '), reason: 'the stored line is as it was');
    });

    test('a lift standing still', () async {
      await _log([(8, 20, 8), (5, 20, 8), (1, 20, 8)]);
      final i = insight();
      expect(i.title, 'Overhead Tricep Extension has stalled');
      expect(plainInsightEvidence(title: i.title, evidence: i.evidence),
          'Your last three sessions all topped out at 20 kg × 8.');
    });

    test('anything else keeps its words, with room before the unit', () {
      expect(
        plainInsightEvidence(title: 'Protein is running low', evidence: 'You averaged 60g against your 140g daily target.'),
        'You averaged 60 g against your 140 g daily target.',
      );
      expect(plainInsightEvidence(title: 'Time to get back in', evidence: 'Your last logged workout was 6 days ago.'),
          'Your last logged workout was 6 days ago.');
    });

    testWidgets('the card shows it', (tester) async {
      await tester.runAsync(() => _log([(8, 17.1, 10), (5, 18, 10), (1, 19.5, 10)]));
      await show(tester);
      expect(find.text('Overhead Tricep Extension is moving up'), findsOneWidget);
      expect(find.text('Your estimated max went from 22.8 to 26 kg.'), findsOneWidget);
      expect(find.textContaining('e1RM'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('words settling in', () {
    Future<ValueNotifier<String>> stream(WidgetTester tester, {bool reduced = false}) async {
      final text = ValueNotifier('You have 640 kcal left.');
      addTearDown(text.dispose);
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Align(
            alignment: Alignment.topLeft,
            child: ValueListenableBuilder(
              valueListenable: text,
              builder: (_, v, _) => SettlingText(child: Text(v)),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return text;
    }

    double newest(WidgetTester tester) => (tester.renderObject(
          find.descendant(of: find.byType(SettlingText), matching: find.byWidgetPredicate((w) => w is SingleChildRenderObjectWidget)).first,
        ) as dynamic).debugNewest as double;

    testWidgets('new words come up to full ink, then nothing runs', (tester) async {
      final text = await stream(tester);
      expect(newest(tester), 1);
      text.value += ' Two roti';
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(newest(tester), lessThan(0.5));
      expect(find.text('You have 640 kcal left. Two roti'), findsOneWidget, reason: 'the text itself is all there');
      await tester.pumpAndSettle();
      expect(newest(tester), 1);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a finished paragraph handed over does not replay the rest', (tester) async {
      final text = await stream(tester);
      text.value = 'left.';
      await tester.pump();
      expect(newest(tester), 1);
    });

    testWidgets('reduced motion: they are simply there', (tester) async {
      final text = await stream(tester, reduced: true);
      text.value += ' Two roti';
      await tester.pump();
      expect(newest(tester), 1);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}
