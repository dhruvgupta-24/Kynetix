import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/barcode_product.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/screens/add_meal_screen.dart';
import 'package:kynetix/screens/barcode_scanner_screen.dart';
import 'package:kynetix/screens/meal_camera_screen.dart';
import 'package:kynetix/services/barcode_food_service.dart';
import 'package:kynetix/services/barcode_user_products.dart';
import 'package:kynetix/services/meal_photo_service.dart';
import 'package:kynetix/services/mock_estimation_service.dart' show NutrientRange;
import 'package:kynetix/widgets/barcode_product_sheet.dart';

import 'support/open_numbers.dart';

// The capture flows (editor, product sheet, scanner, meal camera) feel
// finished: one haptic per commit, a "Logged" face that never makes you
// wait, rows that leave and come back with Undo, hand-offs that never flash
// the page behind, and labels that wrap at large text.

const _parleDoc = <String, dynamic>{
  'code': '8901719134845',
  'product_name': 'Parle-G Biscuit',
  'brands': 'Parle',
  'quantity': '40 g',
  'serving_quantity': 15,
  'nutriments': {
    'energy-kcal_100g': 448.0,
    'proteins_100g': 7.0,
    'carbohydrates_100g': 78.4,
    'fat_100g': 11.8,
  },
};

NutrientRange _r(double v) => NutrientRange(min: v, max: v);

NutritionItem _item(String name, double kcal, double protein, {double fat = 6}) => NutritionItem(
      name: name,
      quantity: 1,
      unit: 'serving',
      estimated: false,
      mode: EstimationMode.directQuantity,
      calories: _r(kcal),
      protein: _r(protein),
      carbohydrates: _r(20),
      fat: _r(fat),
      fiber: _r(2),
    );

NutritionResult _meal(String text, List<NutritionItem> items) => NutritionResult(
      canonicalMeal: text,
      items: items,
      calories: _r(items.fold(0.0, (a, i) => a + i.calories.mid)),
      protein: _r(items.fold(0.0, (a, i) => a + i.protein.mid)),
      confidence: 0.9,
      warnings: const [],
      source: 'ai',
      createdAt: DateTime(2026, 12, 21),
    );

