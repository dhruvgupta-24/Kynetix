import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/insights_engine.dart' show AchievementRegistry;
import 'package:kynetix/widgets/k_badge_medal.dart';
import 'package:kynetix/widgets/medal_stage.dart';

// The medal in the hand: it tilts under a finger and settles, a flick carries
// it one full turn and buzzes once where it lands, a tap turns it over, and
// under reduced motion it lies still and a tap crossfades to the back.

const _back = MedalBack(title: '30 days logged', date: '14 Nov 2026', owner: 'Arjun');

Widget _stage({bool reduced = false, Animation<double>? greet, VoidCallback? onTouched}) => MaterialApp(
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: reduced), child: child!),
      home: Scaffold(
        body: ListView(
          children: [
            const SizedBox(height: 120),
            Center(
              child: MedalStage(
                id: 'logged_30_days',
                back: _back,
                semanticLabel: '30 days logged medal',
                greet: greet,
                onTouched: onTouched,
              ),
            ),
            const SizedBox(height: 1200),
          ],
        ),
      ),
    );

List<String> _haptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') calls.add(call.arguments as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

MedalStageState _state(WidgetTester tester) => tester.state<MedalStageState>(find.byType(MedalStage));

/// Drags across the medal in [steps] frames, leaving the finger down.
Future<TestGesture> _drag(WidgetTester tester, Offset by, {int steps = 10}) async {
  final g = await tester.startGesture(tester.getCenter(find.byType(MedalStage)));
  await tester.pump(const Duration(milliseconds: 16));
  for (var i = 1; i <= steps; i++) {
    await g.moveBy(by / steps.toDouble(), timeStamp: Duration(milliseconds: 16 * i));
    await tester.pump(const Duration(milliseconds: 16));
  }
  return g;
}

