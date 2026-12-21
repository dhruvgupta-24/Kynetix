import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/main.dart' show buildKynetixTheme;

// Token drift: one scrim for sheets and dialogs, the sheet radius on
// KRadius.xl, and a sheet spring inside the 0.7-0.85 damping band that
// settles in ~300 ms instead of 500.

void main() {
  test('one scrim pair (figure and ground): 60% on Graphite, 45% on Paper', () {
    expect(KPalette.dark.scrim.a, closeTo(0.60, 0.002));
    expect(KPalette.light.scrim.a, closeTo(0.45, 0.002));
    for (final p in [KPalette.dark, KPalette.light]) {
      final t = buildKynetixTheme(p);
      expect(t.bottomSheetTheme.modalBarrierColor, p.scrim);
      expect(t.dialogTheme.barrierColor, p.scrim);
    }
  });

  test('sheets use the xl radius', () {
    final shape = buildKynetixTheme(KPalette.dark).bottomSheetTheme.shape! as RoundedRectangleBorder;
    expect((shape.borderRadius as BorderRadius).topLeft, KRadius.xl.topLeft);
  });

  test('the sheet spring is in the damping band and settles in ~300 ms', () {
    final s = KMotion.sheetSpring;
    final zeta = s.damping / (2 * math.sqrt(s.stiffness * s.mass));
    expect(zeta, inInclusiveRange(0.7, 0.85));
    expect(KMotion.sheetDuration.inMilliseconds, inInclusiveRange(280, 320));
    final sim = SpringSimulation(s, 0, 1, 0);
    final end = KMotion.sheetDuration.inMicroseconds / 1e6;
    expect((sim.x(end) - 1).abs(), lessThan(0.001));
    expect(KMotion.sheetExitDuration, lessThan(KMotion.sheetDuration));
  });
}
