import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_toast.dart';

// A toast swiped away used to fade where the finger left it. It now keeps
// going ~120 px the way it was thrown while it fades. Under reduced motion
// it fades in and out within 120 ms, with no movement.

Widget _app(Widget child, {bool reduced = false}) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced, size: const Size(400, 800)),
      child: MaterialApp(home: Scaffold(body: child)),
    );

Future<BuildContext> _host(WidgetTester tester, {bool reduced = false}) async {
  late BuildContext ctx;
  await tester.pumpWidget(_app(Builder(builder: (c) {
    ctx = c;
    return const SizedBox.expand();
  }), reduced: reduced));
  return ctx;
}

void main() {
  testWidgets('a swipe carries the toast on the way it was thrown', (tester) async {
    final ctx = await _host(tester);
    final closed = showKToast(ctx, 'Swipe me');
    await tester.pumpAndSettle();
    final rest = tester.getCenter(find.text('Swipe me')).dx;

    await tester.timedDrag(find.text('Swipe me'), const Offset(100, 0), const Duration(milliseconds: 200));
    final released = tester.getCenter(find.text('Swipe me')).dx;
    expect(released, greaterThan(rest + 60));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getCenter(find.text('Swipe me')).dx, greaterThan(released + 30),
        reason: 'it should keep going, not fade in place');
    expect(await closed, KToastClose.swipe);
    await tester.pumpAndSettle();
    expect(find.text('Swipe me'), findsNothing);
  });

  testWidgets('reduced motion: fades in and out within 120 ms, never moves', (tester) async {
    final ctx = await _host(tester, reduced: true);
    showKToast(ctx, 'Quiet');
    await tester.pump();
    final at = tester.getCenter(find.text('Quiet'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.getCenter(find.text('Quiet')), at);

    KToaster.hide();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Quiet'), findsNothing);
  });
}
