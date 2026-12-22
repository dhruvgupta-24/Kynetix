import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/config/app_theme.dart';

void main() {
  group('kSmoothPath', () {
    test('passes through every point and never overshoots its neighbours', () {
      final r = math.Random(7);
      for (var run = 0; run < 60; run++) {
        final n = 3 + r.nextInt(20);
        final pts = [for (var i = 0; i < n; i++) Offset(i * 10.0, r.nextDouble() * 100)];
        final metric = kSmoothPath(pts).computeMetrics().single;
        for (var s = 0.0; s <= metric.length; s += 1.5) {
          final p = metric.getTangentForOffset(s)!.position;
          final i = (p.dx / 10).floor().clamp(0, n - 2);
          final lo = math.min(pts[i].dy, pts[i + 1].dy);
          final hi = math.max(pts[i].dy, pts[i + 1].dy);
          expect(p.dy, inInclusiveRange(lo - 0.05, hi + 0.05), reason: 'run $run at x ${p.dx}');
        }
        expect(metric.getTangentForOffset(metric.length)!.position.dy, closeTo(pts.last.dy, 0.01));
      }
    });

    test('none, one and two points', () {
      expect(kSmoothPath(const []).computeMetrics(), isEmpty);
      expect(kSmoothPath(const [Offset(1, 1)]).computeMetrics().fold<double>(0, (s, m) => s + m.length), 0);
      expect(kSmoothPath(const [Offset.zero, Offset(3, 4)]).computeMetrics().single.length, closeTo(5, 1e-6));
    });
  });

  test('a flat run sits on the middle line, one value at the end', () {
    final flat = KSparklinePainter.layout(const [5, 5, 5], const Size(100, 40));
    expect(flat.map((o) => o.dy).toSet(), {20.0});
    expect(KSparklinePainter.layout(const [3], const Size(100, 40)).single.dx, 94);
    expect(KSparklinePainter.layout(const [], const Size(100, 40)), isEmpty);
  });

  testWidgets('draws at any length, finished at once with animations off', (tester) async {
    for (final values in const [<double>[], [1.0], [1.0, 2.0], [3.0, 1.0, 2.0, 5.0]]) {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Center(child: SizedBox(width: 160, child: KSparkline(values: values, marks: const {0, 3}))),
        ),
      ));
      final painter = tester.widget<CustomPaint>(find.descendant(of: find.byType(KSparkline), matching: find.byType(CustomPaint))).painter!;
      expect((painter as KSparklinePainter).t, 1);
      expect(tester.takeException(), isNull);
    }
  });

  test('weights and times read the way you say them', () {
    expect(kgText(57.5), '57.5 kg');
    expect(kgText(40.0), '40 kg');
    expect(kgText(6783), '6,783 kg');
    final now = DateTime(2026, 12, 22, 8);
    expect(agoText(DateTime(2026, 12, 22, 7, 59, 40), now: now), 'just now');
    expect(agoText(DateTime(2026, 12, 22, 7, 20), now: now), '40 min ago');
    expect(agoText(DateTime(2026, 12, 22, 1), now: now), '7 h ago');
    expect(agoText(DateTime(2026, 12, 21, 22), now: now), 'yesterday');
    expect(agoText(DateTime(2026, 12, 17, 9), now: now), '5 days ago');
    expect(agoText(DateTime(2026, 11, 30, 9), now: now), '3 weeks ago');
    expect(agoText(DateTime(2026, 9, 1), now: now), '3 months ago');
  });
}
