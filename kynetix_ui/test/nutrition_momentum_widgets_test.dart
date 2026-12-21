import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/nutrition_momentum.dart';
import 'package:kynetix/ui/k_rolling.dart';
import 'package:kynetix/widgets/nutrition_momentum_widgets.dart';

// The home screen's momentum pieces: a 48dp streak chip that screen readers
// can activate, challenge rings in the colour of what they count, and a
// challenge count that rolls in place (only the done check grows, and
// never from zero).

const _streak = StreakSnapshot(
  days: 4,
  best: 9,
  todayLogged: false,
  last7: [true, true, false, true, true, true, null],
  proteinDays: 2,
);

WeeklyChallenge _challenge(ChallengeKind kind, int progress) => WeeklyChallenge(
      kind: kind,
      progress: progress,
      goal: 3,
      daysLeft: 3,
      weekKey: '2026-W52',
    );

Widget _app(Widget child, {double scale = 1.0}) => MaterialApp(
      builder: (context, c) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: c!,
      ),
      home: Scaffold(body: Center(child: Padding(padding: const EdgeInsets.all(16), child: child))),
    );

Widget _card(List<WeeklyChallenge> challenges) => _app(ThisWeekCard(
      momentum: NutritionMomentum(streak: _streak, challenges: challenges),
      nextBadge: null,
      onOpenBadges: () {},
    ));

Finder _ringScales() => find.descendant(of: find.byType(AnimatedSwitcher), matching: find.byType(ScaleTransition));

void main() {
  testWidgets('streak chip is 48dp tall and keeps its tap for screen readers', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app(StreakChip(streak: _streak, onTap: () {})));
    await tester.pumpAndSettle();

    expect(tester.getSize(find.byType(StreakChip)).height, greaterThanOrEqualTo(48));
    expect(
      tester.getSemantics(find.bySemanticsLabel(RegExp('^4 day logging streak'))),
      isSemantics(isButton: true, hasTapAction: true, hasEnabledState: true, isEnabled: true),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('streak chip grows with large text instead of clipping', (tester) async {
    await tester.pumpWidget(_app(StreakChip(streak: _streak, onTap: () {}), scale: 2.0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('days'), findsOneWidget);
  });

  testWidgets('the protein challenge wears the protein colour, logging ones ember', (tester) async {
    await tester.pumpWidget(_card([
      _challenge(ChallengeKind.logDays, 1),
      _challenge(ChallengeKind.proteinDays, 1),
    ]));
    await tester.pumpAndSettle();

    final rings = tester.widgetList<KDabbaRings>(find.byType(KDabbaRings)).toList();
    expect(rings, hasLength(2));
    expect(rings[0].rings.single.colors.first, KColor.ember);
    expect(rings[1].rings.single.colors.first, KColor.protein);
  });

  testWidgets('challenge rows keep their tap for screen readers', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_card([_challenge(ChallengeKind.proteinDays, 1)]));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel(RegExp('^Hit protein on 3 days'))),
      isSemantics(isButton: true, hasTapAction: true),
    );
    semantics.dispose();
  });

  testWidgets('the count rolls in place; only the done check grows, from 0.6', (tester) async {
    await tester.pumpWidget(_card([_challenge(ChallengeKind.proteinDays, 1)]));
    await tester.pumpAndSettle();

    final count = find.byKey(const ValueKey('count'));
    expect(count, findsOneWidget);
    expect(tester.widget(count), isA<KRollingNumber>());
    final countElement = tester.element(count);

    // 1 -> 2: the same number widget rolls; nothing is swapped or scaled.
    await tester.pumpWidget(_card([_challenge(ChallengeKind.proteinDays, 2)]));
    await tester.pump();
    expect(identical(tester.element(count), countElement), isTrue);
    expect(_ringScales(), findsNothing);
    await tester.pumpAndSettle();

    // 2 -> 3 (done): the check fades in growing from 0.6, never smaller.
    await tester.pumpWidget(_card([_challenge(ChallengeKind.proteinDays, 3)]));
    var smallest = double.infinity;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      for (final s in tester.widgetList<ScaleTransition>(_ringScales())) {
        if (s.scale.value < smallest) smallest = s.scale.value;
      }
    }
    expect(smallest, greaterThanOrEqualTo(0.6));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('count')), findsNothing);
    expect(find.byKey(const ValueKey('done')), findsOneWidget);
    expect(tester.widget<Icon>(find.byKey(const ValueKey('done'))).color, KColor.protein);
  });

  testWidgets('reduced motion shows the check at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(_card([_challenge(ChallengeKind.logDays, 2)]));
    await tester.pump();
    await tester.pumpWidget(_card([_challenge(ChallengeKind.logDays, 3)]));
    await tester.pump();
    expect(find.byKey(const ValueKey('done')), findsOneWidget);
    expect(find.byKey(const ValueKey('count')), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
