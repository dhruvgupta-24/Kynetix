import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/services/strength_standards_service.dart';
import 'package:kynetix/widgets/strength_standard_card.dart';

// The strength card stays in the Graphite Ember palette in both themes: the
// reached tier wears ember, passed tiers ink, tiers ahead an empty track, and
// the tier is spoken as one line rather than five initials.

StrengthStandardResult _result(StrengthTier tier) => StrengthStandardResult(
      liftKey: 'bench',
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

Iterable<Color> _colours(WidgetTester tester) sync* {
  for (final box in tester.widgetList<Container>(find.descendant(
    of: find.byType(StrengthStandardCard),
    matching: find.byType(Container),
  ))) {
    final d = box.decoration;
    if (d is BoxDecoration && d.color != null) yield d.color!;
  }
  for (final t in tester.widgetList<Text>(find.descendant(of: find.byType(StrengthStandardCard), matching: find.byType(Text)))) {
    final c = t.style?.color;
    if (c != null) yield c;
  }
}

void main() {
  tearDown(() => KThemeController.instance.value = ThemeMode.dark);

  for (final dark in [true, false]) {
    for (final tier in StrengthTier.values) {
      testWidgets('${tier.displayName} in ${dark ? 'Carbon' : 'Paper'} uses palette colours only', (tester) async {
        KThemeController.instance.value = dark ? ThemeMode.dark : ThemeMode.light;
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(KThemeScope(
          builder: (context, palette) => MaterialApp(
            home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: StrengthStandardCard(result: _result(tier)))),
          ),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull);

        final p = dark ? KPalette.dark : KPalette.light;
        // The old Tailwind slate / sky / purple / amber hues are gone.
        const banned = [Color(0xFF94A3B8), Color(0xFF38BDF8), Color(0xFFA855F7), Color(0xFFFBBF24)];
        for (final c in _colours(tester)) {
          expect(banned.any((b) => b.toARGB32() == c.withValues(alpha: 1).toARGB32()), isFalse, reason: 'off-palette $c');
        }
        // The reached tier's name is in the badge, in ember.
        final badge = tester.widget<Text>(find.text(tier.displayName));
        expect(badge.style?.color, p.ember);
        // One spoken line for the roadmap.
        expect(
          find.bySemanticsLabel('${tier.displayName}, tier ${tier.index + 1} of ${StrengthTier.values.length}'),
          findsOneWidget,
        );
        semantics.dispose();
      });
    }
  }
}
