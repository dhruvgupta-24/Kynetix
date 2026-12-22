import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/screens/auth_screen.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/widgets/sign_in_film.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The film on the sign-in screen: what it claims is what the app logs, it
// holds still whenever nobody can be watching, and it never rebuilds the form.

SignInFilmState _film(WidgetTester tester) => tester.state<SignInFilmState>(find.byType(SignInFilm));

Future<void> _run(WidgetTester tester, Duration d) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 50)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SignInFilm.debugPlay = true;
  });
  tearDown(() => SignInFilm.debugPlay = false);

  group('its numbers are the app\'s own', () {
    tearDown(() => ProfileService.instance.currentUserProfile = null);

    test('the meal, run through the food table', () async {
      // Someone who eats sabzi as a side (35 g with each roti).
      ProfileService.instance.currentUserProfile = const UserProfile(
        name: 'Test',
        age: 25,
        gender: 'Male',
        height: 175,
        weight: 70,
        workoutDaysMin: 4,
        workoutDaysMax: 5,
        goal: kMaintenance,
        portionAnchor: PortionAnchor.carbAnchored,
      );
      final typed = SignInFilmScript.meal.replaceAll(RegExp(r'\s'), ' ');
      expect(typed, '2 roti, 1 katori dal, aloo sabzi');
      final r = await NutritionPipeline.instance.estimateMeal(typed);
      expect(r.items.first.calories.mid, 200);
      expect(r.items.first.protein.mid, 6);
      expect(r.calories.mid.round(), SignInFilmScript.mealKcal);
      expect(r.protein.mid.round(), SignInFilmScript.mealProtein);
    });

    test('the set, through the estimated max', () {
      const today = SetEntry(weight: SignInFilmScript.liftKg, reps: SignInFilmScript.liftReps);
      expect(today.estimatedOneRepMax, closeTo(SignInFilmScript.liftMax, 0.05));
      expect(SignInFilmScript.lift.replaceAll(RegExp(r'\s'), ' '), 'Bench press, 60 kg × 8');
      const history = SignInFilmScript.maxHistory;
      expect(history.last, SignInFilmScript.liftMax);
      expect(history.length - 1, SignInFilmScript.lastSession);
      expect(history.take(history.length - 1).every((v) => v < history.last), isTrue, reason: 'a new best');
    });
  });

  Future<void> show(WidgetTester tester, {bool paused = false, MediaQueryData? media}) => tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: media ?? MediaQuery.of(context),
            child: Scaffold(body: Center(child: SizedBox(width: 372, child: SignInFilm(paused: paused)))),
          ),
        ),
      ));

  testWidgets('types, answers and comes back round', (tester) async {
    await show(tester);
    expect(_film(tester).playing, isTrue);
    expect(find.text('kcal'), findsNothing, reason: 'nothing has been typed yet');
    await _run(tester, const Duration(seconds: 7));
    expect(find.text('kcal'), findsOneWidget);
    await _run(tester, const Duration(seconds: 10));
    expect(find.text('kg'), findsOneWidget);
    expect(find.text('kcal'), findsNothing);
    var wrapped = false;
    var last = _film(tester).shot;
    for (var i = 0; i < 200 && !wrapped; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      wrapped = _film(tester).shot < last;
      last = _film(tester).shot;
    }
    expect(wrapped, isTrue, reason: 'the film loops');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a hold asks for no frames', (tester) async {
    await show(tester);
    await _run(tester, const Duration(milliseconds: 9500));
    expect(find.text('kcal'), findsOneWidget);
    expect(_film(tester).playing, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('holds its place while paused, and carries on', (tester) async {
    await show(tester);
    await _run(tester, const Duration(seconds: 2));
    final at = _film(tester).shot;
    expect(at, greaterThan(0));
    await show(tester, paused: true);
    expect(_film(tester).playing, isFalse);
    await _run(tester, const Duration(seconds: 5));
    expect(_film(tester).shot, at);
    await show(tester);
    expect(_film(tester).playing, isTrue);
    await _run(tester, const Duration(seconds: 1));
    expect(_film(tester).shot, greaterThan(at));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stops under a sheet, in the background, and with tickers off', (tester) async {
    await show(tester);
    expect(_film(tester).playing, isTrue);

    final navigator = Navigator.of(tester.element(find.byType(SignInFilm)));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('On top'))));
    await tester.pump();
    expect(_film(tester).playing, isFalse);
    await tester.pump(const Duration(seconds: 1));
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_film(tester).playing, isTrue);

    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    expect(_film(tester).playing, isFalse);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(_film(tester).playing, isTrue);

    await tester.pumpWidget(const MaterialApp(
      home: TickerMode(enabled: false, child: Scaffold(body: SizedBox(width: 372, child: SignInFilm()))),
    ));
    expect(_film(tester).playing, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  // Android raises accessibleNavigation for any accessibility service: a
  // password manager must not freeze the film.
  testWidgets('with an accessibility service on it plays, and is still one sentence', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, media: const MediaQueryData(size: Size(412, 915), accessibleNavigation: true));
    await tester.pump();
    expect(_film(tester).playing, isTrue);
    final node = tester.getSemantics(find.byType(SignInFilm));
    expect(node.label, SignInFilmScript.spoken);
    expect(node.childrenCount, 0);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  for (final (name, media) in [
    ('reduced motion', const MediaQueryData(size: Size(412, 915), disableAnimations: true)),
  ]) {
    testWidgets('$name gets one finished still and one sentence', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, media: media);
      await tester.pump();
      expect(_film(tester).playing, isFalse);
      expect(find.text('kcal'), findsOneWidget);
      expect(find.text(' g protein'), findsOneWidget);
      expect(tester.widget<KDabbaRings>(find.byType(KDabbaRings)).rings.first.progress, SignInFilmScript.kcalAfter);
      expect(tester.binding.hasScheduledFrame, isFalse);
      final node = tester.getSemantics(find.byType(SignInFilm));
      expect(node.label, SignInFilmScript.spoken);
      expect(node.childrenCount, 0);
      semantics.dispose();
    });
  }

  testWidgets('the form is never rebuilt by the film', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.pump(const Duration(seconds: 1));
    final field = find.descendant(of: find.byKey(const ValueKey('email_field')), matching: find.byType(TextField));
    final button = find.byType(KButton);
    final before = (tester.widget(field), tester.widget(button));
    final from = _film(tester).shot;
    await _run(tester, const Duration(seconds: 8));
    expect(_film(tester).shot, greaterThan(from));
    expect(identical(tester.widget(field), before.$1), isTrue);
    expect(identical(tester.widget(button), before.$2), isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
