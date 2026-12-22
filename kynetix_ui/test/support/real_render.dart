import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/main.dart' show buildKynetixTheme;

// Real-font screenshots of widgets, for looking at a design without a phone.
// Not a golden test: write a throwaway `zz_*_test.dart` that calls these,
// look at the PNGs in both themes, then delete it.
//
//   setUpAll(() async {
//     SharedPreferences.setMockInitialValues({});   // first, or set() hangs
//     await loadRealFonts();
//   });
//   await pumpReal(tester, const MyScreen(), light: false);
//   await shootReal(tester, r'C:\path\to\dir\name.png');

final _boundary = GlobalKey();

Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    if (!File(f).existsSync()) continue;
    loader.addFont(Future.value(ByteData.view(Uint8List.fromList(File(f).readAsBytesSync()).buffer)));
  }
  await loader.load();
}

/// The app's own faces, plus Material icons from the Flutter SDK.
Future<void> loadRealFonts() async {
  await _font('Inter', [for (final w in [400, 500, 600, 700]) 'assets/fonts/inter/Inter-$w.ttf']);
  await _font('InterTight', [for (final w in [400, 500, 600, 700]) 'assets/fonts/inter_tight/InterTight-$w.ttf']);
  await _font('Bricolage', ['assets/fonts/bricolage/BricolageGrotesque-Display800.ttf']);
  final sdk = File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
  for (final root in [Platform.environment['FLUTTER_ROOT'], r'C:\flutter', sdk]) {
    final icons = '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf';
    if (root != null && File(icons).existsSync()) {
      await _font('MaterialIcons', [icons]);
      break;
    }
  }
}

/// Pumps [home] with the real theme at phone size and lets it settle (20 s
/// at most, so an endless animation fails instead of hanging).
Future<void> pumpReal(
  WidgetTester tester,
  Widget home, {
  bool light = false,
  Size size = const Size(412, 915),
  double textScale = 1,
  bool settle = true,
}) async {
  await KThemeController.instance.set(light ? ThemeMode.light : ThemeMode.dark);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(RepaintBoundary(
    key: _boundary,
    child: KThemeScope(
      builder: (context, palette) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildKynetixTheme(palette),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: home,
      ),
    ),
  ));
  if (settle) await settleReal(tester);
}

Future<void> settleReal(WidgetTester tester) =>
    tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));

/// Writes what is on screen now to [path].
Future<void> shootReal(WidgetTester tester, String path, {double pixelRatio = 2}) async {
  final ro = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final img = await ro.toImage(pixelRatio: pixelRatio);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}
