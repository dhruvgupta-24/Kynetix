import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/widgets/k_success_check.dart';

// KButton without an icon jumped its label 13 px the frame the spinner
// appeared; the leading slot now eases its width. KSuccessPill accepts a
// zero hold, and a tap or a back press finishes it at once.

Widget _app(Widget child) => KThemeScope(
      builder: (context, palette) => MaterialApp(home: Scaffold(body: Center(child: child))),
    );

void main() {
  testWidgets('the label slides over when the spinner arrives, no jump', (tester) async {
    Widget button(bool loading) => _app(KButton(label: 'Save meal', loading: loading, onTap: () {}));
    await tester.pumpWidget(button(false));
    final x0 = tester.getTopLeft(find.text('Save meal')).dx;
    await tester.pumpWidget(button(true));
    await tester.pump(const Duration(milliseconds: 16));
    final x1 = tester.getTopLeft(find.text('Save meal')).dx;
    await tester.pumpAndSettle();
    final x2 = tester.getTopLeft(find.text('Save meal')).dx;
    final total = (x2 - x0).abs();
    expect(total, greaterThan(8));
    expect((x1 - x0).abs(), lessThan(total * 0.6), reason: 'the label jumped in one frame');
  });

  testWidgets('a zero hold is fine and finishes after the draw', (tester) async {
    var finished = 0;
    await tester.pumpWidget(_app(KSuccessPill(hold: Duration.zero, onFinished: () => finished++)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(finished, 1);
  });

  testWidgets('a tap finishes the moment at once, once', (tester) async {
    var finished = 0;
    await tester.pumpWidget(_app(KSuccessPill(onFinished: () => finished++)));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byType(KSuccessPill));
    expect(finished, 1);
    await tester.pumpAndSettle();
    expect(finished, 1);
  });

  testWidgets('back while the caller holds the route finishes it at once', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    Object? result;
    await tester.pumpWidget(KThemeScope(
      builder: (context, palette) => MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('Home'))),
    ));
    nav.currentState!.push(MaterialPageRoute<Object?>(
      builder: (ctx) => PopScope(
        canPop: false,
        child: Scaffold(
          body: Center(
            child: KSuccessPill(onFinished: () => Navigator.of(ctx).pop('logged')),
          ),
        ),
      ),
    )).then((r) => result = r);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 40)); // mid-moment
    await nav.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(result, 'logged');
    expect(find.text('Home'), findsOneWidget);
  });
}
