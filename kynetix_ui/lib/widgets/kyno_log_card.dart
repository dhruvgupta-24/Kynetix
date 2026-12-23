import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/day_log.dart';
import '../models/nutrition_result.dart';
import '../screens/add_meal_screen.dart';
import '../screens/day_detail_screen.dart';
import '../services/meal_photo_logger.dart';
import '../services/meal_photo_service.dart';
import '../services/meal_repeat_service.dart';
import '../ui/k_meal_mark.dart';
import 'k_success_check.dart';
import 'session_summary.dart' show dayMonth;

// ─── One tap from Kyno's answer to the diary ──────────────────────────────────
// Under an answer about food someone is eating: the foods, what they come to,
// and a button that already knows which meal it is. The numbers are the
// app's (the person's saved ones first), the same the diary will show.
//
// Moment: logged
//   trigger: the button, or the editor's save
//   change:  the button gives way to a drawn check, "Logged to Lunch" and
//            Undo (KMotion.standard cross-fade, in place)
//   haptic:  the button's own commit, once
//   reduced motion: the end state at once

/// A meal Kyno read in the chat, and whether it has been logged. Lives with
/// its message, so scrolling away and back keeps the state.
class KynoMealOffer extends ChangeNotifier {
  KynoMealOffer({
    required this.text,
    required this.result,
    this.title,
    this.unsure = const {},
    this.photo,
    this.day,
  });

  factory KynoMealOffer.of(MealPhotoReading r, NutritionResult result, {Uint8List? photo, DateTime? day}) =>
      KynoMealOffer(
        text: r.mealText,
        title: r.title,
        result: result,
        unsure: {for (final f in r.foods) if (f.unsure) f.parsed.normalizedName.toLowerCase()},
        photo: photo,
        day: day,
      );

  /// The meal as a person would type it: "2 roti, 150 g dal tadka".
  final String text;
  final String? title;
  final NutritionResult result;

  /// Foods Kyno was not sure about, by lowercase name.
  final Set<String> unsure;
  final Uint8List? photo;

  /// The past day the chat was about; null logs to today.
  final DateTime? day;

  MealSection? _picked;
  MealEntry? _entry;
  DateTime? _loggedOn;

  /// The meal it goes to: the one picked, or the one it is time for.
  MealSection section([DateTime? now]) {
    final at = now ?? DateTime.now();
    return _picked ?? DayDetailScreen.getSectionForTimeAndDate(at, day ?? at);
  }

  /// "Lunch", or "Lunch, 12 Dec" when it is not today's.
  String placeOf(MealSection s) => day == null ? s.displayName : '${s.displayName}, ${dayMonth(day!)}';

  MealEntry? get entry => _entry;
  bool get logged => _entry != null;

  void pick(MealSection s) {
    _picked = s;
    notifyListeners();
  }

  MealEntry log({MealSection? to}) {
    final now = DateTime.now();
    final on = day ?? now;
    final e = MealPhotoLogger.log(result: result, text: text, date: on, section: to ?? section(now), method: 'kyno');
    _keep(e, on);
    return e;
  }

  void _keep(MealEntry e, DateTime on) {
    _entry = e;
    _loggedOn = on;
    notifyListeners();
  }

  Future<void> undo() async {
    final e = _entry, on = _loggedOn;
    if (e == null || on == null) return;
    _entry = null;
    notifyListeners();
    await MealRepeatService.undo(on, [e]);
  }

  /// What Kyno is told about this card on the next turn.
  String get note =>
      '[meal card: $text, ${result.calories.mid.round()} kcal, ${result.protein.mid.round()} g protein, '
      '${logged ? 'logged to ${_entry!.section.displayName}' : 'not logged'}]';
}

class KynoLogCard extends StatelessWidget {
  const KynoLogCard({super.key, required this.offer});
  final KynoMealOffer offer;

