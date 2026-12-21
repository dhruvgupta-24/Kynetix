import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/ai_coach_screen.dart';
import 'package:kynetix/screens/onboarding/plan_builder_moment.dart';
import 'package:kynetix/screens/onboarding/welcome_moment.dart';
import 'package:kynetix/screens/onboarding_screen.dart';
import 'package:kynetix/screens/profile_screen.dart';
import 'package:kynetix/services/kyno_progression_engine.dart';
import 'package:kynetix/services/kyno_report_service.dart';
import 'package:kynetix/services/nutrition_target_engine.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/widgets/birthday_field.dart';
import 'package:kynetix/widgets/chatgpt_sign_in_button.dart';
import 'package:kynetix/widgets/exercise_media_widget.dart';
import 'package:kynetix/widgets/feedback_sheet.dart';
import 'package:kynetix/widgets/kyno_stage_slot.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Custom controls wrap their tap handler in Semantics(button: true,
// excludeSemantics: true). excludeSemantics drops the handler's own tap
// action, so unless the Semantics node carries onTap, TalkBack finds the
// control but a double tap does nothing. Each test here finds the node a
// control sits in, checks it is a button with a tap action, performs that
// action the way TalkBack does, and checks the control reacted.

/// The node TalkBack reads for [target]: a button it can activate.
SemanticsNode _button(WidgetTester tester, Finder target) {
  final node = tester.getSemantics(target);
  expect(node, isSemantics(isButton: true, hasTapAction: true), reason: '$target');
  return node;
}

/// A TalkBack double tap on [node].
void _activate(SemanticsNode node) => node.owner!.performAction(node.id, SemanticsAction.tap);

/// A real 1x1 PNG.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

const _profile = UserProfile(
  name: 'Arjun',
  age: 25,
  gender: 'Male',
  height: 175.0,
  weight: 70.0,
  workoutDaysMin: 4,
  workoutDaysMax: 5,
  goal: kMaintenance,
  carryForwardEnabled: true,
);

const _plan = WeeklyTargetPlan(
  maintenanceCalories: 2540,
  avgDailyCalories: 2740,
  avgDailyProtein: 130,
  trainingDayCalories: 2820,
  restDayCalories: 2620,
  trainingDayProtein: 137,
  restDayProtein: 122,
  healthConnectActive: false,
  fiberTargetG: 38,
);

