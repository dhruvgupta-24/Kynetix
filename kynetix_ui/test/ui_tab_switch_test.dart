import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/screens/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Switching tabs ran a 220 ms fade with a 40 ms delay and a 0.98 scale on
// two full-screen layers. Tabs are switched all day, so it is now a plain
// cross-fade: opacity only, no delay, KMotion.tab (under 150 ms).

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

Widget _tabs(int index) => MaterialApp(
      home: debugShellTabs(index: index, children: const [
        Center(child: Text('Nutrition tab')),
        Center(child: Text('Train tab')),
      ]),
    );

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  test('the tab token stays under the 150 ms ceiling', () {
    expect(KMotion.tab, lessThan(const Duration(milliseconds: 150)));
  });

  testWidgets('a tab switch is an immediate, opacity-only cross-fade', (tester) async {
    await tester.pumpWidget(_tabs(0));
    await tester.pumpWidget(_tabs(1));
    await tester.pump(const Duration(milliseconds: 16));
    // No delay: the new tab is already coming in on the first frames.
    expect(_opacityOf(tester, find.text('Train tab')), greaterThan(0.2));
    // Opacity only: nothing scales.
    expect(find.byType(ScaleTransition), findsNothing);

    await tester.pump(KMotion.tab);
    expect(tester.hasRunningAnimations, isFalse);
    expect(_opacityOf(tester, find.text('Train tab')), 1.0);
    expect(find.text('Nutrition tab'), findsNothing); // offstage again
  });
}
