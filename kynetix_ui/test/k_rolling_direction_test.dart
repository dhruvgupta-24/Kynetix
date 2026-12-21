import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_rolling.dart';

// The odometer rolled each digit column on its own: 1,240 -> 1,038 moved
// columns in opposite directions, and 9 -> 0 spun the long way through
// every digit. Every changed digit now rolls the way the number moved, on
// a doubled 0-9 strip. And the number is never squeezed by a FittedBox:
// at large text it scales with the user's setting.

Widget _n(String text, {double scale = 1}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(body: Center(child: KRollingNumber(text, style: const TextStyle(fontSize: 20)))),
      ),
    );

/// Vertical offset of each digit column's strip, left to right.
List<double> _strips(WidgetTester tester) => [
      for (final t in tester.widgetList<Transform>(
        find.descendant(of: find.byType(KRollingNumber), matching: find.byType(Transform)),
      ))
        t.transform.getTranslation().y,
    ];

void main() {
  testWidgets('a decrease rolls every changed digit downward', (tester) async {
    await tester.pumpWidget(_n('1,240'));
    final rest = _strips(tester);
    await tester.pumpWidget(_n('1,038'));
    await tester.pump(const Duration(milliseconds: 30));
    final a = _strips(tester);
    await tester.pump(const Duration(milliseconds: 16));
    final b = _strips(tester);
    expect(b.length, rest.length);
    // Columns: 1 | 2->0 | 4->3 | 0->8. Moving down the strip shows lower
    // digits, so the strip's offset grows on every changed column.
    for (final i in [1, 2, 3]) {
      expect(b[i], greaterThan(a[i]), reason: 'column $i rolled the wrong way');
    }
    expect(b[0], rest[0]);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('1,038'), findsOneWidget);
  });

  testWidgets('9 to 0 on the way up moves one step, not nine', (tester) async {
    await tester.pumpWidget(_n('19'));
    final h = tester.getSize(find.byType(KRollingNumber)).height;
    var last = _strips(tester)[1];
    await tester.pumpWidget(_n('20'));
    var travel = 0.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = _strips(tester)[1];
      final d = now - last;
      last = now;
      if (d.abs() > h * 5) continue; // the doubled strip re-centres: same digit
      expect(d, lessThanOrEqualTo(0.01), reason: 'the units column rolled down');
      travel += d.abs();
    }
    expect(travel, inInclusiveRange(h * 0.95, h * 1.05));
    await tester.pumpAndSettle();
  });

  testWidgets('large text scales the number instead of shrinking it to fit', (tester) async {
    await tester.pumpWidget(_n('2,181', scale: 2));
    expect(find.descendant(of: find.byType(KRollingNumber), matching: find.byType(FittedBox)), findsNothing);
    final h2 = tester.getSize(find.byType(KRollingNumber)).height;
    await tester.pumpWidget(_n('2,181'));
    await tester.pumpAndSettle(); // the box eases to its new size
    final h1 = tester.getSize(find.byType(KRollingNumber)).height;
    expect(h2, greaterThan(h1 * 1.8));
  });

  testWidgets('in a narrow slot it grows as far as the slot allows, never below normal size', (tester) async {
    Widget slot(double w, double scale) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: SizedBox(width: w, child: Center(child: KRollingNumber('2,181', style: const TextStyle(fontSize: 20)))),
              ),
            ),
          ),
        );
    await tester.pumpWidget(slot(400, 1));
    final normal = tester.getSize(find.byType(KRollingNumber)).width;

    // 2x would need twice the width; the slot only has 1.5x: no overflow,
    // and it fills the slot instead of shrinking back.
    await tester.pumpWidget(slot(normal * 1.5, 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(KRollingNumber)).width, closeTo(normal * 1.5, 1));

    // Narrower than its normal size: it overhangs, never shrinks or breaks.
    await tester.pumpWidget(slot(normal * 0.6, 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(Row).first).width, closeTo(normal, 1));
  });
}