const _inputs = PlanBuildInputs(
  plan: _plan,
  heightCm: 175,
  weightKg: 72,
  age: 24,
  trainingDaysLabel: '4 to 5 days',
  goal: kLeanBulk,
  teen: false,
  portionAnchor: PortionAnchor.carbAnchored,
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });

  testWidgets('birthday field: TalkBack opens the picker, and a locked one offers no tap', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BirthdayField(value: null, onChanged: (_) {})),
    ));
    _activate(_button(tester, find.text('Pick your birthday')));
    await tester.pumpAndSettle();
    expect(find.text("That's the one"), findsOneWidget, reason: 'the date picker opened');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BirthdayField(value: DateTime(2000, 1, 1), enabled: false, onChanged: (_) {})),
    ));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('1 Jan 2000')), isSemantics(isButton: true, hasTapAction: false));
    semantics.dispose();
  });

  testWidgets('Continue with ChatGPT: TalkBack taps it, and not while it loads', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: ContinueWithChatGptButton(onTap: () => taps++))),
    ));
    _activate(_button(tester, find.text('Continue with ChatGPT')));
    await tester.pump();
    expect(taps, 1);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: ContinueWithChatGptButton(onTap: () => taps++, loading: true))),
    ));
    await tester.pump();
    expect(tester.getSemantics(find.text('Continue with ChatGPT')), isSemantics(isButton: true, hasTapAction: false));
    semantics.dispose();
  });

  testWidgets('feedback sheet: add and remove a photo from TalkBack; remove is a 48dp target', (tester) async {
    final semantics = tester.ensureSemantics();
    var picks = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: FeedbackSheet(
            pickPhotos: (context, limit) async {
              picks++;
              return [_png];
            },
            send: ({required kind, required message, replyTo, photos = const []}) async {},
          ),
        ),
      ),
    ));
    _activate(_button(tester, find.text('Add a screenshot or photo')));
    await tester.pumpAndSettle();
    expect(picks, 1);
    expect(find.byType(Image), findsOneWidget);

    final remove = _button(tester, find.byIcon(Icons.close_rounded));
    expect(remove.rect.size, const Size(48, 48));
    _activate(remove);
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    semantics.dispose();
  });

  testWidgets('Kyno stage: Why?, Close and Demo are TalkBack buttons', (tester) async {
    final semantics = tester.ensureSemantics();
    ExerciseMediaWidget.disableNetworkForTesting = true;
    addTearDown(() => ExerciseMediaWidget.disableNetworkForTesting = false);
    var demos = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: KynoStageSlot(
          exercise: const Exercise(
            id: 'bench_press',
            name: 'Barbell Bench Press',
            muscleGroup: 'Chest',
            type: ExerciseType.barbellCompound,
            defaultTargetSets: 3,
          ),
          advice: KynoProgressionAdvice(
            action: '+2.5 kg next session',
            summary: 'Solid ceiling hit. Advance load safely.',
            evidence: const ['Completed 3/3 target working sets at 80.0 kg for 8 reps'],
            todayTarget: '82.5 kg × 8 reps',
            nextMilestone: 'Establish 82.5 kg across 3 working sets',
            confidence: 'High Confidence',
            spark1RmTrend: const [97.5, 100.0, 102.5],
            styleLabel: 'Double Progression',
          ),
          playbackController: ExerciseDemoPlaybackController(targetLoops: 2)..completeLoops(),
          onDemoTapped: () => demos++,
        ),
      ),
    ));
    await tester.pump();

    _activate(_button(tester, find.text('Why?')));
    await tester.pump();
    expect(find.text('Evidence and next milestone'), findsOneWidget);

    _activate(_button(tester, find.text('Close')));
    await tester.pump();
    expect(find.text('Why?'), findsOneWidget);

    _activate(_button(tester, find.text('Demo')));
    await tester.pump();
    expect(demos, 1);
    await tester.pump(const Duration(seconds: 1));
    semantics.dispose();
  });

  testWidgets('plan sheet: "double tap to skip" skips, Skip is 48dp, settled lines open', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(400, 900)),
        child: Scaffold(body: PlanBuilderMoment(inputs: _inputs, play: true)),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    final skip = tester.getSize(find.ancestor(of: find.text('Skip'), matching: find.byType(InkResponse)));
    expect(skip.width, greaterThanOrEqualTo(48));
    expect(skip.height, greaterThanOrEqualTo(48));

    _activate(_button(tester, find.text('Working it out from your answers')));
    await tester.pump();
    await tester.pump();
    expect(find.text('Your daily target'), findsOneWidget);

    final why = planLines(_inputs)[4].why;
    expect(find.text(why), findsNothing);
    _activate(_button(tester, find.text('Protein')));
    await tester.pumpAndSettle();
    expect(find.text(why), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('welcome moment: TalkBack tap moves on to the app', (tester) async {
    final semantics = tester.ensureSemantics();
    var done = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: WelcomeMoment(name: 'Dhruv Gupta', onDone: () => done++)),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    _activate(_button(tester, find.text("You're all set, Dhruv.")));
    await tester.pump();
    expect(done, 1);
    semantics.dispose();
  });

  testWidgets('onboarding: option cards and the birthday field are TalkBack buttons', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(onFinished: () {})));
    await tester.pumpAndSettle();

    expect(tester.getSemantics(find.text('Female')), isSemantics(isSelected: false));
    _activate(_button(tester, find.text('Female')));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('Female')), isSemantics(isButton: true, isSelected: true));
    expect(tester.getSemantics(find.text('Male')), isSemantics(isSelected: false));

    _button(tester, find.text('Pick your birthday'));
    semantics.dispose();
  });

  testWidgets('Settings: target source, threshold pills, sync pill and goal options are TalkBack buttons',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.instance.currentUserProfile = _profile;
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(411, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
    await tester.pump(const Duration(seconds: 1));
    final list = find.byType(Scrollable).first;

    // Threshold pills (carry-forward on).
    await tester.scrollUntilVisible(find.text('150 kcal'), 200, scrollable: list);
    await tester.pumpAndSettle();
    _activate(_button(tester, find.text('150 kcal')));
    await tester.pump();
    expect(ProfileService.instance.currentUserProfile!.carryForwardThreshold, 150);

    // Daily target source: Custom asks first.
    await tester.scrollUntilVisible(find.text('Custom'), -200, scrollable: list);
    await tester.pumpAndSettle();
    _button(tester, find.text('Calculated'));
    _activate(_button(tester, find.text('Custom')));
    await tester.pumpAndSettle();
    expect(find.text('Switch to custom targets?'), findsOneWidget);
    Navigator.of(tester.element(find.text('Switch to custom targets?'))).pop();
    await tester.pumpAndSettle();

    // Goal sheet options.
    await tester.scrollUntilVisible(find.text('Goal'), -200, scrollable: list);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Goal'));
    await tester.pumpAndSettle();
    expect(find.text('Pick your goal'), findsOneWidget);
    _activate(_button(tester, find.text(kLeanBulk)));
    await tester.pumpAndSettle();
    expect(ProfileService.instance.currentUserProfile!.goal, kLeanBulk);

    // Health sync pill: the tap reaches the handler (no Health Connect here).
    await tester.scrollUntilVisible(find.text('Connect').first, 200, scrollable: list);
    await tester.pumpAndSettle();
    _activate(_button(tester, find.text('Connect').first));
    await tester.pumpAndSettle();
    expect(find.textContaining('Health Connect'), findsWidgets);
    semantics.dispose();
  });

  testWidgets('Kyno chat: attached-photo remove and report reasons are TalkBack buttons', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: AiCoachScreen(
        dateKey: '2026-01-02',
        debugThread: const [
          (fromUser: true, text: 'What should I eat tonight?'),
          (fromUser: false, text: 'Paneer bhurji with two roti fits what you have left.'),
        ],
        debugPhotos: [_png],
      ),
    ));
    await tester.pump(const Duration(seconds: 2));

    final remove = _button(tester, find.byIcon(Icons.close_rounded));
    expect(remove.rect.size, const Size(48, 48));
    _activate(remove);
    await tester.pump();
    expect(find.byIcon(Icons.close_rounded), findsNothing, reason: 'the photo came off');

    await tester.tap(find.byTooltip('Reply options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report this reply'));
    await tester.pumpAndSettle();
    for (final r in KynoReportReason.values) {
      _button(tester, find.text(r.label));
    }
    final first = KynoReportReason.values.first.label;
    _activate(_button(tester, find.text(first)));
    await tester.pump();
    expect(tester.getSemantics(find.text(first)), isSemantics(isChecked: true));
    semantics.dispose();
  });
}