  static String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  Future<void> _pick(BuildContext context) async {
    final picked = await showKSheet<MealSection>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const KSheetHeader('Log to'),
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, KSpacing.xl),
              child: KMealSectionPicker(value: offer.section(), onChanged: (s) => Navigator.of(ctx).pop(s)),
            ),
          ],
        ),
      ),
    );
    if (picked != null) offer.pick(picked);
  }

  Future<void> _edit(BuildContext context) async {
    final now = DateTime.now(), on = offer.day ?? now;
    final saved = await Navigator.of(context).push<dynamic>(
      kRiseRoute<dynamic>(
        builder: (_) => AddMealScreen(
          section: offer.section(now),
          date: on,
          initialResult: offer.result,
          photo: offer.photo,
        ),
      ),
    );
    if (saved is MealEntry) offer._keep(saved, on);
  }

  @override
  Widget build(BuildContext context) {
    final r = offer.result;
    final items = r.items;
    final one = items.length == 1 ? items.first : null;
    final title = one != null
        ? '${_sentence(one.name)}, ${foodAmount(one.quantity, one.unit)}'
        : offer.title == null
            ? 'Your meal'
            : _sentence(offer.title!);
    final unsure = [for (final i in items) if (offer.unsure.contains(i.name.toLowerCase())) i.name];

    return Container(
      margin: const EdgeInsets.only(top: KSpacing.md),
      padding: const EdgeInsets.all(KSpacing.lg),
      decoration: BoxDecoration(
        gradient: KShade.raised(KColor.card),
        borderRadius: KRadius.lg,
        border: Border.all(color: KColor.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            label: '$title, ${r.calories.mid.round()} kilocalories',
            excludeSemantics: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(child: Text(title, style: KText.h3.copyWith(fontSize: 16.5, height: 1.3))),
                const SizedBox(width: KSpacing.md),
                Text(thousands(r.calories.mid), style: KText.numMedium.copyWith(fontSize: 24)),
                Text(' kcal', style: KText.caption.copyWith(color: KColor.textMuted)),
              ],
            ),
          ),
          const SizedBox(height: 6),
          KDotStats([
            KDotStat('${r.protein.mid.round()}', 'g protein', color: KColor.protein),
            KDotStat('${(r.carbohydrates?.mid ?? 0).round()}', 'g carbs', color: KColor.carbs),
            KDotStat('${(r.fat?.mid ?? 0).round()}', 'g fat', color: KColor.fat),
          ]),
          if (one == null) ...[
            const SizedBox(height: KSpacing.md),
            for (final i in items) ...[
              const KHairline(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: MergeSemantics(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            text: _sentence(i.name),
                            children: [
                              TextSpan(
                                text: '  ${foodAmount(i.quantity, i.unit)}',
                                style: KText.caption.copyWith(fontSize: 13.5, color: KColor.textMuted),
                              ),
                            ],
                          ),
                          style: KText.bodyMedium.copyWith(fontSize: 14.5, height: 1.35),
                        ),
                      ),
                      const SizedBox(width: KSpacing.md),
                      Text(
                        '${thousands(i.calories.mid)} kcal',
                        style: KText.numSmall.copyWith(fontSize: 13.5, color: KColor.textSecondary, height: 1.45),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
          if (unsure.isNotEmpty) ...[
            SizedBox(height: one == null ? 2 : KSpacing.md),
            Text(
              'Less sure about the ${unsure.join(' and ')}. Edit it if it\'s off.',
              style: KText.caption.copyWith(color: KColor.textSecondary, fontSize: 13, height: 1.45),
            ),
          ],
          const SizedBox(height: KSpacing.md),
          ListenableBuilder(
            listenable: offer,
            builder: (context, _) => KEaseSize(
              alignment: Alignment.topCenter,
              child: AnimatedSwitcher(
                duration: KMotion.of(context, KMotion.standard),
                switchInCurve: KMotion.easeOut,
                switchOutCurve: KMotion.accelerate,
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.topCenter,
                  children: [...previous, ?current],
                ),
                child: offer.logged ? _logged(context) : _open(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _open(BuildContext context) => Column(
        key: const ValueKey('open'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KButton(label: 'Log to ${offer.placeOf(offer.section())}', onTap: () => offer.log(to: offer.section())),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: KSpacing.lg,
            children: [
              KTextAction('Other meal', haptic: false, onTap: () => _pick(context)),
              KTextAction('Edit first', haptic: false, onTap: () => _edit(context)),
            ],
          ),
        ],
      );

  Widget _logged(BuildContext context) {
    final e = offer.entry!;
    final said = 'Logged to ${offer.placeOf(e.section)}';
    return Semantics(
      key: const ValueKey('logged'),
      container: true,
      liveRegion: true,
      child: Row(
        children: [
          KSuccessCheck(size: 22, color: KColor.textPrimary),
          const SizedBox(width: KSpacing.sm),
          Expanded(
            child: Text(said, style: KText.bodyMedium.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
          ),
          KTextAction('Undo', semanticLabel: 'Undo, take it out of ${e.section.displayName}', onTap: offer.undo),
        ],
      ),
    );
  }
}
