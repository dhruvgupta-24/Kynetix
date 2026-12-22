import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/workout_service.dart';

// Motion budget on the Nutrition tab: one entrance, done ~480 ms in; the
// ring sweep is the one long motion.

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('the cold-start entrance has settled ~480 ms in', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 490));

    // Each section's own entrance fade (the first one under its KReveal;
    // faded-out layers deeper down, like an unmet day's wash, are state).
    final reveals = find.byType(KReveal).evaluate().toList();
    expect(reveals, isNotEmpty);
    for (final r in reveals) {
      final fade = tester.widget<FadeTransition>(
        find.descendant(of: find.byWidget(r.widget), matching: find.byType(FadeTransition)).first,
      );
      expect(fade.opacity.value, 1.0);
    }
    await _unmount(tester);
  });

  // Play's test devices (and anyone with animations off) get a zero
  // duration from KMotion.of. Flutter's page animation cannot take zero: a
  // release build threw LateInitializationError ('_controller') from inside
  // DrivenScrollActivity on the week arrows (client errors on 1.0.0 to 1.2.0).
  testWidgets('the week and month arrows work with animations off', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: const DashboardScreen(),
    ));
    await tester.pump(const Duration(seconds: 2));
    final now = DateTime.now();
    final lastWeek = now.subtract(const Duration(days: 7));

    await tester.tap(find.bySemanticsLabel('Previous week'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('${lastWeek.day}'), findsWidgets);

    await tester.tap(find.bySemanticsLabel('Next week'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.bySemanticsLabel('Expand calendar'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Previous month'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.bySemanticsLabel('Next month'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    semantics.dispose();
    await _unmount(tester);
  });

  testWidgets('expanding the calendar keeps the picked week where the strip was', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    // The day number's own text (the faded-in month drops semantics at
    // opacity 0, so find it by text; the hidden view is offstage).
    Finder today() => find.text('${DateTime.now().day}');
    final strip = tester.getRect(today());

    await tester.tap(find.bySemanticsLabel('Expand calendar'));
    await tester.pump();
    // First frame: the month starts with today's week on the strip's line.
    final start = tester.getRect(today());
    expect(start.top, moreOrLessEquals(strip.top, epsilon: 10));

    await tester.pumpAndSettle();
    final now = DateTime.now();
    final row = ((DateTime(now.year, now.month, 1).weekday - 1) % 7 + now.day - 1) ~/ 7;
    final end = tester.getRect(today());
    expect(end.top, moreOrLessEquals(strip.top + row * 40, epsilon: 10));
    expect(tester.takeException(), isNull);

    // Collapsing brings the strip back, no errors.
    await tester.tap(find.bySemanticsLabel('Collapse calendar'));
    await tester.pumpAndSettle();
    expect(tester.getRect(today()).top, moreOrLessEquals(strip.top, epsilon: 1));
    semantics.dispose();
    await _unmount(tester);
  });

  testWidgets('the rings fly in a straight line on the page\'s ease-out, and follow a back swipe', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    Widget label({double top = 0, bool sweepIn = true}) => Padding(
          padding: EdgeInsets.only(top: top),
          child: FuelLabel(
            title: 'Fuel',
            heroTag: 'fuel-rings-test',
            sweepIn: sweepIn,
            consumedCal: 1200,
            targetCal: 2000,
            consumedPro: 80,
            targetPro: 120,
          ),
        );
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: Scaffold(body: SingleChildScrollView(child: label())),
    ));
    await tester.pumpAndSettle();
    final from = tester.getRect(find.byType(KDabbaRings));

    // A route with no transition of its own, so only the flight moves.
    nav.currentState!.push(PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 300),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => Scaffold(body: SingleChildScrollView(child: label(top: 160, sweepIn: false))),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final mid = tester.getRect(find.byType(KDabbaRings));
    await tester.pumpAndSettle();
    final to = tester.getRect(find.byType(KDabbaRings));

    // Halfway in time is KMotion.easeOut(0.5) of the way, on the straight
    // line between the two rects (no arc: x stays put).
    final expected = Rect.lerp(from, to, KMotion.easeOut.transform(0.5))!;
    expect(mid.center.dy, moreOrLessEquals(expected.center.dy, epsilon: 2));
    expect(mid.center.dx, moreOrLessEquals(expected.center.dx, epsilon: 2));

    // A back gesture starts the flight home at once and tracks it linearly.
    final route = ModalRoute.of(tester.element(find.byType(KDabbaRings)))! as PageRoute<void>;
    route.handleStartBackGesture(progress: 1.0);
    await tester.pump();
    route.handleUpdateBackGestureProgress(progress: 0.5);
    await tester.pump();
    final dragged = tester.getRect(find.byType(KDabbaRings));
    expect(dragged.center.dy, moreOrLessEquals((from.center.dy + to.center.dy) / 2, epsilon: 2));
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
