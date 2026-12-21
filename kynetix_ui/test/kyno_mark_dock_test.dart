import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// In the dock Kyno looked around forever (blinks, glances, a tilt that
// overshot). The dock's mark no longer idles: it hops when Kyno's tab
// opens, settles back to rest, and then draws nothing.

Widget _mark({required bool selected, bool idle = false}) => MaterialApp(
      home: Center(
        child: KynoMark(size: 22, outlined: true, alive: true, idle: idle, selected: selected),
      ),
    );

void main() {
  setUp(() => KynoMark.debugForceAlive = true);
  tearDown(() => KynoMark.debugForceAlive = false);

  testWidgets('the dock mark never idles', (tester) async {
    await tester.pumpWidget(_mark(selected: false));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.hasRunningAnimations, isFalse, reason: 'moved on its own at ${(i + 1) * 500} ms');
    }
  });

  testWidgets('opening the tab still earns the hop, then it rests for good', (tester) async {
    await tester.pumpWidget(_mark(selected: false));
    await tester.pumpWidget(_mark(selected: true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue, reason: 'no hop');

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.hasRunningAnimations, isFalse);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  testWidgets('elsewhere an idle mark still has its quiet life', (tester) async {
    await tester.pumpWidget(_mark(selected: false, idle: true));
    var moved = false;
    for (var i = 0; i < 40 && !moved; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      moved = tester.hasRunningAnimations;
    }
    expect(moved, isTrue);
    await tester.pumpWidget(const SizedBox()); // cancels its timers
  });
}
