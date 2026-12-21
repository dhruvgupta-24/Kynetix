import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// Inside a scroll view a tap shorter than the tap-down delay reports its
// down and up together, so Pressable's release spring started from rest and
// quick taps showed no press at all. Under reduced motion there was no press
// feedback either. Both now show one.

Widget _app(Widget child, {bool reduced = false}) => KThemeScope(
      builder: (context, palette) => MaterialApp(
        builder: (context, c) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: c!,
        ),
        home: Scaffold(body: child),
      ),
    );

double _scaleOf(WidgetTester tester) => tester
    .widget<ScaleTransition>(find.descendant(of: find.byType(Pressable), matching: find.byType(ScaleTransition)))
    .scale
    .value;

void main() {
  testWidgets('a quick tap in a scroll view still shows its press, and fires at once', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(ListView(
      children: [
        Pressable(
          onTap: () => taps++,
          child: const SizedBox(height: 80, width: double.infinity),
        ),
        const SizedBox(height: 2000),
      ],
    )));

    await tester.tap(find.byType(Pressable)); // down and up, no pause
    expect(taps, 1, reason: 'the tap must not wait for the animation');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    expect(_scaleOf(tester), lessThan(0.985), reason: 'the press must be visible on a quick tap');

    await tester.pumpAndSettle();
    expect(_scaleOf(tester), closeTo(1.0, 0.0005));
  });

  testWidgets('a cancelled touch does not flash a press', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(ListView(
      children: [
        Pressable(
          onTap: () => taps++,
          child: const SizedBox(height: 80, width: double.infinity),
        ),
        const SizedBox(height: 2000),
      ],
    )));
    final g = await tester.startGesture(tester.getCenter(find.byType(Pressable)));
    await g.moveBy(const Offset(0, -60)); // becomes a scroll before the tap-down delay
    await g.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    expect(taps, 0);
    expect(_scaleOf(tester), closeTo(1.0, 0.0005));
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion: the press is a tint in the target shape, never a squash', (tester) async {
    await tester.pumpWidget(_app(
      Center(
        child: Pressable(
          onTap: () {},
          borderRadius: KRadius.md,
          child: const SizedBox(width: 120, height: 60),
        ),
      ),
      reduced: true,
    ));
    final pressable = find.byType(Pressable);
    expect(tester.renderObject(pressable), paintsNothing);

    final g = await tester.startGesture(tester.getCenter(pressable));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    final fg = KColor.fg;
    expect(
      tester.renderObject(pressable),
      paints
        ..rrect(
          rrect: KRadius.md.toRRect(Offset.zero & const Size(120, 60)),
          color: fg.withValues(alpha: fg.a * 0.06),
        ),
    );
    expect(_scaleOf(tester), 1.0);

    await g.up();
    await tester.pumpAndSettle();
    expect(tester.renderObject(pressable), paintsNothing);
    expect(_scaleOf(tester), 1.0);
  });
}
