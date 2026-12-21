import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/app_shell.dart';
import 'package:kynetix/widgets/k_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The dock's pill glided on a 460 ms tween that restarted from zero speed,
// so a second tap mid-glide stalled it and it landed well after the
// content. It now rides one spring that keeps its velocity when retargeted.
// Dock items are keyed, so shrinking the island never remounts the avatar
// or Kyno's mark.

Widget _dock(int tab, {bool compact = false}) => MaterialApp(
      home: Scaffold(bottomNavigationBar: debugShellDock(currentIndex: tab, compact: compact)),
    );

double _pillLeft(WidgetTester tester) => tester.getRect(find.byKey(const ValueKey('dock-pill'))).center.dx;

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a second tap mid-glide keeps the pill moving', (tester) async {
    await tester.pumpWidget(_dock(0));
    await tester.pump(const Duration(milliseconds: 600));

    await tester.pumpWidget(_dock(1));
    await tester.pump(const Duration(milliseconds: 48));
    final a = _pillLeft(tester);
    await tester.pump(const Duration(milliseconds: 16));
    final b = _pillLeft(tester);
    final before = b - a;
    expect(before, greaterThan(0));

    await tester.pumpWidget(_dock(2)); // retarget mid-glide
    await tester.pump(const Duration(milliseconds: 16));
    final after = _pillLeft(tester) - b;
    // The old tween restarted from rest: about 1% of the way in 16 ms.
    // The spring carries its speed into the new target.
    expect(after, greaterThan(before * 0.3), reason: 'the pill stalled on the second tap');

    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the pill settles in about a third of a second', (tester) async {
    await tester.pumpWidget(_dock(0));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(_dock(3));
    await tester.pump(const Duration(milliseconds: 330));
    final near = _pillLeft(tester);
    await tester.pump(const Duration(milliseconds: 600));
    final rest = _pillLeft(tester);
    expect((near - rest).abs(), lessThan(3));
  });

  testWidgets('shrinking the island does not remount the avatar', (tester) async {
    await tester.pumpWidget(_dock(3));
    await tester.pump(const Duration(milliseconds: 600));
    final before = tester.element(find.byType(KFuelAvatar));
    await tester.pumpWidget(_dock(3, compact: true));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.element(find.byType(KFuelAvatar)), same(before));
    await tester.pumpWidget(_dock(3));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.element(find.byType(KFuelAvatar)), same(before));
  });
}
