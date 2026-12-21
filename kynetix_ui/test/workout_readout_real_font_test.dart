import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/screens/workout_session_screen.dart';
import 'package:kynetix/services/workout_service.dart';
import 'package:kynetix/ui/k_rolling.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The live set readout with the app's real fonts (the test font draws every
// glyph a full em wide, which no real phone does). On a real phone width the
// set reads on one line: "57.5 kg × 8 reps".

Future<void> _loadFamily(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    final bytes = File(f).readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
  }
  await loader.load();
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    await WorkoutService.instance.init();
    await _loadFamily('Inter', [for (final w in [400, 500, 600, 700]) 'assets/fonts/inter/Inter-$w.ttf']);
    await _loadFamily('InterTight', [for (final w in [400, 500, 600, 700]) 'assets/fonts/inter_tight/InterTight-$w.ttf']);
  });

  tearDown(() => WorkoutService.instance.clearDraftSession());

  const press = Exercise(id: 'rf_bench', name: 'Flat Bench Press', muscleGroup: 'Chest', type: ExerciseType.barbellCompound, defaultTargetSets: 3);

  Future<void> pump(WidgetTester tester, Size logical, double dpr) async {
    tester.view.physicalSize = logical * dpr;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: WorkoutSessionScreen(
        splitDay: const SplitDay(weekday: 1, name: 'Chest', exercises: [press]),
        date: DateTime.now(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  final kg = find.byWidgetPredicate((w) => w is Text && w.data == ' kg' && w.style?.fontSize == 18);
  final reps = find.byWidgetPredicate((w) => w is Text && w.data == ' reps' && w.style?.fontSize == 18);

  void expectOneLine(WidgetTester tester, String why) {
    final k = tester.getRect(kg), r = tester.getRect(reps);
    expect((k.bottom - r.bottom).abs(), lessThan(1.5), reason: '$why: weight and reps share one line');
    expect(r.left, greaterThan(k.right), reason: '$why: weight, then reps');
  }

  for (final (name, size, dpr) in [
    ('Motorola edge 50 pro', const Size(424, 943), 2.875),
    ('a small 360 dp phone', const Size(360, 780), 3.0),
  ]) {
    testWidgets('on $name the set reads on one line, at full size, as the weight passes 100 kg', (tester) async {
      await pump(tester, size, dpr);
      expect(tester.takeException(), isNull);
      expectOneLine(tester, 'first set');
      final hero = tester.widget<KRollingNumber>(find.byType(KRollingNumber).first).style.fontSize;
      for (var i = 0; i < 14; i++) {
        await tester.tap(find.text('+5').first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectOneLine(tester, 'after ${i + 1} taps of +5');
        expect(tester.widget<KRollingNumber>(find.byType(KRollingNumber).first).style.fontSize, hero,
            reason: 'the digits never shrink as they change');
      }
    });
  }
}
