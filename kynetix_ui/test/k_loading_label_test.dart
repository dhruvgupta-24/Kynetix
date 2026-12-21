import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// KLoadingLabel rebuilt its text and applied an Opacity on every frame of
// its 2.8 s dwell. It now fades with a FadeTransition and rebuilds only
// when the line changes.

void main() {
  setUp(() => KLoaders.debugForceAmbient = true);
  tearDown(() {
    KLoaders.debugForceAmbient = false;
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('lines rotate, but the dwell rebuilds nothing', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(child: KLoadingLabel(messages: ['Reading your logs', 'Checking portions', 'Almost there'])),
      ),
    ));
    expect(find.text('Reading your logs'), findsOneWidget);
    expect(find.byType(Opacity), findsNothing);

    await tester.pump(const Duration(milliseconds: 600)); // past the fade-in
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) => rebuilds++;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    expect(rebuilds, 0, reason: 'something rebuilt every frame of the dwell');

    await tester.pump(const Duration(milliseconds: 2800));
    expect(find.text('Checking portions'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
