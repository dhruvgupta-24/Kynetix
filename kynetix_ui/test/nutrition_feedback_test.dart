import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/quick_add_item.dart';
import 'package:kynetix/screens/dashboard_screen.dart';
import 'package:kynetix/screens/day_detail_screen.dart';
import 'package:kynetix/services/persistence_service.dart';
import 'package:kynetix/services/quick_add_service.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/widgets/k_success_check.dart';

// Feedback on the Nutrition screens: one haptic per commit, none for plain
// navigation.

List<String> _recordHaptics(WidgetTester tester) {
  final haptics = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return haptics;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
  });

  setUp(() => dayLogStore.clear());
  tearDown(() => dayLogStore.clear());

  testWidgets('a Quick Add log buzzes once', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    const item = QuickAddItem(id: 'qa-whey', name: 'Whey shake', calories: 130, protein: 25, emoji: '');
    await QuickAddService.instance.saveItem(item);
    addTearDown(() => QuickAddService.instance.deleteItem(item));

    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: DateTime.now())));
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(find.text('Whey shake'), 300, scrollable: find.byType(Scrollable).last);
    await tester.pump(const Duration(milliseconds: 500));

    final haptics = _recordHaptics(tester);
    Finder rowCheck() => find.descendant(
          of: find.byWidgetPredicate((w) => w is Pressable && (w.semanticLabel ?? '').startsWith('Quick add Whey shake')),
          matching: find.byType(KSuccessCheck),
        );
    await tester.tap(find.text('Whey shake'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // No spinner flash: the + turns into a check at once...
    expect(find.byType(KSpinner), findsNothing);
    expect(rowCheck(), findsOneWidget);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // ...and back after ~700 ms.
    expect(rowCheck(), findsNothing);
    expect(haptics, ['HapticFeedbackType.lightImpact']);
    expect(logFor(DateTime.now()).allEntries.map((e) => e.finalSavedInput), contains('Whey shake'));
    await _unmount(tester);
  });

  testWidgets('a meal logged elsewhere joins the list; a swipe delete buzzes once', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(home: DayDetailScreen(date: now)));
    await tester.pump(const Duration(seconds: 1));

    // A meal logged elsewhere (the editor) lands while the page is up.
    logFor(now).add(
      MealSection.lunch,
      MealEntry(
        rawInput: 'rajma chawal',
        finalSavedInput: 'rajma chawal',
        section: MealSection.lunch,
        addedAt: now,
        dayOfWeek: now.weekday,
        parsedFoods: const ['rajma chawal'],
        result: NutritionResult.createCustom(canonicalMeal: 'rajma chawal', calories: 520, protein: 18, source: 'test'),
      ),
    );
    PersistenceService.notifyLogsChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('rajma chawal'), 300, scrollable: find.byType(Scrollable).last);
    await tester.pump(const Duration(milliseconds: 300));

    final haptics = _recordHaptics(tester);
    await tester.drag(find.text('rajma chawal'), const Offset(-600, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(haptics, ['HapticFeedbackType.lightImpact']);
    expect(logFor(now).allEntries, isEmpty);
    expect(find.text('rajma chawal'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('EaseSize steps aside under reduced motion (no zero-length AnimatedSize)', (tester) async {
    var tall = false;
    late StateSetter set;
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: StatefulBuilder(builder: (context, s) {
          set = s;
          return Align(
            alignment: Alignment.topCenter,
            child: EaseSize(count: tall ? 1 : 0, child: SizedBox(height: tall ? 200 : 20, width: 100)),
          );
        }),
      ),
    ));
    expect(find.byType(AnimatedSize), findsNothing);
    set(() => tall = true);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(EaseSize)).height, 200);
  });

  testWidgets('opening the day\'s details ticks once, not twice', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.pump(const Duration(seconds: 2));

    final haptics = _recordHaptics(tester);
    await tester.tap(find.text('Details'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // KTextAction's own selection tick, and nothing from the screen.
    expect(haptics, ['HapticFeedbackType.selectionClick']);
    await _unmount(tester);
  });
}
