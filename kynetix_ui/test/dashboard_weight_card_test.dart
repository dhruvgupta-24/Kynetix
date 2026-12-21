import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/body_metrics_service.dart';
import 'package:kynetix/services/workout_service.dart';

// The weight card: one weigh-in in the range is a compact strip, not an
// empty chart; the range switch is the app's segmented control; a scrub
// ticks once.

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() async {
    dayLogStore.clear();
    await BodyMetricsService.instance.initForUser('weight-card-test');
  });
  tearDown(() {
    dayLogStore.clear();
    BodyMetricsService.instance.clearMemory();
  });

  testWidgets('one weigh-in in range is a compact strip; a line grows the card', (tester) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    await BodyMetricsService.instance.logWeight(now.subtract(const Duration(days: 60)), 76.4);
    await BodyMetricsService.instance.logWeight(now.subtract(const Duration(days: 10)), 75.1);

    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));

    Finder card() => find.ancestor(of: find.text('Weight trend'), matching: find.byType(KCard)).first;
    expect(find.text('Two weigh-ins draw the line.'), findsOneWidget);
    final compact = tester.getSize(card()).height;

    // 90 days holds both weigh-ins: the line, and a taller card.
    await tester.tap(find.text('90 days'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Two weigh-ins draw the line.'), findsNothing);
    expect(find.text('Tap the chart to read a day'), findsOneWidget);
    final full = tester.getSize(card()).height;
    expect(full - compact, greaterThan(70), reason: 'the strip saves the empty chart height');

    // Scrubbing the chart ticks once, as the drag starts.
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final chart = find.bySemanticsLabel(RegExp(r'^Weight chart'));
    final semantics = tester.ensureSemantics();
    await tester.ensureVisible(chart);
    await tester.pump(const Duration(milliseconds: 500));
    final box = tester.getRect(chart);
    final gesture = await tester.startGesture(box.centerLeft + const Offset(4, 0));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(Offset(box.width / 12, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump();
    expect(haptics, ['HapticFeedbackType.selectionClick']);
    expect(find.text('Weigh-in'), findsOneWidget);
    semantics.dispose();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
