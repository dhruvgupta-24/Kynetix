import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The dock's tabs spoke their names but had no tap action (their semantics
// excluded the Pressable underneath without re-exposing its tap), so a
// screen reader or switch user could hear a tab and not open it.

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('every dock tab is a button a screen reader can activate', (tester) async {
    final semantics = tester.ensureSemantics();
    final opened = <int>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(bottomNavigationBar: debugShellDock(currentIndex: 0, onTap: opened.add, action: () {})),
    ));
    await tester.pump(const Duration(milliseconds: 600));

    const labels = ['Nutrition', 'Train', 'Kyno', 'Profile'];
    for (var i = 0; i < labels.length; i++) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(labels[i])),
        isSemantics(isButton: true, hasTapAction: true, isSelected: i == 0),
        reason: '${labels[i]} has no tap action',
      );
    }

    tester.semantics.tap(find.semantics.byLabel('Kyno'));
    tester.semantics.tap(find.semantics.byLabel('Profile'));
    expect(opened, [2, 3]);
    semantics.dispose();
  });
}
