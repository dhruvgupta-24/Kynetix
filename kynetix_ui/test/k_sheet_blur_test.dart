import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// A sheet's backdrop blur re-blurred the whole screen on every frame that
// anything animated inside the open sheet. The blur now only runs while
// the sheet moves; at rest the page is just dimmed.

void main() {
  testWidgets('blur while the sheet moves, plain dim once it rests', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(KThemeScope(
      builder: (context, palette) => MaterialApp(
        home: Scaffold(body: Builder(builder: (c) {
          ctx = c;
          return const SizedBox.expand();
        })),
      ),
    ));
    showKSheet<void>(context: ctx, builder: (_) => const SizedBox(height: 300, child: Text('Sheet')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(BackdropFilter), findsOneWidget, reason: 'the blur should track the rise');

    await tester.pumpAndSettle();
    expect(find.text('Sheet'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing, reason: 'a resting sheet must not re-blur the screen');

    Navigator.of(ctx).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(BackdropFilter), findsOneWidget, reason: 'the blur should track the exit');
    await tester.pumpAndSettle();
  });
}