void main() {
  final date = DateTime(2026, 12, 21);
  // A valid 1x1 PNG, so Image.memory decodes in tests.
  final png = Uint8List.fromList(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='));

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dayLogStore.clear();
    BarcodeScannerScreen.debugCameraEnabled = false;
    MealCameraScreen.debugCameraEnabled = false;
    BarcodeUserProducts.instance.userIdOverride = () => 'capture-user';
  });

  tearDown(() {
    BarcodeScannerScreen.debugCameraEnabled = true;
    MealCameraScreen.debugCameraEnabled = true;
    MealCameraScreen.debugPickPhoto = null;
    MealPhotoService.instance.invokeOverride = null;
    BarcodeFoodService.instance.client = null;
    BarcodeUserProducts.instance.userIdOverride = null;
  });

  Future<void> frames(WidgetTester tester, [int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Every haptic fired while the test runs, by type.
  List<String> recordHaptics(WidgetTester tester) {
    final out = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') out.add(call.arguments as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    return out;
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  /// A page with an "open" button that runs [open] and keeps what it returns.
  Future<List<Object?>> host(
    WidgetTester tester,
    Future<Object?> Function(BuildContext) open, {
    double textScale = 1.0,
  }) async {
    phone(tester);
    final results = <Object?>[];
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () async => results.add(await open(context)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await frames(tester);
    return results;
  }

  Future<List<Object?>> openEditor(WidgetTester tester, NutritionResult meal, {double textScale = 1.0}) => host(
        tester,
        (context) => Navigator.of(context).push<Object?>(MaterialPageRoute(
          builder: (_) => AddMealScreen(section: MealSection.lunch, date: date, initialResult: meal),
        )),
        textScale: textScale,
      );

  Finder field(String text) => find.byWidgetPredicate(
      (w) => w is TextField && w.controller != null && w.controller!.text == text);

  Future<void> tapLogAndWaitForCheck(WidgetTester tester) async {
    await tester.tap(find.text('Log meal'));
    for (var i = 0; i < 20 && find.text('Logged').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Logged'), findsOneWidget, reason: 'the button turned into its Logged face');
  }

  group('the Logged moment', () {
    testWidgets('closes right after the check draws, with one haptic', (tester) async {
      final results = await openEditor(tester, _meal('zqx dal', [_item('zqx dal', 180, 9)]));
      final haptics = recordHaptics(tester);
      await tapLogAndWaitForCheck(tester);
      // The check draws in 300 ms and the label settles 60 ms later. The old
      // 420 ms hold would still be showing here.
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(results.single, isA<MealEntry>());
      expect(haptics, ['HapticFeedbackType.lightImpact'], reason: 'the Log button commit, once');
      expect(logFor(date).entriesFor(MealSection.lunch), hasLength(1));
    });

    testWidgets('a tap ends it at once and the editor pops only once', (tester) async {
      final results = await openEditor(tester, _meal('zqx dal', [_item('zqx dal', 180, 9)]));
      await tapLogAndWaitForCheck(tester);
      await tester.tapAt(const Offset(540, 400));
      await tester.pump();
      expect(results.single, isA<MealEntry>(), reason: 'closed without waiting for the draw');
      await frames(tester);
      expect(find.text('open'), findsOneWidget, reason: 'the page behind is still there');
      expect(find.byType(AddMealScreen), findsNothing);
      expect(results, hasLength(1));
    });

    testWidgets('back ends it at once and still hands back the entry', (tester) async {
      final results = await openEditor(tester, _meal('zqx dal', [_item('zqx dal', 180, 9)]));
      await tapLogAndWaitForCheck(tester);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(results.single, isA<MealEntry>());
      await frames(tester);
      expect(find.text('open'), findsOneWidget);
    });
  });

  group('ingredient rows', () {
    testWidgets('a removed row leaves, and Undo brings it back with its numbers', (tester) async {
      final semantics = tester.ensureSemantics();
      await openEditor(tester, _meal('zqx dal, zqx rice', [_item('zqx dal', 180, 9), _item('zqx rice', 200, 4)]));
      expect(find.bySemanticsLabel('380 kcal'), findsOneWidget);

      // The person's own number on the row about to go.
      await openNumbers(tester);
      await tester.enterText(field('180'), '222');
      await tester.pump();
      expect(find.bySemanticsLabel('422 kcal'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove ingredient').first);
      await tester.pump();
      expect(find.bySemanticsLabel('200 kcal'), findsOneWidget, reason: 'out of the totals at once');
      await frames(tester, 4);
      expect(field('zqx dal'), findsNothing, reason: 'gone from the screen');
      expect(find.text('Removed zqx dal.'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await frames(tester, 4);
      expect(field('zqx dal'), findsOneWidget);
      expect(field('222'), findsOneWidget, reason: 'its edited number came back too');
      expect(find.bySemanticsLabel('422 kcal'), findsOneWidget);
      expect(
        tester.getTopLeft(field('zqx dal')).dy,
        lessThan(tester.getTopLeft(field('zqx rice')).dy),
        reason: 'back where it was',
      );
      semantics.dispose();
    });

    testWidgets('an extra joins under the rows without resetting their edits', (tester) async {
      await openEditor(tester, _meal('2 roti, zqx dal', [_item('roti', 200, 6), _item('zqx dal', 180, 9)]));
      await openNumbers(tester);
      await tester.enterText(field('180'), '222');
      await tester.pump();
      expect(find.text('Your numbers'), findsOneWidget);

      final ghee = find.textContaining('1 tsp ghee');
      await tester.ensureVisible(ghee);
      await tester.tap(ghee);
      await frames(tester, 6);

      expect(field('1 tsp ghee'), findsOneWidget, reason: 'one more row');
      expect(field('222'), findsOneWidget);
      expect(find.text('Your numbers'), findsOneWidget, reason: 'the edited row is the same row, still edited');
    });

    testWidgets('at text size 2.0 the editor lays out and the totals wrap, uncut', (tester) async {
      await openEditor(
        tester,
        _meal('zqx dal, zqx rice', [_item('zqx dal', 180, 9), _item('zqx rice', 200, 4)]),
        textScale: 2.0,
      );
      expect(tester.takeException(), isNull);
      final unit = find.text('g protein');
      expect(unit, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(unit).didExceedMaxLines, isFalse);
    });

    testWidgets('reduced motion: removing a row is instant and nothing asserts', (tester) async {
      phone(tester);
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: AddMealScreen(
          section: MealSection.lunch,
          date: date,
          // Totals keep their digit count when the dal goes: KRollingNumber's
          // own AnimatedSize (a shared primitive) still asserts at zero
          // duration when a number changes width.
          initialResult: _meal('zqx dal, zqx rice', [
            _item('zqx dal', 180, 12),
            _item('zqx rice', 200, 14, fat: 10),
          ]),
        ),
      ));
      await tester.pump();
      await openNumbers(tester);
      await tester.tap(find.byTooltip('Remove ingredient').first);
      await tester.pump();
      await tester.pump();
      expect(field('zqx dal'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('product sheet', () {
    BarcodeProduct pack({String? name}) {
      final doc = Map<String, dynamic>.of(_parleDoc);
      if (name != null) doc['product_name'] = name;
      return BarcodeFoodService.parseProduct(doc)!;
    }

    testWidgets('a swipe down while Logged plays still reports the logged entry', (tester) async {
      final results = await host(
        tester,
        (context) => showBarcodeProductSheet(context, product: pack(), date: date, section: MealSection.breakfast),
      );
      await tester.ensureVisible(find.text('Log 40 g to Breakfast'));
      await tester.tap(find.text('Log 40 g to Breakfast'));
      await tester.pump();
      expect(find.text('Logged'), findsOneWidget);
      // What a drag-dismiss does: pop the sheet with no value.
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await frames(tester, 4);
      final r = results.single as BarcodeSheetResult?;
      expect(r?.action, BarcodeSheetAction.logged);
      expect(r?.entry, isNotNull);
    });

    testWidgets('a long product name wraps in full at text size 2.0', (tester) async {
      const name = 'Parle-G Gold Biscuits with the Goodness of Milk and Wheat, Family Pack of Twelve';
      await host(
        tester,
        (context) => showBarcodeProductSheet(context, product: pack(name: name), date: date, section: MealSection.breakfast),
        textScale: 2.0,
      );
      final title = find.text(name);
      expect(title, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('scanner flow', () {
    testWidgets('typing a code and logging buzzes once per commit, nothing extra', (tester) async {
      BarcodeFoodService.instance.client = MockClient(
        (_) async => http.Response(jsonEncode({'status': 1, 'product': _parleDoc}), 200),
      );
      final results = await host(tester, (context) => openBarcodeFlow(context, date: date, section: MealSection.lunch));
      final haptics = recordHaptics(tester);
      await tester.tap(find.text('Type the code'));
      await frames(tester);
      await tester.enterText(find.byType(TextField), '8901719134845');
      await tester.pump();
      await tester.tap(find.text('Find'));
      await frames(tester);
      await tester.ensureVisible(find.text('Log 40 g to Lunch'));
      await tester.tap(find.text('Log 40 g to Lunch'));
      await frames(tester);

      expect((results.single as BarcodeFlowOutcome?)?.entry, isNotNull);
      // Find and Log, one light commit each. "Type the code" is a way in,
      // and the flow adds no success buzz of its own after the log.
      expect(haptics, ['HapticFeedbackType.lightImpact', 'HapticFeedbackType.lightImpact']);
    });
  });

  group('meal camera', () {
    String answer({double confidence = 0.85}) => jsonEncode({
          'is_food': true,
          'title': 'bhaji plate',
          'items': [
            {
              'name': 'zqx bhaji special',
              'count': null,
              'unit': 'g',
              'grams': 140,
              'kcal': 210,
              'protein_g': 6,
              'carbs_g': 22,
              'fat_g': 11,
              'fiber_g': 3,
              'confidence': confidence,
            },
          ],
        });

    testWidgets('a one-tap photo log buzzes once, on the Log tap', (tester) async {
      MealCameraScreen.debugPickPhoto = () async => png;
      MealPhotoService.instance.invokeOverride = (_) async => {'success': true, 'response': answer()};
      final results = await host(tester, (context) => openMealPhotoFlow(context, date: date, section: MealSection.lunch));
      final haptics = recordHaptics(tester);
      await tester.tap(find.text('Pick from gallery'));
      await frames(tester, 14);
      await tester.tap(find.text('Log meal'));
      await frames(tester, 14);

      expect((results.single as MealPhotoOutcome?)?.entry, isNotNull);
      expect(haptics, ['HapticFeedbackType.lightImpact']);
    });

    testWidgets('Review hands over to the editor without showing the page behind', (tester) async {
      MealCameraScreen.debugPickPhoto = () async => png;
      MealPhotoService.instance.invokeOverride = (_) async => {'success': true, 'response': answer(confidence: 0.3)};
      await host(tester, (context) => openMealPhotoFlow(context, date: date, section: MealSection.lunch));
      await tester.tap(find.text('Pick from gallery'));
      await frames(tester, 14);

      await tester.tap(find.text('Review'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Mid hand-over: the editor rises over the camera, which still covers
      // the page that opened it.
      expect(find.byType(AddMealScreen), findsOneWidget);
      expect(find.text('open'), findsNothing);

      await frames(tester, 10);
      expect(find.byType(MealCameraScreen, skipOffstage: false), findsNothing, reason: 'replaced, not stacked');
      expect(find.text('Read from your photo'), findsOneWidget);
    });
  });
}
