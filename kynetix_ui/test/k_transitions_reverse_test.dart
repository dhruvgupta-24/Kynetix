import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_transitions.dart';

// Back navigation used to run the forward curves backwards: on a pop the
// leaving page barely moved for most of the run (under 1 px and over 97%
// opaque at 50%), then both pages swapped in the last frames. These tests
// sample the pop and pin real movement from its first frames.

/// The opacity [finder]'s widget is actually painted at: every fade above
/// it multiplied together.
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

const _pop = Duration(milliseconds: 260); // KMotion.page - 40 ms

void main() {
  testWidgets('shared-axis pop moves and fades from its first frames', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      theme: ThemeData(pageTransitionsTheme: kPageTransitions),
      home: const Scaffold(body: Center(child: Text('First'))),
    ));
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Center(child: Text('Second')))),
    );
    await tester.pumpAndSettle();
    final restX = tester.getTopLeft(find.text('Second')).dx;
    expect(_opacityOf(tester, find.text('Second')), 1.0);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(_pop * 0.25);
    final dx25 = tester.getTopLeft(find.text('Second')).dx - restX;
    final top25 = _opacityOf(tester, find.text('Second'));

    await tester.pump(_pop * 0.25);
    final dx50 = tester.getTopLeft(find.text('Second')).dx - restX;
    final top50 = _opacityOf(tester, find.text('Second'));
    final under50 = _opacityOf(tester, find.text('First'));

    expect(dx25, greaterThan(8), reason: 'the leaving page must already be sliding at 25%');
    expect(dx50, greaterThan(16), reason: 'old curves: under 1 px at 50%');
    expect(top25, lessThan(0.6));
    expect(top50, lessThan(0.05), reason: 'old curves: over 97% opaque at 50%');
    expect(under50, greaterThan(0.5), reason: 'the page underneath is back by halfway');

    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    expect(_opacityOf(tester, find.text('First')), 1.0);
  });

  testWidgets('the page underneath shows through while the new one arrives', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      theme: ThemeData(pageTransitionsTheme: kPageTransitions),
      home: const Scaffold(body: Center(child: Text('First'))),
    ));
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Center(child: Text('Second')))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    // The new page arrives with its page colour, both still fading up, so
    // the old page (fading into its own colour) shows through. Before, the
    // new page's colour was opaque from the first frame and hid the old
    // page outright, so its drift and fade were never seen.
    final newPageColour = find.ancestor(of: find.text('Second'), matching: find.byType(ColoredBox)).first;
    expect(_opacityOf(tester, newPageColour), inExclusiveRange(0.0, 1.0));
    expect(_opacityOf(tester, find.text('Second')), inExclusiveRange(0.0, 1.0));
    expect(_opacityOf(tester, find.text('First')), greaterThan(0.0));
    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('Second')), 1.0);
  });

  testWidgets('kRiseRoute: back during the push reverses from where it is', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Text('Base')),
    ));
    nav.currentState!.push(
      kRiseRoute<void>(builder: (_) => const Scaffold(body: Center(child: Text('Editor')))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final before = tester.getTopLeft(find.text('Editor')).dy;

    nav.currentState!.pop();
    await tester.pump(); // the frame the run turns around: no time passes
    final turned = tester.getTopLeft(find.text('Editor')).dy;
    await tester.pump(const Duration(milliseconds: 16));
    final next = tester.getTopLeft(find.text('Editor')).dy;

    // Switching curves mid-run (the old per-frame direction check) jumped
    // the page ~17 px on the turn.
    expect((turned - before).abs(), lessThan(1.0));
    expect((next - turned).abs(), lessThan(12));
    await tester.pumpAndSettle();
    expect(find.text('Editor'), findsNothing);
  });

  testWidgets('kRiseRoute: a pop fades the page out early, not at the end', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Text('Base')),
    ));
    nav.currentState!.push(
      kRiseRoute<void>(builder: (_) => const Scaffold(body: Center(child: Text('Editor')))),
    );
    await tester.pumpAndSettle();
    final restY = tester.getTopLeft(find.text('Editor')).dy;

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(_pop * 0.25);
    expect(tester.getTopLeft(find.text('Editor')).dy - restY, greaterThan(8));
    await tester.pump(_pop * 0.25);
    expect(_opacityOf(tester, find.text('Editor')), lessThan(0.05));
    await tester.pumpAndSettle();
  });
}
