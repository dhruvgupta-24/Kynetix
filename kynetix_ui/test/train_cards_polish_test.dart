import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/hypertrophy_volume_service.dart';
import 'package:kynetix/services/strength_standards_service.dart';
import 'package:kynetix/ui/k_text_morph.dart';
import 'package:kynetix/widgets/strength_standard_card.dart';
import 'package:kynetix/widgets/weekly_hypertrophy_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Train cards from the polish round.
// Hypertrophy: zones are ink with a word and a glyph (the protein and fat
// colours mean nutrients only); "Show all" is a 48dp text action that grows
// the list in place; long muscle names wrap.
// Strength: no unsourced "Top 5%" line, a KBar for progress, and the new-tier
// moment that fires one milestone haptic, once, and never for the first tier
// a lift is seen at.

MuscleVolumeProgress _m(String name, double sets, HypertrophyZone zone, {double assist = 0}) =>
    MuscleVolumeProgress(
      muscle: name,
      directSets: sets - assist,
      indirectSets: assist,
      effectiveSets: sets,
      zone: zone,
      progressFraction: (sets / 20).clamp(0.0, 1.0),
    );

WeeklyHypertrophyReport _report() => WeeklyHypertrophyReport(
      weekStart: DateTime(2026, 12, 14),
      weekEnd: DateTime(2026, 12, 20),
      muscles: [
        _m('Chest', 14, HypertrophyZone.optimal, assist: 2),
        _m('Back', 22, HypertrophyZone.highVolume),
        _m('Quadriceps', 6, HypertrophyZone.underStimulated),
        _m('Rear deltoids and the upper trapezius group', 11, HypertrophyZone.optimal),
        _m('Biceps', 8, HypertrophyZone.underStimulated),
        _m('Hamstrings', 4, HypertrophyZone.underStimulated),
      ],
      totalWorkingSets: 65,
      musclesInOptimalZone: 2,
    );

StrengthStandardResult _result(StrengthTier tier, {String lift = 'bench'}) => StrengthStandardResult(
      liftKey: lift,
      liftDisplayName: 'Bench press',
      tier: tier,
      ratio: 1.1,
      bestE1rmKg: 82.5,
      bodyweightKg: 75,
      thresholds: const [0.5, 0.75, 1.0, 1.5, 2.0],
      nextTier: tier == StrengthTier.elite ? null : StrengthTier.values[tier.index + 1],
      kgToNextTier: tier == StrengthTier.elite ? null : 12.5,
      progressFraction: 0.4,
    );

Widget _host(Widget child, {double width = 411, double textScale = 1}) => KThemeScope(
      builder: (context, palette) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(width, 900), textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Padding(padding: const EdgeInsets.all(16), child: child),
            ),
          ),
        ),
      ),
    );

Iterable<Color> _colours(WidgetTester tester, Finder of) sync* {
  for (final box in tester.widgetList<Container>(find.descendant(of: of, matching: find.byType(Container)))) {
    final d = box.decoration;
    if (d is BoxDecoration) {
      if (d.color != null) yield d.color!;
      final b = d.border;
      if (b is Border) yield b.top.color;
    }
  }
  for (final t in tester.widgetList<Text>(find.descendant(of: of, matching: find.byType(Text)))) {
    final c = t.style?.color;
    if (c != null) yield c;
  }
  for (final i in tester.widgetList<Icon>(find.descendant(of: of, matching: find.byType(Icon)))) {
    if (i.color != null) yield i.color!;
  }
}

bool _sameHue(Color a, Color b) => a.withValues(alpha: 1).toARGB32() == b.withValues(alpha: 1).toARGB32();

