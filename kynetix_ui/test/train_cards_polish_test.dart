import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/strength_standards_service.dart';
import 'package:kynetix/ui/k_text_morph.dart';
import 'package:kynetix/widgets/strength_standard_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Train cards from the polish round.
// Strength: no unsourced "Top 5%" line, a KBar for progress, and the new-tier
// moment that fires one milestone haptic, once, and never for the first tier
// a lift is seen at.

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
