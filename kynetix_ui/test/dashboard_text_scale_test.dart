import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/quick_add_item.dart';
import 'package:kynetix/screens/app_shell.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/services/quick_add_service.dart';
import 'package:kynetix/services/workout_service.dart';

// The Nutrition tab at text size 2.0 on a narrow phone: real words wrap,
// nothing is cut with an ellipsis or a fade, nothing is shrunk to fit,
// and nothing overflows.

NutrientRange _r(double v) => NutrientRange(min: v, max: v);

MealEntry _meal(String text, double kcal, DateTime at) => MealEntry(
      rawInput: text,
      finalSavedInput: text,
      section: MealSection.lunch,
      addedAt: at,
      dayOfWeek: at.weekday,
      parsedFoods: [text],
      result: NutritionResult.createCustom(canonicalMeal: text, calories: kcal, protein: 22, source: 'test'),
    );

const _longMeal = 'Two roti with dal makhani, paneer bhurji, a bowl of curd and a big plate of salad';
const _longQuick = 'Overnight oats with whey, banana and peanut butter';

void _expectNoCut(WidgetTester tester, Finder text) {
  for (final t in tester.widgetList<Text>(text)) {
    expect(t.maxLines, isNull, reason: '"${t.data}" is limited to ${t.maxLines} lines');
    expect(t.overflow, anyOf(isNull, TextOverflow.clip), reason: '"${t.data}" is cut');
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('text size 2.0 on a 320 dp phone: wraps, never cuts or overflows', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(960, 2400);
    tester.view.devicePixelRatio = 3.0;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final now = DateTime.now();
    logFor(now).add(MealSection.lunch, _meal(_longMeal, 640, DateTime(now.year, now.month, now.day, 13)));
    const quick = QuickAddItem(id: 'qa-oats', name: _longQuick, calories: 480, protein: 32, emoji: '');
    await QuickAddService.instance.saveItem(quick);
    addTearDown(() => QuickAddService.instance.deleteItem(quick));

    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);

    final page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

    // The meals card lists what was eaten in full. Scrolled down, the compact
    // top bar is on screen too.
    await tester.scrollUntilVisible(find.text(_longMeal), 300, scrollable: page);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(find.text(_longMeal), findsOneWidget);
    _expectNoCut(tester, find.text(_longMeal));
    expect(find.bySemanticsLabel(RegExp(r'Back to top$')), findsOneWidget);

    // Bento tiles: labels, values and lines of context are never cut.
    await tester.scrollUntilVisible(find.text('Steps'), 300, scrollable: page);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    for (final s in ['Steps', 'Fasting', 'Weight']) {
      _expectNoCut(tester, find.text(s));
    }

    // The + sheet's one-tap pills wrap a long name.
    AppShell.addMealAction.value!();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.text(_longQuick), findsOneWidget);
    _expectNoCut(tester, find.text(_longQuick));

    semantics.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
