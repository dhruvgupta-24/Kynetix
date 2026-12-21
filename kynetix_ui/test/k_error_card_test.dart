import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// KErrorCard used to shake every time it appeared, even for a failure the
// user never acted on. It now appears like any card and shakes only when
// the caller says a tapped retry failed again (`shake`).

Widget _app(Widget child) => KThemeScope(
      builder: (context, palette) => MaterialApp(home: Scaffold(body: Center(child: child))),
    );

double _x(WidgetTester tester) => tester.getTopLeft(find.text('Could not load')).dx;

void main() {
  testWidgets('a passive failure appears without moving', (tester) async {
    await tester.pumpWidget(_app(const KErrorCard(title: 'Could not load', message: 'Check your connection.')));
    final x0 = _x(tester);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pump(const Duration(milliseconds: 80));
    expect(_x(tester), x0);
  });

  testWidgets('a retry that failed again shakes once, then rests where it was', (tester) async {
    Widget card(bool shake) => _app(KErrorCard(
          title: 'Could not load',
          message: 'Check your connection.',
          onRetry: () {},
          shake: shake,
        ));
    await tester.pumpWidget(card(false));
    final rest = _x(tester);

    await tester.pumpWidget(card(true));
    await tester.pump(); // the shake starts after the frame
    var moved = 0.0;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      moved = math.max(moved, (_x(tester) - rest).abs());
    }
    expect(moved, greaterThan(1.0));
    await tester.pumpAndSettle();
    expect(_x(tester), rest);

    // Staying true does not shake again.
    await tester.pumpWidget(card(true));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('reduced motion never moves the card', (tester) async {
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: _app(const KErrorCard(title: 'Could not load', message: 'Try again.', shake: true)),
    ));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
