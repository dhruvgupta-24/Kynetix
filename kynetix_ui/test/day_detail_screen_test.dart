import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/screens/day_detail_screen.dart';
import 'package:kynetix/services/workout_service.dart';

// The day screen: the day you swipe to is the day the dashboard selects
// before the rings fly home, and content slides under a shelf, not a hard
// invisible edge.

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('the day you settle on is reported once, and the dashboard selects it', (tester) async {
    // Tall enough that the Meals card's "Open day" is built.
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('Today, '), findsOneWidget);

    await tester.tap(find.text('Open day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    expect(find.text('Yesterday'), findsOneWidget);

    // Selected under the day screen, before the pop.
    expect(find.textContaining('Looking back, ', skipOffstage: false), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    final y = DateTime.now().subtract(const Duration(days: 1));
    expect(find.textContaining('Looking back, '), findsOneWidget);
    expect(find.textContaining('${y.day} '), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('swiping reports only settled days', (tester) async {
    final reported = <DateTime>[];
    await tester.pumpWidget(MaterialApp(
      home: DayDetailScreen(date: DateTime.now(), onDayChanged: reported.add),
    ));
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    expect(reported.map((d) => d.day), [
      now.subtract(const Duration(days: 1)).day,
      now.subtract(const Duration(days: 2)).day,
    ]);
    await _unmount(tester);
  });

  testWidgets('the bar gains its surface as the day scrolls under it', (tester) async {
    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: DateTime.now())));
    await tester.pump(const Duration(seconds: 1));
    Finder shelf() => find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == KColor.surface,
        );
    expect(shelf(), findsNothing);

    await tester.drag(find.byType(ListView).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 500));
    expect(shelf(), findsOneWidget);
    await _unmount(tester);
  });
}
