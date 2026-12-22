import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/hypertrophy_volume_service.dart';
import 'package:kynetix/services/recovery_service.dart';
import 'package:kynetix/services/workout_service.dart' show AcwrBand;
import 'package:kynetix/widgets/body_hub.dart';
import 'package:kynetix/widgets/muscle_body_map.dart';

// The body on the Train tab: its colours and its words must tell the same
// story, a finger must land on the muscle it touches, and the list must say
// everything the picture shows.

final _geometry = jsonDecode(File('assets/data/body_paths.json').readAsStringSync()) as Map<String, dynamic>;

MuscleGroupRecovery _r(String m, int h) => MuscleGroupRecovery(
      muscleGroup: m,
      hoursSinceLastTraining: h,
      state: h < 24 ? RecoveryState.recovering : (h < 48 ? RecoveryState.ready : RecoveryState.wellRested),
      score: 0.5,
    );

RecoveryReport _report(List<MuscleGroupRecovery> m, {double overall = 0.61}) =>
    RecoveryReport(muscles: m, overallReadiness: overall, readinessLabel: '', daysSinceLastWorkout: 0);

MuscleVolumeProgress _v(String m, double sets) => MuscleVolumeProgress(
      muscle: m,
      directSets: sets,
      indirectSets: 0,
      effectiveSets: sets,
      zone: sets < 10 ? HypertrophyZone.underStimulated : (sets <= 20 ? HypertrophyZone.optimal : HypertrophyZone.highVolume),
      progressFraction: (sets / 20).clamp(0.0, 1.0),
    );

WeeklyHypertrophyReport _week(List<MuscleVolumeProgress> m) => WeeklyHypertrophyReport(
      weekStart: DateTime(2026, 12, 21),
      weekEnd: DateTime(2026, 12, 27),
      muscles: m,
      totalWorkingSets: m.fold(0, (s, x) => s + x.directSets.round()),
      musclesInOptimalZone: m.where((x) => x.isOptimal).length,
    );

final _trained = _report([_r('Lats', 3), _r('Biceps', 3), _r('Chest', 30), _r('Shoulders', 60), _r('Rear Delts', 5), _r('Quads', 24 * 12)]);
final _sets = _week([_v('Chest', 12), _v('Back', 22), _v('Quads', 4), _v('Hamstrings & Glutes', 0), _v('Arms', 1)]);

Widget _host({double width = 412, double textScale = 1, bool still = false, RecoveryReport? recovery, WeeklyHypertrophyReport? week, double? sleep}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 900), textScaler: TextScaler.linear(textScale), disableAnimations: still),
        child: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: BodyHub(
                recovery: recovery ?? _trained,
                week: week ?? _sets,
                load: AcwrBand.normal,
                loadRatio: 1.17,
                sleepHours: sleep,
              ),
            ),
          ),
        ),
      ),
    );

Rect _vb(String side) {
  final v = (_geometry[side]['viewBox'] as String).split(' ').map(double.parse).toList();
  return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
}

