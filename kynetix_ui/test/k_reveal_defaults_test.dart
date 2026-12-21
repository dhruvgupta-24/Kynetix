import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// KReveal's defaults broke the stagger limits: an 18 px rise, the 460 ms
// emphasized duration per item and an index cap of 10, so the 11th item
// finished past one second. Defaults are now a 12 px rise over
// KMotion.standard, 55 ms apart, capped at the first six items.

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('a long staggered list lands in under 0.6 s', (tester) async {
    await tester.pumpWidget(_app(Column(
      children: [
        for (var i = 0; i < 12; i++)
          KReveal(index: i, child: SizedBox(height: 10, child: Text('row $i'))),
      ],
    )));
    expect(tester.hasRunningAnimations, isTrue);
    // Last delay 5 x 55 = 275 ms, plus 280 ms: 555 ms.
    await tester.pump(const Duration(milliseconds: 560));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('entrance travel is 12 px', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(_app(Align(
      alignment: Alignment.topLeft,
      child: KReveal(child: SizedBox(key: key, width: 20, height: 20)),
    )));
    final start = tester.getTopLeft(find.byKey(key)).dy;
    await tester.pumpAndSettle();
    final rest = tester.getTopLeft(find.byKey(key)).dy;
    expect(start - rest, closeTo(12, 0.01));
  });

  testWidgets('replaying many times keeps working and settles', (tester) async {
    Widget r(int k) => _app(KReveal(replayKey: k, child: const Text('tile')));
    await tester.pumpWidget(r(0));
    for (var i = 1; i < 30; i++) {
      await tester.pumpWidget(r(i));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('tile'), findsOneWidget);
  });
}
