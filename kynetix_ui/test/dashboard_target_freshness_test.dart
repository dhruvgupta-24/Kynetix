import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/persistence_service.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/workout_service.dart';

// Today's fuel must show the target stored for today. On the owner's phone
// the dashboard kept a target computed before today's stored one existed
// ("2,335 kcal left") while the stored target was 2,520: a cloud sync swaps
// in today's log, stored target and all, without ringing the log bell.

const _profile = UserProfile(
  name: 'Arjun',
  age: 28,
  gender: 'Male',
  height: 175,
  weight: 74,
  workoutDaysMin: 4,
  workoutDaysMax: 5,
  goal: 'Maintain',
);

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

Finder _fuel(String kcal) => find.bySemanticsLabel(RegExp('Calories 0 of $kcal kcal, $kcal kcal left'));
Finder _topBar(String kcal) => find.bySemanticsLabel(RegExp('$kcal kcal left\\. Back to top'));

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() {
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = _profile;
  });
  tearDown(() {
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = null;
  });

  testWidgets('a day swapped in by a cloud sync shows its stored target', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    // No stored target yet: the dashboard computed one, and it isn't 2,520.
    expect(_fuel('2,520'), findsNothing);

    // The sync replaces today's log with the server's copy (stored target
    // 2519.8) and saves the profile after it; no log-change signal.
    dayLogStore[dateKey(DateTime.now())] = DayLog()
      ..targetCalories = 2519.8
      ..targetProtein = 150;
    PersistenceService.lastDayLogsHydratedAt = DateTime.now();
    ProfileService.instance.currentUserProfile = _profile.copyWith(name: 'Arjun');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(_fuel('2,520'), findsOneWidget);
    // The compact top bar, once the greeting has scrolled away, agrees.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump(const Duration(seconds: 1));
    expect(_topBar('2,520'), findsOneWidget);

    semantics.dispose();
    await _unmount(tester);
  });

  testWidgets('a stored target written later reaches the card and the top bar', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    expect(_fuel('2,480'), findsNothing);

    // The target pipeline writes today's stored target and rings the bell.
    logFor(DateTime.now())
      ..targetCalories = 2480
      ..targetProtein = 150;
    PersistenceService.notifyLogsChanged();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(_fuel('2,480'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump(const Duration(seconds: 1));
    expect(_topBar('2,480'), findsOneWidget);

    semantics.dispose();
    await _unmount(tester);
  });
}