void main() {
  tearDown(() => KThemeController.instance.value = ThemeMode.dark);

  group('Weekly hypertrophy card', () {
    for (final dark in [true, false]) {
      testWidgets('zones are ink with a word and glyph in ${dark ? 'Graphite' : 'Paper'}', (tester) async {
        KThemeController.instance.value = dark ? ThemeMode.dark : ThemeMode.light;
        await tester.pumpWidget(_host(WeeklyHypertrophyCard(report: _report())));
        await tester.pumpAndSettle();
        final card = find.byType(WeeklyHypertrophyCard);
        final p = dark ? KPalette.dark : KPalette.light;
        for (final c in _colours(tester, card)) {
          expect(_sameHue(c, p.protein), isFalse, reason: 'protein colour used outside protein: $c');
          expect(_sameHue(c, KColor.fat), isFalse, reason: 'fat colour used outside fat: $c');
        }
        expect(find.text('Optimal'), findsNWidgets(2)); // Chest and the rear delts
        expect(find.text('High volume'), findsOneWidget);
        expect(find.descendant(of: card, matching: find.byIcon(Icons.check_rounded)), findsWidgets);
        expect(find.descendant(of: card, matching: find.byIcon(Icons.trending_up_rounded)), findsOneWidget);
        expect(find.text('2 in optimal zone'), findsOneWidget);
      });
    }

    testWidgets('Show all is a 48dp text action that grows the list in place', (tester) async {
      await tester.pumpWidget(_host(WeeklyHypertrophyCard(report: _report())));
      await tester.pumpAndSettle();
      expect(find.text('Hamstrings'), findsNothing);
      final action = find.widgetWithText(KTextAction, 'Show all 6 muscles');
      expect(action, findsOneWidget);
      expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
      final before = tester.getSize(find.byType(WeeklyHypertrophyCard)).height;

      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // Mid-way the card is between its two heights: it eases, never snaps.
      final mid = tester.getSize(find.byType(WeeklyHypertrophyCard)).height;
      await tester.pumpAndSettle();
      final after = tester.getSize(find.byType(WeeklyHypertrophyCard)).height;
      expect(after, greaterThan(before));
      expect(mid, greaterThan(before));
      expect(mid, lessThan(after));
      expect(find.text('Hamstrings'), findsOneWidget);
      expect(find.widgetWithText(KTextAction, 'Show less'), findsOneWidget);
      expect(tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns, 0.5);
    });

    testWidgets('long muscle names wrap instead of being cut at 2x text on a narrow phone', (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host(WeeklyHypertrophyCard(report: _report()), width: 320, textScale: 2.0));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(KTextAction, 'Show all 6 muscles'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final name = tester.widget<Text>(find.text('Rear deltoids and the upper trapezius group'));
      expect(name.overflow, isNot(TextOverflow.ellipsis));
      expect(name.maxLines, isNull);
    });
  });

  group('Strength standard card', () {
    late List<String> haptics;

    setUp(() {
      haptics = [];
      SharedPreferences.setMockInitialValues({});
    });

    void listenHaptics(WidgetTester tester) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    }

    testWidgets('elite drops the unsourced top 5% line; progress uses KBar', (tester) async {
      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.elite, lift: 'ohp'))));
      await tester.pumpAndSettle();
      expect(find.textContaining('Top 5%'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.intermediate, lift: 'ohp'))));
      await tester.pumpAndSettle();
      expect(find.byType(KBar), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('first sight stores the tier silently; a higher tier celebrates once', (tester) async {
      listenHaptics(tester);
      final key = StrengthStandardCard.seenTierKey('bench', null);

      // First sight of the lift: stored, no moment.
      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.novice))));
      await tester.pumpAndSettle();
      expect(haptics, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(key), StrengthTier.novice.index);

      // A new card later shows a higher tier: one milestone, the new tier stored.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.advanced))));
      await tester.pump();
      // Armed: the badge shows the old tier for a frame, then morphs from it.
      expect(tester.widget<KTextMorph>(find.byType(KTextMorph)).text, StrengthTier.novice.displayName);
      expect(haptics, ['HapticFeedbackType.heavyImpact']);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<KTextMorph>(find.byType(KTextMorph)).text, StrengthTier.advanced.displayName);
      await tester.pumpAndSettle();
      expect(haptics, ['HapticFeedbackType.heavyImpact']);
      expect(prefs.getInt(key), StrengthTier.advanced.index);
      expect(tester.takeException(), isNull);

      // Seen again: quiet.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.advanced))));
      await tester.pumpAndSettle();
      expect(haptics, hasLength(1));

      // A lower tier later (bodyweight went up) stays quiet and keeps the high mark.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_host(StrengthStandardCard(result: _result(StrengthTier.intermediate))));
      await tester.pumpAndSettle();
      expect(haptics, hasLength(1));
      expect(prefs.getInt(key), StrengthTier.advanced.index);

      // The settled badge keeps the reached tier in ember.
      final badge = tester.widget<Text>(find.text(StrengthTier.intermediate.displayName));
      expect(badge.style?.color, KColor.ember);
    });

    testWidgets('reduced motion: end state at once, the haptic still fires once', (tester) async {
      listenHaptics(tester);
      SharedPreferences.setMockInitialValues({StrengthStandardCard.seenTierKey('squat', null): StrengthTier.beginner.index});
      await tester.pumpWidget(KThemeScope(
        builder: (context, palette) => MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(body: StrengthStandardCard(result: _result(StrengthTier.intermediate, lift: 'squat'))),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(haptics, ['HapticFeedbackType.heavyImpact']);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}
