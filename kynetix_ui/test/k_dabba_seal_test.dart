import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// KDabbaRings' optional brass seal: one 1 px goal-coloured stroke across
// the rings at 12 o'clock, drawn in the first time it turns true (within
// 600 ms), instant under reduced motion.

Widget _rings({required bool sealed, bool reduced = false}) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: KThemeScope(
        builder: (context, palette) => MaterialApp(
          home: Center(
            child: KDabbaRings(
              size: 128,
              stroke: 11,
              sweepIn: false,
              sealed: sealed,
              rings: const [KRingSpec(1.0, [Colors.orange]), KRingSpec(1.0, [Colors.green])],
            ),
          ),
        ),
      ),
    );

RenderObject _painter(WidgetTester tester) => tester.renderObject(
      find.descendant(of: find.byType(KDabbaRings), matching: find.byType(CustomPaint)).first,
    );

void main() {
  testWidgets('unsealed rings draw no seal', (tester) async {
    await tester.pumpWidget(_rings(sealed: false));
    expect(_painter(tester), isNot(paints..line(color: KColor.goal)));
  });

  testWidgets('the seal draws in once, within 600 ms, then simply stays', (tester) async {
    await tester.pumpWidget(_rings(sealed: false));
    await tester.pumpWidget(_rings(sealed: true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.hasRunningAnimations, isFalse);
    expect(
      _painter(tester),
      paints..line(p1: const Offset(64, 0), color: KColor.goal, strokeWidth: 1),
    );

    // Off and on again: already seen, no second draw-in.
    await tester.pumpWidget(_rings(sealed: false));
    await tester.pumpWidget(_rings(sealed: true));
    expect(tester.hasRunningAnimations, isFalse);
    expect(_painter(tester), paints..line(color: KColor.goal));
  });

  testWidgets('reduced motion: the seal is just there', (tester) async {
    await tester.pumpWidget(_rings(sealed: false, reduced: true));
    await tester.pumpWidget(_rings(sealed: true, reduced: true));
    expect(tester.hasRunningAnimations, isFalse);
    expect(_painter(tester), paints..line(color: KColor.goal));
  });
}
