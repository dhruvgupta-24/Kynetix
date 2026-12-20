import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/dashboard_screen.dart';

// The weight card's 30 / 90 day switch: a slim track, but each option is a
// full 48dp target with a spoken name and a selected state.

Future<List<int>> _pump(WidgetTester tester, {int value = 30, double scale = 1.0}) async {
  final picked = <int>[];
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: StatefulBuilder(
            builder: (context, setState) => debugRangeToggle(
              value: value,
              onChanged: (d) => setState(() {
                picked.add(d);
                value = d;
              }),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
  return picked;
}

void main() {
  testWidgets('each option is a 48dp target that speaks its range and state', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);

    for (final label in ['30 days', '90 days']) {
      final size = tester.getSize(find.bySemanticsLabel(label));
      expect(size.height, greaterThanOrEqualTo(kMinInteractiveDimension), reason: '$label is too short');
      expect(size.width, greaterThanOrEqualTo(kMinInteractiveDimension), reason: '$label is too narrow');
    }
    expect(
      tester.getSemantics(find.bySemanticsLabel('30 days')),
      isSemantics(
        label: '30 days',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('90 days')),
      isSemantics(label: '90 days', isButton: true, isSelected: false, hasTapAction: true),
    );

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('a tap anywhere in the 48dp target picks the range, with one tick', (tester) async {
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final picked = await _pump(tester);
    final target = tester.getRect(find.bySemanticsLabel('90 days'));
    // Near the target's bottom edge: outside the slim track, inside the 48dp.
    await tester.tapAt(Offset(target.center.dx, target.bottom - 2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(picked, [90]);
    expect(haptics, ['HapticFeedbackType.selectionClick']);
  });

  testWidgets('no overflow at text x2.0', (tester) async {
    await _pump(tester, scale: 2.0);
    expect(tester.takeException(), isNull);
    expect(find.text('30 days'), findsOneWidget);
    expect(find.text('90 days'), findsOneWidget);
  });
}
