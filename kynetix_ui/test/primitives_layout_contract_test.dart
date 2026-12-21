import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_loaders.dart';
import 'package:kynetix/ui/k_rolling.dart';

// Layout contracts the shared primitives must keep wherever a screen puts
// them. Each of these broke once when two changes met on one screen.

Widget _app(Widget child, {double textScale = 1}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: const Size(360, 780), textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: child),
      ),
    );

void main() {
  group('KRollingNumber', () {
    for (final scale in [1.0, 2.0]) {
      testWidgets('sits under IntrinsicHeight (equal-height wells) at ${scale}x text', (tester) async {
        await tester.pumpWidget(_app(
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: ColoredBox(color: Colors.black12, child: KRollingNumber('12', style: const TextStyle(fontSize: 28)))),
                const SizedBox(width: 8),
                Expanded(child: Column(children: [KRollingNumber('1,240', style: const TextStyle(fontSize: 28)), const Text('kg')])),
              ],
            ),
          ),
          textScale: scale,
        ));
        expect(tester.takeException(), isNull);
        final wells = tester.getSize(find.byType(IntrinsicHeight));
        expect(wells.height, greaterThan(28 * scale), reason: 'the row is as tall as its tallest well');
      });
    }

    testWidgets('sits in a baseline-aligned Row next to its unit', (tester) async {
      await tester.pumpWidget(_app(
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [KRollingNumber('2,435', style: const TextStyle(fontSize: 40)), const Text(' kcal')],
        ),
      ));
      expect(tester.takeException(), isNull);
    });
  });

  group('KSkeletonSwitcher as a page body (fill)', () {
    testWidgets('cross-fades a full-page skeleton out under the content, with no unbounded height', (tester) async {
      Widget page(bool loading) => _app(
            KSkeletonSwitcher(
              fill: true,
              loading: loading,
              delay: Duration.zero,
              minShown: Duration.zero,
              skeleton: Scaffold(body: ListView(children: const [SizedBox(height: 900)])),
              child: CustomScrollView(slivers: [SliverList.list(children: const [SizedBox(height: 1200, child: Text('content'))])]),
            ),
          );
      await tester.pumpWidget(page(true));
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpWidget(page(false));
      // Mid cross-fade: the outgoing skeleton is still laid out.
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('content'), findsOneWidget);
      final body = tester.getSize(find.byType(Scaffold).first).height;
      expect(tester.getSize(find.byType(CustomScrollView)).height, body, reason: 'the page fills its body');
    });
  });
}
