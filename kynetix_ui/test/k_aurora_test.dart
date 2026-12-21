import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';

// Both palettes set auroraStrength to 0, so the aurora paints only the
// static ground. A tone change (every tab switch) still ran a 720 ms morph
// that repainted the whole screen for nothing; now it runs nothing.

Widget _app(KTone tone) => KThemeScope(
      builder: (context, palette) => MaterialApp(home: KAurora(tone: tone, child: const SizedBox.expand())),
    );

void main() {
  testWidgets('a tone change costs no frames while the aurora is unlit', (tester) async {
    expect(KPalette.dark.auroraStrength, 0);
    expect(KPalette.light.auroraStrength, 0);

    await tester.pumpWidget(_app(KTone.fuel));
    await tester.pumpWidget(_app(KTone.train));
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(_app(KTone.kyno));
    expect(tester.hasRunningAnimations, isFalse);
  });
}
