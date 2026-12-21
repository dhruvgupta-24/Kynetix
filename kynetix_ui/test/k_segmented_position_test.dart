import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_segmented.dart';

// Driven by an outside `position` (a TabController's animation), KSegmented
// never read its own thumb controller, so the lazy controller was first
// created inside dispose() and asserted every time the screen closed
// without a tab change (workout history).

void main() {
  testWidgets('a position-driven KSegmented disposes cleanly without interaction', (tester) async {
    final driver = AnimationController(vsync: const TestVSync(), value: 0, upperBound: 2);
    addTearDown(driver.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: KSegmented<int>(
              segments: const [KSegment(0, 'Week'), KSegment(1, 'Month'), KSegment(2, 'Year')],
              value: 0,
              onChanged: (_) {},
              position: driver,
            ),
          ),
        ),
      ),
    ));
    expect(find.text('Month'), findsOneWidget);

    await tester.pumpWidget(const SizedBox()); // close the screen untouched
    expect(tester.takeException(), isNull);
  });
}
