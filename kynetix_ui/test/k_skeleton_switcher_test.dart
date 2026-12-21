import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// Skeletons flashed: a load that finished in 80 ms still showed a skeleton
// for a frame or two. KSkeletonSwitcher now waits 200 ms before showing
// one, keeps it at least 400 ms once shown, and eases the size change.

double _opacityOf(WidgetTester tester, Finder finder) {
  var o = 1.0;
  RenderObject? r = tester.renderObject(finder);
  while (r != null) {
    if (r is RenderAnimatedOpacity) o *= r.opacity.value;
    if (r is RenderOpacity) o *= r.opacity;
    r = r.parent;
  }
  return o;
}

Widget _app(bool loading) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: KSkeletonSwitcher(
            loading: loading,
            skeleton: const KShimmerBox(key: ValueKey('bones'), width: 200, height: 80),
            child: const SizedBox(width: 200, height: 40, child: Text('Ready')),
          ),
        ),
      ),
    );

void main() {
  testWidgets('a fast load never shows the skeleton', (tester) async {
    await tester.pumpWidget(_app(true));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_opacityOf(tester, find.byKey(const ValueKey('bones'))), 0.0);
    await tester.pumpWidget(_app(false));
    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsOneWidget);
    expect(find.byKey(const ValueKey('bones')), findsNothing);
  });

  testWidgets('a slow load shows the skeleton after 200 ms and keeps it 400 ms', (tester) async {
    await tester.pumpWidget(_app(true));
    await tester.pump(const Duration(milliseconds: 210));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_opacityOf(tester, find.byKey(const ValueKey('bones'))), 1.0);

    // Data lands ~310 ms after the skeleton appeared (at 200 ms): the
    // skeleton stays until it has been up 400 ms.
    await tester.pumpWidget(_app(false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Ready'), findsNothing);
    expect(_opacityOf(tester, find.byKey(const ValueKey('bones'))), 1.0);

    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsOneWidget);
    expect(find.byKey(const ValueKey('bones')), findsNothing);
  });

  testWidgets('the size eases from skeleton to content', (tester) async {
    await tester.pumpWidget(_app(true));
    await tester.pump(const Duration(milliseconds: 210));
    await tester.pump(const Duration(milliseconds: 500));
    final skeletonH = tester.getSize(find.byType(KSkeletonSwitcher)).height;
    await tester.pumpWidget(_app(false));
    await tester.pump(const Duration(milliseconds: 60));
    final mid = tester.getSize(find.byType(KSkeletonSwitcher)).height;
    await tester.pumpAndSettle();
    final contentH = tester.getSize(find.byType(KSkeletonSwitcher)).height;
    expect(skeletonH, 80);
    expect(contentH, 40);
    expect(mid, inExclusiveRange(contentH, skeletonH));
  });

  testWidgets('no timer outlives the widget', (tester) async {
    await tester.pumpWidget(_app(true));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(const SizedBox());
  });
}
