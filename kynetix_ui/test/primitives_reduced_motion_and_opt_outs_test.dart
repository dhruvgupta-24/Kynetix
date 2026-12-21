import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/ui/k_rolling.dart';
import 'package:kynetix/ui/k_text_morph.dart';
import 'package:kynetix/widgets/k_success_check.dart';

// Reported by the screens: AnimatedSize asserts at the zero duration that
// reduced motion gives (KEaseSize fixes it, and KRollingNumber uses it);
// KSuccessPill's label cut itself with an ellipsis; KTextMorph showed one
// faded line only; KTextAction and KButton always buzzed, even where the
// caller fires its own haptic or the tap is plain navigation.

Widget _app(Widget child, {bool reduced = false, double scale = 1}) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced, textScaler: TextScaler.linear(scale)),
      child: KThemeScope(
        builder: (context, palette) => MaterialApp(home: Scaffold(body: Center(child: child))),
      ),
    );

void main() {
  final haptics = <String>[];
  setUp(() {
    haptics.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
      return null;
    });
  });

  testWidgets('KEaseSize swaps sizes instantly under reduced motion, without asserting', (tester) async {
    Widget box(double h) => _app(KEaseSize(child: SizedBox(width: 50, height: h)), reduced: true);
    await tester.pumpWidget(box(40));
    await tester.pumpWidget(box(90));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getSize(find.byType(KEaseSize)).height, 90);
  });

  testWidgets('KEaseSize eases the size with motion on', (tester) async {
    Widget box(double h) => _app(KEaseSize(child: SizedBox(width: 50, height: h)));
    await tester.pumpWidget(box(40));
    await tester.pumpWidget(box(90));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getSize(find.byType(KEaseSize)).height, inExclusiveRange(40, 90));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(KEaseSize)).height, 90);
  });

  testWidgets('KRollingNumber changes width under reduced motion without asserting', (tester) async {
    Widget n(String t) => _app(KRollingNumber(t, style: const TextStyle(fontSize: 20)), reduced: true);
    await tester.pumpWidget(n('999'));
    await tester.pumpWidget(n('1,000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('1,000'), findsOneWidget);
  });

  testWidgets('KSuccessPill wraps a long label at large text instead of cutting it', (tester) async {
    await tester.pumpWidget(_app(
      const SizedBox(width: 220, child: KSuccessPill(label: 'Saved to your lunch', hold: Duration.zero)),
      scale: 2,
    ));
    await tester.pumpAndSettle();
    final p = tester.renderObject<RenderParagraph>(find.text('Saved to your lunch'));
    expect(p.didExceedMaxLines, isFalse);
    expect(p.size.height, greaterThan(40), reason: 'should wrap to a second line');
    expect(tester.takeException(), isNull);
  });

  testWidgets('KTextMorph wraps and morphs across lines', (tester) async {
    Widget m(String t) => _app(SizedBox(width: 120, child: KTextMorph(t, style: const TextStyle(fontSize: 16))));
    await tester.pumpWidget(m('Breakfast logged at nine'));
    final idle = tester.renderObject<RenderParagraph>(find.text('Breakfast logged at nine'));
    expect(idle.size.height, greaterThan(30), reason: 'one faded line only');
    expect(idle.didExceedMaxLines, isFalse);

    await tester.pumpWidget(m('Breakfast logged at ten'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.hasRunningAnimations, isTrue);
    final morphing = tester.getSize(find.byType(KTextMorph));
    expect(morphing.height, greaterThan(30));
    expect(morphing.width, lessThanOrEqualTo(120));
    await tester.pumpAndSettle();
    expect(find.text('Breakfast logged at ten'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('KTextAction: haptic by default, silent when turned off', (tester) async {
    await tester.pumpWidget(_app(Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        KTextAction('Pick a day', onTap: () {}),
        KTextAction('See history', onTap: () {}, haptic: false),
      ],
    )));
    await tester.tap(find.text('See history'));
    await tester.pumpAndSettle();
    expect(haptics, isEmpty);
    await tester.tap(find.text('Pick a day'));
    await tester.pumpAndSettle();
    expect(haptics, ['HapticFeedbackType.selectionClick']);
  });

  testWidgets('KButton: commit haptic by default, none when the flow fires its own', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        KButton(label: 'Log', onTap: () => taps++),
        KButton(label: 'Finish', haptic: false, onTap: () => taps++),
      ],
    )));
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(haptics, isEmpty);
    await tester.tap(find.text('Log'));
    await tester.pumpAndSettle();
    expect(haptics, ['HapticFeedbackType.lightImpact']);
  });
}
