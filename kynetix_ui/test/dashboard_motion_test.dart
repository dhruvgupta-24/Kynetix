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
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('the cold-start entrance has settled ~480 ms in', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 490));

    final fades = tester.widgetList<FadeTransition>(
      find.descendant(of: find.byType(KReveal), matching: find.byType(FadeTransition)),
    );
    expect(fades, isNotEmpty);
    for (final f in fades) {
      expect(f.opacity.value, 1.0);
    }
    await _unmount(tester);
  });
}
