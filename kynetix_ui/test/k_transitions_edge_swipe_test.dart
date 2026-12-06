import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_transitions.dart';

void main() {
  testWidgets('KSharedAxisPageTransitionsBuilder supports 1:1 edge drag back without snap-back', (tester) async {
    late Route<dynamic> pushedRoute;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          pageTransitionsTheme: kPageTransitions,
        ),
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    pushedRoute = MaterialPageRoute(
                      builder: (ctx) => Scaffold(
                        appBar: AppBar(title: const Text('Subpage')),
                        body: const Text('Subpage Details'),
                      ),
                    );
                    Navigator.of(context).push(pushedRoute);
                  },
                  child: const Text('Open'),
                ),
              ),
            );
          },
        ),
      ),
    );

    final nav = tester.state<NavigatorState>(find.byType(Navigator));

    // Root route must never start an edge-swipe back gesture.
    final rootGesture = await tester.startGesture(const Offset(10, 300));
    await rootGesture.moveBy(const Offset(350, 0));
    await tester.pump();
    expect(nav.userGestureInProgress, isFalse);
    await rootGesture.up();
    await tester.pumpAndSettle();

    // Tap to open subpage
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Subpage Details'), findsOneWidget);
    final routeAnim = (pushedRoute as ModalRoute<dynamic>).animation!;
    expect(routeAnim.value, equals(1.0));

    // Edge drag from left edge (x=10) slowly to x=120 (< 35% of 800) and release.
    // Route scrubs linearly while held, then cancels and springs back cleanly.
    final gesture = await tester.startGesture(const Offset(10, 300));
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(nav.userGestureInProgress, isTrue);
    expect(routeAnim.value, lessThan(1.0));
    expect(routeAnim.value, greaterThan(0.75));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('Subpage Details'), findsOneWidget);
    expect(routeAnim.value, equals(1.0));
    expect(nav.userGestureInProgress, isFalse);

    // Edge drag past 35% (x=10 dragged by 400px -> ~0.5 progress) and release.
    // Commits pop smoothly from dragged progress toward 0 without snapping to 1.0.
    final gesture2 = await tester.startGesture(const Offset(10, 300));
    await gesture2.moveBy(const Offset(400, 0));
    await tester.pump();
    final progressAtRelease = routeAnim.value;
    expect(progressAtRelease, lessThan(0.65));
    await gesture2.up();
    await tester.pump(const Duration(milliseconds: 16));
    expect(routeAnim.value, lessThanOrEqualTo(progressAtRelease));
    await tester.pumpAndSettle();

    expect(find.text('Subpage Details'), findsNothing);
    expect(find.text('Open'), findsOneWidget);
    expect(nav.userGestureInProgress, isFalse);
  });

  testWidgets('PopScope(canPop: false) blocks edge-swipe pop', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(pageTransitionsTheme: kPageTransitions),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const PopScope(
                      canPop: false,
                      child: Scaffold(body: Text('Guarded')),
                    ),
                  ),
                );
              },
              child: const Text('Push'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Push'));
    await tester.pumpAndSettle();
    expect(find.text('Guarded'), findsOneWidget);

    final gesture = await tester.startGesture(const Offset(10, 300));
    await gesture.moveBy(const Offset(420, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('Guarded'), findsOneWidget);
  });
}
