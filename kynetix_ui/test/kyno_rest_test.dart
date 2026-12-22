import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/widgets/kyno_avatar.dart';

// Kyno breathes when something stirs it, then rests: an open chat nobody is
// touching must not redraw every frame.
void main() {
  testWidgets('three breaths, then still; a mood keeps moving', (tester) async {
    KynoAvatar.debugForceAlive = true;
    addTearDown(() => KynoAvatar.debugForceAlive = false);
    Widget kyno(KynoMood mood) => MaterialApp(home: Center(child: KynoAvatar(size: 96, mood: mood)));
    await tester.pumpWidget(kyno(KynoMood.idle));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(seconds: 12));
    // Between blinks nothing runs. A blink is 300 ms, so look a few times.
    var still = 0;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      if (!tester.hasRunningAnimations) still++;
    }
    expect(still, greaterThan(10));

    await tester.pumpWidget(kyno(KynoMood.thinking));
    await tester.pump(const Duration(seconds: 30));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