void main() {
  setUpAll(() => MuscleBodyMap.setCachedGeometryForTesting(_geometry));

  group('colour and words agree', () {
    test('ember until it is ready, ink once it is, grey when cold, none if never', () {
      expect(recoveryColor(0), KColor.ember);
      expect(recoveryLine(0), startsWith('Trained'));
      final now = DateTime(2026, 12, 22, 20);
      expect(recoveryLine(7, now: now), 'Trained 7 h ago. Ready in about 17 hours.');
      expect(recoveryLine(23, now: now), 'Trained yesterday. Ready in about 1 hour.');
      expect(recoveryLine(30, now: now), 'Trained yesterday. Ready to go again.');
      expect(recoveryColor(30), KColor.ink);
      expect(recoveryLine(100, now: now), 'Trained 4 days ago. Fully rested.');
      expect(recoveryColor(100), KColor.ink);
      expect(recoveryLine(24 * 9, now: now), 'Last trained 9 days ago. It has gone cold.');
      final cold = recoveryColor(24 * 9)!;
      expect(cold, isNot(KColor.ink));
      expect(cold.computeLuminance(), lessThan(KColor.ink.computeLuminance()));
      expect(recoveryColor(-1), isNull);
      expect(recoveryLine(-1), 'Not trained yet.');
    });

    test('the week: fills to ten, holds to twenty, ember past it', () {
      expect(weekColor(0), isNull);
      expect(weekColor(10), KColor.ink);
      expect(weekColor(20), KColor.ink);
      expect(weekColor(20.5), KColor.ember);
      expect(weekLine(_v('Chest', 6)), '6 sets this week. 4 more reaches ten, where growth picks up.');
      expect(weekLine(_v('Chest', 1)), startsWith('1 set this week.'));
      expect(weekLine(_v('Chest', 14)), contains('Right in the 10 to 20'));
      expect(weekLine(_v('Chest', 24)), contains('Past 20'));
    });

    test('summaries', () {
      expect(nameList(['Back', 'Lats', 'Biceps']), 'Back, lats and biceps');
      expect(recoverySummary(_report([_r('Back', 2), _r('Quads', 24 * 12)])).body,
          'Back is still recovering. Quads have gone cold.');
      expect(recoverySummary(_report([_r('Chest', 80)])).body, 'Everything you train is ready.');
      expect(recoverySummary(_report([for (final m in ['Back', 'Lats', 'Biceps', 'Traps', 'Rear Delts', 'Forearms']) _r(m, 2)])).body,
          'Back, lats and biceps and 3 more are still recovering.');
      expect(recoverySummary(_report(const [])).title, 'Fresh');
      expect(weekSummary(_week([_v('Chest', 0)])).title, 'No sets yet');
      expect(weekSummary(_sets).body, 'Chest is in the 10 to 20 that builds muscle. Back is past 20.');
    });
  });

  group('a finger lands on the muscle it touches', () {
    test('front and back, dead centre and a near miss', () {
      const size = Size(170, 300);
      String? front(double x, double y) =>
          bodyRegionAt(Offset(size.width * x, size.height * y), size, viewBox: _vb('front'), pathsMap: _geometry['front']['paths'] as Map<String, dynamic>);
      String? back(double x, double y) =>
          bodyRegionAt(Offset(size.width * x, size.height * y), size, viewBox: _vb('back'), pathsMap: _geometry['back']['paths'] as Map<String, dynamic>);
      expect(front(.42, .235), 'chest');
      expect(front(.40, .56), 'quadriceps');
      expect(back(.60, .30), 'upper-back');
      expect(back(.40, .60), 'hamstring');
      expect(front(.02, .02), isNull, reason: 'empty corner');
      expect(front(.5, .04), isNull, reason: 'the head is not a muscle');
    });
  });

  testWidgets('tapping a muscle reads it, tapping again lets go', (tester) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    expect(find.text('61% ready'), findsOneWidget);

    final maps = find.byType(MuscleBodyMap);
    final f = tester.getRect(maps.first), b = tester.getRect(maps.last);
    await tester.tapAt(Offset(f.left + f.width * .42, f.top + f.height * .235));
    await tester.pumpAndSettle();
    expect(find.text('Chest'), findsOneWidget);
    expect(find.textContaining('Ready to go again.'), findsOneWidget);

    // The same region id, but the side decides the group.
    await tester.tapAt(Offset(f.left + f.width * .27, f.top + f.height * .215));
    await tester.pumpAndSettle();
    expect(find.text('Shoulders'), findsOneWidget);
    await tester.tapAt(Offset(b.left + b.width * .27, b.top + b.height * .215));
    await tester.pumpAndSettle();
    expect(find.text('Rear Delts'), findsOneWidget);

    await tester.tapAt(Offset(b.left + b.width * .27, b.top + b.height * .215));
    await tester.pumpAndSettle();
    expect(find.text('61% ready'), findsOneWidget);
  });

  testWidgets('the list says it all, for both views', (tester) async {
    await tester.pumpWidget(_host(sleep: 7.4));
    await tester.pumpAndSettle();
    expect(find.text('1.2× your usual week'), findsOneWidget);
    expect(find.text('Slept 7.4 h.'), findsOneWidget);
    await tester.ensureVisible(find.text('See every muscle'));
    await tester.tap(find.text('See every muscle'));
    await tester.pumpAndSettle();
    expect(find.text('Lats'), findsOneWidget);
    // "3 h ago", or "yesterday" when midnight falls in between.
    expect(find.text(agoText(DateTime.now().subtract(const Duration(hours: 3))), skipOffstage: false), findsWidgets);
    await tester.ensureVisible(find.text('This week'));
    await tester.tap(find.text('This week'));
    await tester.pumpAndSettle();
    expect(find.text('Hamstrings & Glutes'), findsOneWidget);
    expect(find.text('1 set'), findsOneWidget);
    expect(find.text('22 sets'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (width, scale, still) in [(320.0, 2.0, false), (360.0, 1.0, true)]) {
    testWidgets('fits $width dp at ${scale}x text${still ? ', animations off' : ''}', (tester) async {
      await tester.pumpWidget(_host(width: width, textScale: scale, still: still));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('See every muscle'));
      await tester.tap(find.text('See every muscle'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('further down the page it waits, then plays when reached', (tester) async {
    var seen = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(
          cacheExtent: 4000,
          children: [
            const SizedBox(height: 1500),
            KWhenSeen(builder: (context, s) {
              if (s) seen++;
              return const SizedBox(height: 200);
            }),
            const SizedBox(height: 900),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(seen, 0);
    await tester.drag(find.byType(ListView), const Offset(0, -1300));
    await tester.pumpAndSettle();
    expect(seen, greaterThan(0));
  });
}