void main() {
  // The theme switch below is saved as it is made.
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a drag tilts it both ways and leaves the page where it was; let go, it settles flat', (tester) async {
    final haptics = _haptics(tester);
    await tester.pumpWidget(_stage());
    final g = await _drag(tester, const Offset(60, 50));

    final s = _state(tester);
    // Right and down, about 1:1 at the medal's surface (radius 116).
    expect(s.turn, closeTo(60 / 116, 0.12));
    expect(s.tip, closeTo(MedalMotion.softTip(50 / 116), 0.12));
    expect(tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels, 0,
        reason: 'a finger on the medal moves the medal, not the page');

    // Held still, then let go: no speed, so it goes back to the front.
    await g.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 900));
    await g.up(timeStamp: const Duration(milliseconds: 1000));
    await tester.pumpAndSettle();
    expect(s.turn, 0);
    expect(s.tip, 0);
    expect(s.showsBack, isFalse);
    expect(haptics, isEmpty, reason: 'nothing landed: it only settled back');
  });

  testWidgets('dragged past edge-on, it settles on its back', (tester) async {
    final haptics = _haptics(tester);
    await tester.pumpWidget(_stage());
    final g = await _drag(tester, const Offset(230, 0), steps: 30);
    await g.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 1200));
    await g.up(timeStamp: const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(_state(tester).showsBack, isTrue);
    expect(_state(tester).turn, closeTo(math.pi, 1e-9));
    expect(haptics, ['HapticFeedbackType.lightImpact']);
  });

  for (final (name, throwBy) in [('sideways', const Offset(80, 0)), ('up', const Offset(0, -80))]) {
    testWidgets('a flick $name carries it one full turn, back to the same side, and buzzes once on landing', (tester) async {
      final haptics = _haptics(tester);
      await tester.pumpWidget(_stage());
      final s = _state(tester);
      final g = await _drag(tester, throwBy, steps: 4);
      await g.up(timeStamp: const Duration(milliseconds: 66));

      var furthest = 0.0;
      var frames = 0;
      while (tester.hasRunningAnimations && frames < 400) {
        await tester.pump(const Duration(milliseconds: 16));
        furthest = math.max(furthest, math.max(s.turn.abs(), s.tip.abs()));
        if (tester.hasRunningAnimations && furthest < 6) expect(haptics, isEmpty, reason: 'not while it is still going round');
        frames++;
      }
      expect(furthest, greaterThan(2 * math.pi - 0.1), reason: 'a whole turn');
      expect(furthest, lessThan(2 * math.pi + 0.4), reason: 'and hardly past it');
      expect(frames * 16, lessThan(2000), reason: 'it comes to rest in good time');
      expect(s.turn, 0);
      expect(s.tip, 0);
      expect(s.showsBack, isFalse);
      expect(haptics, ['HapticFeedbackType.lightImpact']);
    });
  }

  testWidgets('a finger catches it mid-spin, and a caught spin never buzzes', (tester) async {
    final haptics = _haptics(tester);
    await tester.pumpWidget(_stage());
    final g = await _drag(tester, const Offset(80, 0), steps: 4);
    await g.up(timeStamp: const Duration(milliseconds: 66));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final at = _state(tester).turn;
    expect(at, greaterThan(1));
    final hold = await tester.startGesture(tester.getCenter(find.byType(MedalStage)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_state(tester).turn, at, reason: 'held exactly where it was caught');
    expect(haptics, isEmpty);
    await hold.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a tap turns it over and back; screen readers can do the same', (tester) async {
    final semantics = tester.ensureSemantics();
    var touched = 0;
    await tester.pumpWidget(_stage(onTouched: () => touched++));
    await tester.tap(find.byType(MedalStage));
    await tester.pumpAndSettle();
    expect(_state(tester).showsBack, isTrue);
    expect(touched, 1);

    final node = tester.getSemantics(find.bySemanticsLabel('30 days logged medal'));
    expect(node, isSemantics(isButton: true, hasTapAction: true, value: 'Back, engraved Arjun, 30 days logged, 14 Nov 2026'));
    tester.semantics.tap(find.semantics.byLabel('30 days logged medal'));
    await tester.pumpAndSettle();
    expect(_state(tester).showsBack, isFalse);
    expect(touched, 1);
    semantics.dispose();
  });

  testWidgets('it rocks once when the page has arrived, and comes to rest', (tester) async {
    final page = AnimationController(vsync: const TestVSync(), duration: const Duration(milliseconds: 100));
    addTearDown(page.dispose);
    final haptics = _haptics(tester);
    await tester.pumpWidget(_stage(greet: page));
    page.forward();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_state(tester).turn, greaterThan(0.05));
    await tester.pumpAndSettle();
    expect(_state(tester).turn, 0);
    expect(haptics, isEmpty);
  });

  testWidgets('reduced motion: no tilt, no spin; a tap crossfades to the back', (tester) async {
    final page = AnimationController(vsync: const TestVSync(), value: 1);
    addTearDown(page.dispose);
    await tester.pumpWidget(_stage(reduced: true, greet: page));
    await tester.pumpAndSettle();
    final s = _state(tester);

    final g = await _drag(tester, const Offset(80, 0), steps: 4);
    expect(s.turn, 0);
    await g.up(timeStamp: const Duration(milliseconds: 66));
    await tester.pumpAndSettle();
    expect(s.turn, 0);
    expect(s.showsBack, isFalse);

    MedalPainter painter() => tester
        .widgetList<CustomPaint>(find.descendant(of: find.byType(MedalStage), matching: find.byType(CustomPaint)))
        .map((p) => p.painter)
        .whereType<MedalPainter>()
        .last;
    expect(painter().forceBack, isFalse);
    await tester.tap(find.byType(MedalStage));
    await tester.pump();
    expect(s.showsBack, isTrue);
    expect(find.descendant(of: find.byType(MedalStage), matching: find.byType(FadeTransition)), findsNWidgets(2));
    await tester.pump(KMotion.quick);
    await tester.pumpAndSettle();
    expect(painter().forceBack, isTrue);
    expect(s.turn, 0, reason: 'nothing ever moved');
  });

  testWidgets('every badge draws, in every state, at every size, in both themes', (tester) async {
    for (final mode in [ThemeMode.dark, ThemeMode.light]) {
      await KThemeController.instance.set(mode);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(mode),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Wrap(
              children: [
                for (final id in [...AchievementRegistry.allIds, 'a_badge_from_the_future'])
                  for (final size in const [36.0, 76.0, 232.0]) ...[
                    KBadgeMedal(id: id, size: size, state: KMedalState.earned),
                    KBadgeMedal(id: id, size: size, state: KMedalState.progress, progress: 0.6),
                    KBadgeMedal(id: id, size: size, state: KMedalState.progress, progress: 0),
                    KBadgeMedal(id: id, size: size, state: KMedalState.locked),
                  ],
              ],
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
    }
    await KThemeController.instance.set(ThemeMode.dark);
  });

  test('turning the medal moves the light the other way across it', () {
    Offset glint(double turn, double tip) => MedalLight(Matrix4.identity()
          ..rotateY(-turn)
          ..rotateX(tip))
        .glint(0.6)!;
    final rest = glint(0, 0);
    expect(rest.dy, lessThan(0), reason: 'lit from above');
    expect(glint(0.2, 0).dx, isNot(closeTo(rest.dx, 0.05)));
    expect((glint(0.2, 0).dx - rest.dx).sign, -(glint(-0.2, 0).dx - rest.dx).sign);
    expect(glint(0, 0.2).dy, isNot(closeTo(rest.dy, 0.05)));
  });
}
