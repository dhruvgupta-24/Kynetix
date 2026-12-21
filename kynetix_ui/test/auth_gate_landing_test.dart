import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/screens/auth_gate.dart';

// Cold start: the native launch intro lifts when the gate has landed on a
// real screen (appLanded). It used to land as soon as the outer gate showed
// the signed-in gate, which was still on its own loader, and the gate's
// cross-fade sat on its first frame under the intro (the app's tickers are
// paused there), so the intro faded onto empty ground and the app faded in
// after it. Now only the innermost gate lands, and until the intro lifts
// the gate swaps at once: one fade, wordmark to drawn screen.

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

Widget _host(Widget gate) => KThemeScope(builder: (context, palette) => MaterialApp(home: gate));

const _loader = Text('Loading', key: ValueKey('loader'));
const _app = Text('Today', key: ValueKey('app'));

void main() {
  setUp(() {
    appLanded.value = false;
    introRevealed.value = false;
  });

  testWidgets('cold start: the screen is drawn the frame it lands, then the intro may lift', (tester) async {
    await tester.pumpWidget(_host(debugGateSwitcher(destination: false, child: _loader)));
    expect(appLanded.value, isFalse);

    await tester.pumpWidget(_host(debugGateSwitcher(destination: true, child: _app)));
    // No fade parked on its first frame: fully drawn in the landing frame.
    expect(_opacityOf(tester, find.text('Today')), 1.0);
    expect(find.text('Loading'), findsNothing);
    expect(appLanded.value, isTrue);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('slow init: a gate still on its loader never lands the app', (tester) async {
    // The signed-in gate (a nested gate) and its loader are not destinations.
    await tester.pumpWidget(_host(debugGateSwitcher(destination: false, child: _loader)));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(appLanded.value, isFalse);

    await tester.pumpWidget(_host(debugGateSwitcher(destination: true, child: _app)));
    expect(appLanded.value, isTrue);
    expect(_opacityOf(tester, find.text('Today')), 1.0);
  });

  testWidgets('after the intro has lifted, gate changes cross-fade', (tester) async {
    introRevealed.value = true;
    await tester.pumpWidget(_host(debugGateSwitcher(destination: false, child: _loader)));
    await tester.pumpWidget(_host(debugGateSwitcher(destination: true, child: _app)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_opacityOf(tester, find.text('Today')), inExclusiveRange(0.0, 1.0));
    // The old surface leaves at once (a signed-out shell must not rebuild).
    expect(find.text('Loading'), findsNothing);
    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('Today')), 1.0);
  });

  testWidgets('Paper theme: the intro lifts onto the drawn screen, not bare paper', (tester) async {
    KThemeController.instance.value = ThemeMode.light;
    addTearDown(() => KThemeController.instance.value = ThemeMode.dark);

    await tester.pumpWidget(_host(debugGateSwitcher(destination: false, child: _loader)));
    await tester.pumpWidget(_host(debugGateSwitcher(destination: true, child: _app)));
    final ground = tester.widget<ColoredBox>(
      find.ancestor(of: find.text('Today'), matching: find.byType(ColoredBox)).first,
    );
    expect(ground.color, KPalette.light.bg);
    expect(_opacityOf(tester, find.text('Today')), 1.0);
    expect(appLanded.value, isTrue);
  });
}
