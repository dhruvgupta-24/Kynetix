import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the number fields of every closed ingredient row in the meal editor.
Future<void> openNumbers(WidgetTester tester) async {
  final closed = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Change the numbers');
  while (closed.evaluate().isNotEmpty) {
    await tester.ensureVisible(closed.first);
    await tester.tap(closed.first);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
}
