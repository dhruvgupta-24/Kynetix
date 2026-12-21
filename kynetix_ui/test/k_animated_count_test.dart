import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// KAnimatedCount counted up from 0 on every mount (800 ms), restarted from
// the old target when the value changed mid-count, and a screen reader
// could read a half-counted number. Now the first frame shows the value,
// a change counts from what is on screen, and semantics carry the settled
// value only.

Widget _app(num value) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: KAnimatedCount(value: value, style: const TextStyle(fontSize: 20), suffix: ' kcal', thousandsSeparator: true),
        ),
      ),
    );

int _shown(WidgetTester tester) {
  final t = tester.widget<Text>(find.descendant(of: find.byType(KAnimatedCount), matching: find.byType(Text)));
  return int.parse(t.data!.replaceAll(RegExp(r'[^0-9]'), ''));
}

void main() {
  testWidgets('the first frame shows the value, no count-up', (tester) async {
    await tester.pumpWidget(_app(2181));
    expect(find.text('2,181 kcal'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a change counts from what is on screen, even mid-count', (tester) async {
    await tester.pumpWidget(_app(1000));
    await tester.pumpWidget(_app(2000));
    await tester.pump(const Duration(milliseconds: 60));
    final mid = _shown(tester);
    expect(mid, inExclusiveRange(1000, 2000));

    await tester.pumpWidget(_app(1500)); // retarget mid-count
    await tester.pump();
    // Picks up where it was, never jumps back to the old target (2000).
    expect((_shown(tester) - mid).abs(), lessThan(120));
    await tester.pumpAndSettle();
    expect(find.text('1,500 kcal'), findsOneWidget);
  });

  testWidgets('screen readers get the settled value only', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app(1000));
    await tester.pumpWidget(_app(2000));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.bySemanticsLabel('2,000 kcal'), findsOneWidget);
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('reduced motion jumps to the new value', (tester) async {
    await tester.pumpWidget(MediaQuery(data: const MediaQueryData(disableAnimations: true), child: _app(10)));
    await tester.pumpWidget(MediaQuery(data: const MediaQueryData(disableAnimations: true), child: _app(20)));
    await tester.pump();
    expect(find.text('20 kcal'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
