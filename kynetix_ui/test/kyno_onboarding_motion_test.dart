import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/ai_coach_screen.dart' show splitFinishedMarkdown;
import 'package:kynetix/screens/email_verify_screen.dart';
import 'package:kynetix/screens/onboarding/plan_builder_moment.dart';
import 'package:kynetix/screens/onboarding/prologue.dart';
import 'package:kynetix/screens/onboarding_screen.dart';
import 'package:kynetix/screens/profile_tab.dart';
import 'package:kynetix/services/auth_service.dart';
import 'package:kynetix/services/nutrition_target_engine.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Behaviour behind the Kyno, onboarding and Profile polish: streamed replies
// are split into blocks that never change, the prologue never buzzes on its
// own and holds still for screen readers, Save finishes the plan sheet, a
// wrong email code shakes once and the code field is labelled, and the
// Profile tiles keep their size at large text.

List<String> _haptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') calls.add(call.arguments as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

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

class _WrongCodeAuth extends AuthService {
  const _WrongCodeAuth();

  @override
  Stream<AuthState> get authStateChanges => const Stream.empty();

  @override
  Future<AuthResponse> verifyEmailCode({required String email, required String code}) async =>
      throw const AuthException('Token has expired or is invalid', code: 'otp_expired');
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });

  group('streamed markdown blocks', () {
    test('a block is finished once a blank line follows and the next has begun', () {
      expect(splitFinishedMarkdown('Hello there').blocks, isEmpty);
      expect(splitFinishedMarkdown('Hello there\n\n').blocks, isEmpty, reason: 'the next block has not begun');
      expect(splitFinishedMarkdown('Hello there\n\nSec').blocks, isEmpty,
          reason: 'a line counts once its newline arrives ("1" could still become "1. ")');
      const text = 'Hello there\n\nSecond par\n';
      final r = splitFinishedMarkdown(text);
      expect(r.blocks, ['Hello there']);
      expect(text.substring(r.end), 'Second par\n');
    });

    test('never splits inside a code fence', () {
      const text = 'Try this:\n\n```\nline one\n\nline two\n```\n\nAfter\n';
      final r = splitFinishedMarkdown(text);
      expect(r.blocks, ['Try this:', '```\nline one\n\nline two\n```']);
      expect(text.substring(r.end), 'After\n');
    });

    test('keeps a list whole while the next block could be one of its items', () {
      const text = '1. Paneer\n\n2. Dal\n\nThat covers it\n';
      final r = splitFinishedMarkdown(text);
      expect(r.blocks, ['1. Paneer\n\n2. Dal']);
      expect(text.substring(r.end), 'That covers it\n');
    });

    test('incremental scans agree with one full scan', () {
      const text = 'One\n\nTwo\n\n- a\n- b\n\nThree\n\nFour';
      final full = splitFinishedMarkdown(text);
      final blocks = <String>[];
      var end = 0;
      for (var i = 1; i <= text.length; i++) {
        final r = splitFinishedMarkdown(text.substring(0, i), from: end);
        blocks.addAll(r.blocks);
        end = r.end;
      }
      expect(blocks, full.blocks);
      expect(end, full.end);
    });
  });

  group('prologue', () {
    testWidgets('the timer moves the story on without a single haptic; a tap ticks once', (tester) async {
      final calls = _haptics(tester);
      await tester.pumpWidget(MaterialApp(home: OnboardingPrologue(onDone: () {})));
      // Long enough for both auto-advances and the lift demo's week ticks.
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(find.text("I read both. That's my job."), findsOneWidget, reason: 'the timer advanced');
      expect(calls, isEmpty, reason: 'nobody touched anything');

      await tester.pumpWidget(MaterialApp(home: OnboardingPrologue(key: UniqueKey(), onDone: () {})));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Tap to continue'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(calls, ['HapticFeedbackType.selectionClick']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with a screen reader on, the story waits for the reader', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(accessibleNavigation: true),
          child: OnboardingPrologue(onDone: () {}),
        ),
      ));
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Every plate is a story.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('Save finishes the plan sheet at once through its controller', (tester) async {
    final controller = PlanBuildController();
    addTearDown(controller.dispose);
    var settled = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanBuilderMoment(
          inputs: const PlanBuildInputs(
            plan: _plan,
            heightCm: 175,
            weightKg: 72,
            age: 24,
            trainingDaysLabel: '4 to 5 days',
            goal: kLeanBulk,
            teen: false,
          ),
          play: true,
          controller: controller,
          onSettled: () => settled++,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Your daily target'), findsNothing);
    controller.finish();
    await tester.pump();
    await tester.pump();
    expect(find.text('Your daily target'), findsOneWidget);
    expect(settled, 1);
    expect(PlanBuilderMoment.total, const Duration(milliseconds: 2400));
  });

  testWidgets('email code: the field is labelled, and a wrong code shakes once with one reject', (tester) async {
    final semantics = tester.ensureSemantics();
    final calls = _haptics(tester);
    await tester.pumpWidget(const MaterialApp(
      home: EmailVerifyScreen(email: 'me@example.com', authService: _WrongCodeAuth()),
    ));
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp('^Confirmation code, 6 digits')), findsOneWidget);

    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('That code has expired. Send a new one.'), findsOneWidget);
    expect(calls, ['HapticFeedbackType.lightImpact']);
    expect(tester.hasRunningAnimations, isTrue, reason: 'the boxes are shaking');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('Profile body tiles go to two columns above 1.3x text, without overflow', (tester) async {
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Arjun',
      age: 25,
      gender: 'Male',
      height: 175.0,
      weight: 70.0,
      workoutDaysMin: 4,
      workoutDaysMax: 5,
      goal: kMaintenance,
    );
    // Tall: the tiles sit below the badge shelf and the consistency grid.
    tester.view.physicalSize = const Size(1080, 7200);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    Future<void> pumpAt(double scale) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: const ProfileTab(),
          ),
        ),
      ));
      await tester.pump(const Duration(seconds: 1));
    }

    await pumpAt(1.0);
    expect(tester.getTopLeft(find.text('BMI')).dy, tester.getTopLeft(find.text('Weight')).dy);

    await pumpAt(2.0);
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(find.text('BMI')).dy, greaterThan(tester.getTopLeft(find.text('Weight')).dy),
        reason: 'the third tile wraps to a second row');
    await tester.pumpWidget(const SizedBox());
  });
}
