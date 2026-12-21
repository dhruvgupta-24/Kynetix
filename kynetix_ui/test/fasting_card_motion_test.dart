import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/fasting_service.dart';
import 'package:kynetix/widgets/fasting_card.dart';

// Starting or ending a fast swaps the card's face. The card eases to the
// new face's height instead of jumping when the old face is removed.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FastingService svc;
  final t0 = DateTime(2026, 10, 17, 20, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    svc = FastingService.forTest();
    svc.clock = () => t0;
    await svc.initForUser('user-a', prefsOverride: prefs);
  });

  Future<void> pump(WidgetTester tester) async {
    KThemeController.instance.value = ThemeMode.dark;
    await tester.pumpWidget(
      KThemeScope(
        builder: (context, palette) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(width: 360, child: FastingCard(service: svc, now: () => t0)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The largest single-frame change in the card's height while it settles,
  /// and the whole change.
  Future<({double step, double total})> heightChange(WidgetTester tester, Future<void> Function() act) async {
    final card = find.byType(KCard);
    final before = tester.getSize(card).height;
    await tester.runAsync(act);
    var previous = before;
    var step = 0.0;
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final h = tester.getSize(card).height;
      if ((h - previous).abs() > step) step = (h - previous).abs();
      previous = h;
    }
    await tester.pumpAndSettle();
    return (step: step, total: (tester.getSize(card).height - before).abs());
  }

  testWidgets('starting and ending a fast ease the height, no jump', (tester) async {
    await pump(tester);

    final start = await heightChange(tester, () => svc.start('if_16_8', now: t0.subtract(const Duration(hours: 2))));
    expect(find.text('End fast'), findsOneWidget);
    expect(start.total, greaterThan(8), reason: 'the running face is a different height');
    expect(start.step, lessThan(start.total * 0.6), reason: 'the height eases over several frames');

    final end = await heightChange(tester, () => svc.stop(now: t0));
    expect(find.text('Start fast'), findsOneWidget);
    expect(end.step, lessThan(end.total * 0.6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion swaps the face and height at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pump(tester);
    await tester.runAsync(() => svc.start('if_16_8', now: t0.subtract(const Duration(hours: 2))));
    await tester.pump();
    await tester.pump();
    expect(find.text('End fast'), findsOneWidget);
    expect(find.text('Start fast'), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
