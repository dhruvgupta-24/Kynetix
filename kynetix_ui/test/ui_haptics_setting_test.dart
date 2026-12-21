import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/profile_screen.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// One device-wide Haptics switch (Settings > Appearance) gates every haptic,
// the rest-over pulse included, and survives a restart.

const _key = 'ui_haptics_enabled_v1';

List<String> _recordHaptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') calls.add(call.arguments as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });
  tearDown(() => KHaptics.enabled = true);

  test('load reads the saved switch and defaults to on', () async {
    SharedPreferences.setMockInitialValues({});
    await KHaptics.load();
    expect(KHaptics.enabled, isTrue);

    SharedPreferences.setMockInitialValues({_key: false});
    await KHaptics.load();
    expect(KHaptics.enabled, isFalse);
  });

  test('setEnabled flips at once and persists', () async {
    SharedPreferences.setMockInitialValues({});
    final pending = KHaptics.setEnabled(false);
    expect(KHaptics.enabled, isFalse, reason: 'the gate must close before the save finishes');
    await pending;
    expect((await SharedPreferences.getInstance()).getBool(_key), isFalse);
  });

  testWidgets('switched off, nothing buzzes, rest-over pulse included', (tester) async {
    final calls = _recordHaptics(tester);
    KHaptics.enabled = false;
    KHaptics.select();
    KHaptics.tap();
    KHaptics.commit();
    KHaptics.success();
    KHaptics.reject();
    KHaptics.milestone();
    expect(KHaptics.restOver(), isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, isEmpty);
  });

  testWidgets('rest over is three strong pulses, and the switch silences the rest', (tester) async {
    final calls = _recordHaptics(tester);
    final timers = KHaptics.restOver();
    expect(timers, hasLength(2));
    expect(calls, ['HapticFeedbackType.heavyImpact']);
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, List.filled(3, 'HapticFeedbackType.heavyImpact'));

    calls.clear();
    KHaptics.restOver();
    KHaptics.enabled = false; // switched off mid-pattern
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, ['HapticFeedbackType.heavyImpact']);
  });

  testWidgets('the Settings switch turns haptics off silently and on with one tick', (tester) async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Arjun',
      age: 25,
      gender: 'Male',
      height: 175.0,
      weight: 70.0,
      workoutDaysMin: 4,
      workoutDaysMax: 5,
      goal: 'Fat Loss',
    );
    final calls = _recordHaptics(tester);
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(411, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
    await tester.pump(const Duration(seconds: 1));

    final row = find.text('Haptics');
    await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    expect(find.byType(Switch), findsWidgets);
    final toggle = find.ancestor(of: row, matching: find.byType(MergeSemantics));
    expect(tester.getSemantics(toggle), isSemantics(isToggled: true, hasToggledState: true));

    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 300));
    expect(KHaptics.enabled, isFalse);
    expect(calls, isEmpty, reason: 'turning haptics off should not buzz');
    expect((await SharedPreferences.getInstance()).getBool(_key), isFalse);
    expect(tester.getSemantics(toggle), isSemantics(isToggled: false, hasToggledState: true));

    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 300));
    expect(KHaptics.enabled, isTrue);
    expect(calls, ['HapticFeedbackType.selectionClick']);
    expect((await SharedPreferences.getInstance()).getBool(_key), isTrue);
    semantics.dispose();
  });
}
