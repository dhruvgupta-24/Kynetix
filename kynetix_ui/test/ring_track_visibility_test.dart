import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// With nothing logged, Today's fuel rings were invisible on Graphite: the
// track #232324 on the card #161617 is ~1.15:1, and the groove halved the
// alpha at its top lip (~1.08:1 there, right where calories start). The
// track is now ~1.4:1 and the lip is never darker than the track.

double _lum(Color c) {
  double ch(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final la = _lum(a), lb = _lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Paints empty rings and reads the pixel at the top and bottom of the
/// outer track, composited over [ground].
Future<(Color, Color)> _trackPixels(WidgetTester tester, Color ground) async {
  await tester.pumpWidget(KThemeScope(
    builder: (context, palette) => const MaterialApp(
      home: Center(
        child: KDabbaRings(
          size: 128,
          stroke: 11,
          sweepIn: false,
          rings: [KRingSpec(0, [Colors.orange]), KRingSpec(0, [Colors.green])],
        ),
      ),
    ),
  ));
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.descendant(of: find.byType(KDabbaRings), matching: find.byType(RepaintBoundary)).first,
  );
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    image.dispose();
    return data!;
  });
  Color at(int x, int y) {
    final i = (y * 128 + x) * 4;
    final px = Color.fromARGB(bytes!.getUint8(i + 3), bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
    return Color.alphaBlend(px, ground);
  }

  return (at(64, 5), at(64, 122));
}

void main() {
  test('track tokens: a quiet groove, but visible on the card', () {
    final dark = _contrast(KPalette.dark.track, KPalette.dark.card);
    final light = _contrast(KPalette.light.track, KPalette.light.card);
    expect(dark, inInclusiveRange(1.35, 1.6));
    expect(light, inInclusiveRange(1.3, 1.6));
  });

  testWidgets('Graphite: an empty ring reads all the way round', (tester) async {
    KThemeController.instance.value = ThemeMode.dark;
    final (top, bottom) = await _trackPixels(tester, KPalette.dark.card);
    expect(_contrast(top, KPalette.dark.card), greaterThanOrEqualTo(1.35), reason: 'the top lip vanishes');
    expect(_contrast(bottom, KPalette.dark.card), greaterThanOrEqualTo(1.35));
    expect(_lum(top), greaterThanOrEqualTo(_lum(KPalette.dark.track) - 0.002),
        reason: 'the lip must not be darker than the track');
  });

  testWidgets('Paper: an empty ring reads all the way round', (tester) async {
    KThemeController.instance.value = ThemeMode.light;
    addTearDown(() => KThemeController.instance.value = ThemeMode.dark);
    final (top, bottom) = await _trackPixels(tester, KPalette.light.card);
    expect(_contrast(top, KPalette.light.card), greaterThanOrEqualTo(1.3));
    expect(_contrast(bottom, KPalette.light.card), greaterThanOrEqualTo(1.2));
  });
}
