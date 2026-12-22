import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/screens/dashboard_screen.dart' show FuelLabel, nutritionQualityNotes;
import 'package:kynetix/services/coach_service.dart';
import 'package:kynetix/services/day_fuel.dart';
import 'package:kynetix/services/nutrition_target_engine.dart';
import 'package:kynetix/widgets/fast_dial.dart';
import 'package:kynetix/widgets/log_meal_tiles.dart';

MealEntry _meal(double kcal, double protein, DateTime at) => MealEntry(
      rawInput: 'thali',
      finalSavedInput: 'thali',
      section: MealSection.lunch,
      addedAt: at,
      dayOfWeek: at.weekday,
      parsedFoods: const ['thali'],
      result: NutritionResult.createCustom(canonicalMeal: 'thali', calories: kcal, protein: protein, source: 'test'),
    );

void main() {
  test('the coach line quotes the protein the rings print', () {
    // Each row rounds up to 11; the raw sum rounds to 43, the rows add to 44.
    final now = DateTime(2026, 12, 22, 19);
    final log = DayLog();
    for (var i = 0; i < 4; i++) {
      log.add(MealSection.lunch, _meal(100, 10.6, now));
    }
    expect(displayProtein(log), 44);
    const target = DayTarget(calories: 2500, protein: 137, isTrainingDay: true, label: 'x', note: '');
    final lines = CoachService.instance.insightsForDay(log, target, now: now).map((i) => '${i.message} ${i.actionHint}').join(' ');
    expect(lines, isNot(contains('42 g')));
    expect(lines, isNot(contains('43 g')));
    expect(lines, contains('44 g'));
  });

  test('a barely logged day is not called early, whatever the hour', () {
    final log = DayLog()..add(MealSection.lunch, _meal(300, 12, DateTime(2026, 12, 22, 23)));
    final notes = nutritionQualityNotes(log, targetCal: 2500, targetPro: 137).join(' ');
    expect(notes, isNot(contains('Early in the day')));
  });

  group('fasting dial', () {
    test('midnight is the top, noon the bottom', () {
      expect(dialTurn(DateTime(2026, 1, 1)), 0);
      expect(dialTurn(DateTime(2026, 1, 1, 12)), 0.5);
      expect(dialTurn(DateTime(2026, 1, 1, 18, 30)), closeTo(18.5 / 24, 1e-9));
    });

    testWidgets('draws before, during, past the end, and for more than a day', (tester) async {
      final start = DateTime(2026, 12, 22, 20);
      for (final (hours, at, running) in [(16, 0, false), (16, 5, true), (16, 40, true), (36, 30, true)]) {
        await tester.pumpWidget(MaterialApp(
          home: Center(
            child: FastDial(
              start: start,
              end: start.add(Duration(hours: hours)),
              now: start.add(Duration(hours: at)),
              size: hours == 36 ? 52 : 220,
              running: running,
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  });

  testWidgets('tapping the rings asks about protein, and they come back by themselves', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: FuelLabel(title: 'Fuel', consumedCal: 415, targetCal: 2520, consumedPro: 44, targetPro: 137),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('kcal left'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('kcal left')));
    await tester.pumpAndSettle();
    expect(find.text('g protein left'), findsOneWidget);
    // What is spoken never depends on the tap.
    expect(find.bySemanticsLabel(RegExp('2,105 kcal left.*93 grams left')), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('kcal left'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the log tiles say what they do, act once, and rest after their play', (tester) async {
    final taps = <String>[];
    Widget host({bool still = false, double scale = 1, double width = 412}) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 900), disableAnimations: still, textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: width,
                  child: LogMealTiles(
                    key: UniqueKey(),
                    onSnap: () => taps.add('snap'),
                    onDescribe: () => taps.add('describe'),
                    onScan: () => taps.add('scan'),
                  ),
                ),
              ),
            ),
          ),
        );
    await tester.pumpWidget(host());
    // Usable while it plays.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Snap a meal'));
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.tap(find.text('Describe it'));
    await tester.tap(find.text('Scan a barcode'));
    await tester.pumpAndSettle();
    expect(taps, ['snap', 'describe', 'scan']);
    expect(find.bySemanticsLabel(RegExp('^Scan a barcode')), findsOneWidget);
    expect(find.textContaining('2 roti, dal', findRichText: true), findsOneWidget);

    await tester.pumpWidget(host(still: true));
    await tester.pump();
    expect(find.textContaining('2 roti, dal', findRichText: true), findsOneWidget, reason: 'finished at once');

    await tester.pumpWidget(host(scale: 2, width: 320));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

}
