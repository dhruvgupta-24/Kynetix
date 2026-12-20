import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The dock's open tab is an ink pill with its name. At large text sizes the
// name must never be clipped and nothing may overflow: the pill grows to fit
// it, or (when even that can't fit) the tab shows its icon and the name moves
// to a long-press tooltip. Every tab keeps its spoken name either way.

const _labels = ['Nutrition', 'Train', 'Kyno', 'Profile'];

Future<void> _pumpDock(
  WidgetTester tester, {
  required int tab,
  required double scale,
  required double width,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        bottomNavigationBar: debugShellDock(
          currentIndex: tab,
          // Nutrition carries the round "+" beside the island, as in the app.
          action: tab == 0 ? () {} : null,
        ),
      ),
    ),
  );
  // Fixed pumps, not pumpAndSettle: the Kyno mark breathes on its own clock.
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  for (final width in [320.0, 360.0, 411.0, 900.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('dock at ${width.toInt()}dp, text x$scale: no overflow, no clipped name', (tester) async {
        final semantics = tester.ensureSemantics();
        for (var tab = 0; tab < _labels.length; tab++) {
          await _pumpDock(tester, tab: tab, scale: scale, width: width);
          expect(tester.takeException(), isNull, reason: 'tab $tab threw while laying out');

          // Every tab still speaks its name.
          for (final l in _labels) {
            expect(find.bySemanticsLabel(l), findsOneWidget, reason: '"$l" lost its label (tab $tab)');
          }

          final name = _labels[tab];
          final shown = find.text(name);
          if (shown.evaluate().isNotEmpty) {
            // Shown in full: inside its slot, on one line, not cut.
            final slot = tester.getRect(find.bySemanticsLabel(name));
            final text = tester.getRect(shown);
            expect(text.left >= slot.left - 0.01 && text.right <= slot.right + 0.01, isTrue,
                reason: '"$name" ($text) spills out of its pill ($slot)');
            expect(text.top >= slot.top - 0.01 && text.bottom <= slot.bottom + 0.01, isTrue,
                reason: '"$name" is taller than its pill');
            expect(tester.renderObject<RenderParagraph>(shown).didExceedMaxLines, isFalse);
          } else {
            // Too long for this screen at this size: icon only, and the
            // name is one long press away.
            expect(
              find.byWidgetPredicate((w) => w is Tooltip && w.message == name),
              findsOneWidget,
              reason: '"$name" is hidden with no way to read it',
            );
          }
        }
        semantics.dispose();
      });
    }
  }

  testWidgets('wide screen at text x2.0 keeps the open name on the pill', (tester) async {
    await _pumpDock(tester, tab: 0, scale: 2.0, width: 900);
    expect(find.text('Nutrition'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
  });

  testWidgets('at text x1.0 the island keeps its usual icon slots', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpDock(tester, tab: 1, scale: 1.0, width: 411);
    expect(find.text('Train'), findsOneWidget);
    // Inactive tabs keep the 54dp slot the dock had before text sizing.
    for (final l in ['Nutrition', 'Kyno', 'Profile']) {
      expect(tester.getSize(find.bySemanticsLabel(l)).width, moreOrLessEquals(54.0));
    }
    semantics.dispose();
  });

  testWidgets('a hidden name shows on long press', (tester) async {
    // Profile's name is too wide for a 360dp island at x2.0 in the test font.
    await _pumpDock(tester, tab: 3, scale: 2.0, width: 360);
    expect(find.text('Profile'), findsNothing);
    await tester.longPress(find.byWidgetPredicate((w) => w is Tooltip && w.message == 'Profile'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Profile'), findsOneWidget);
    // Let the tooltip's dismiss timer run out before the test ends.
    await tester.pump(const Duration(seconds: 2));
  });
}
