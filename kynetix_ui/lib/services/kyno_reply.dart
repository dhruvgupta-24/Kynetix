import 'dart:math' as math;

import '../models/nutrition_result.dart';
import '../ui/k_format.dart';
import 'meal_photo_service.dart';

// ─── Kyno's reply, taken apart ────────────────────────────────────────────────
// When a message is about food someone is eating, Kyno starts with a ```meal
// block (the foods, see ai-meal-coach/meal_card.ts) and leaves marks like
// {{kcal}} where the meal's numbers go. The app prices the foods itself, so
// the sentence, the card under it and the diary say the same thing.
// Everything here is pure text work: it runs again on every streamed token.

typedef KynoReplyParts = ({
  /// What to show; never any part of the block.
  String text,

  /// The foods, once the block is complete and usable.
  MealPhotoReading? meal,

  /// The block has begun and is still arriving.
  bool counting,
});

final RegExp _open = RegExp(r'```[ \t]*(meal|json)\b[ \t]*\r?\n?', caseSensitive: false);

/// The start of a block that has not declared itself yet: "`", "```", "```me".
final RegExp _maybeOpen = RegExp(r'(?:^|\n)[ \t]*`{1,3}[ \t]*(?:m|me|mea|meal|j|js|jso|json)?$', caseSensitive: false);

KynoReplyParts splitKynoReply(String raw, {required bool done}) {
  final open = _open.firstMatch(raw);
  if (open == null) {
    if (done) return (text: raw.trim(), meal: null, counting: false);
    final half = _maybeOpen.firstMatch(raw);
    return half == null
        ? (text: raw, meal: null, counting: false)
        : (text: raw.substring(0, half.start), meal: null, counting: raw.trim().length <= 8);
  }
  final before = raw.substring(0, open.start);
  final close = raw.indexOf('```', open.end);
  if (close < 0) {
    if (!done) return (text: before, meal: null, counting: true);
    // Never closed: the foods end at the last brace.
    final last = raw.lastIndexOf('}');
    if (last < open.end) return (text: before.trim(), meal: null, counting: false);
    final meal = MealPhotoReading.tryParse(raw.substring(open.end, last + 1));
    return (text: '$before\n${raw.substring(last + 1)}'.trim(), meal: meal, counting: false);
  }
  final meal = MealPhotoReading.tryParse(raw.substring(open.end, close));
  // A block that is not a meal (a snippet of JSON someone asked for) stays.
  if (meal == null && open[1]!.toLowerCase() == 'json') return (text: raw, meal: null, counting: false);
  final after = raw.substring(close + 3);
  final text = '${before.trimRight()}${before.trim().isEmpty ? '' : '\n\n'}${after.trimLeft()}';
  return (text: done ? text.trim() : text, meal: meal, counting: false);
}

/// The numbers that go where Kyno left marks.
class MealMarks {
  const MealMarks({
    required this.kcal,
    required this.protein,
    required this.carbs,
    required this.fat,
    this.kcalLeft,
    this.proteinLeft,
  });

  final int kcal, protein, carbs, fat;

  /// Left today after this meal; negative when it goes over.
  final int? kcalLeft, proteinLeft;

  /// [remaining] is the brief's `today.remaining`.
  factory MealMarks.of(NutritionResult r, {Map<String, dynamic>? remaining}) {
    final kcal = r.calories.mid.round(), protein = r.protein.mid.round();
    int? left(String key, int used) => remaining?[key] is num ? (remaining![key] as num).round() - used : null;
    return MealMarks(
      kcal: kcal,
      protein: protein,
      carbs: (r.carbohydrates?.mid ?? 0).round(),
      fat: (r.fat?.mid ?? 0).round(),
      kcalLeft: left('kcal', kcal),
      proteinLeft: left('protein_g', protein),
    );
  }
}

final RegExp _mark = RegExp(r'\{\{\s*(kcal_left|protein_left|kcal|protein|carbs|fat)\s*\}\}');
final RegExp _halfMark = RegExp(r'\{\{?[a-z_\s]*\}?$');

/// "{{kcal_left}} kcal** left": over the target reads as over, not "-120 left".
final RegExp _over = RegExp(r'\{\{\s*kcal_left\s*\}\}(\*{0,2}\s*kcal\*{0,2})\s+left\b');

/// [text] with [n] in its marks. While the reply streams, it stops short of a
/// mark that cannot be filled yet; once [done], a sentence whose number never
/// came is dropped rather than shown with a hole.
String fillMealMarks(String text, MealMarks? n, {required bool done}) {
  if (!text.contains('{')) return text;
  if (n != null) {
    final left = n.kcalLeft;
    if (left != null && left < 0) {
      text = text.replaceAllMapped(_over, (m) => '${thousands(-left)}${m[1]} over');
    }
    text = text.replaceAllMapped(_mark, (m) {
      final v = switch (m[1]) {
        'kcal' => n.kcal,
        'protein' => n.protein,
        'carbs' => n.carbs,
        'fat' => n.fat,
        'kcal_left' => n.kcalLeft,
        _ => n.proteinLeft,
      };
      return v == null ? m[0]! : thousands(math.max(0, v));
    });
  }
  if (!done) {
    final at = _mark.firstMatch(text)?.start ?? _halfMark.firstMatch(text)?.start;
    return at == null ? text : text.substring(0, at);
  }
  if (!_mark.hasMatch(text)) return text;
  return text
      .split('\n')
      .map((line) => !_mark.hasMatch(line)
          ? line
          : line.split(RegExp(r'(?<=[.!?])\s+')).where((s) => !_mark.hasMatch(s)).join(' '))
      .join('\n')
      .trim();
}

/// What Kyno is told about a photographed meal the app has already read and
/// priced: it answers the question in words, with these very numbers.
String plateMessage(NutritionResult r, MealMarks n, String asked) {
  final foods = [
    for (final i in r.items) '${foodAmount(i.quantity, i.unit)} ${i.name} (${i.calories.mid.round()} kcal)',
  ].join(', ');
  final left = [
    if (n.kcalLeft case final k?) k < 0 ? '${-k} kcal over the target' : '$k kcal left',
    if (n.proteinLeft case final p?) '${math.max(0, p)} g protein left',
  ].join(' and ');
  return '[I sent a photo of my food. The app read it as: $foods. '
      'Total: ${n.kcal} kcal, ${n.protein} g protein, ${n.carbs} g carbs, ${n.fat} g fat.'
      '${left.isEmpty ? '' : ' Today after it: $left.'} '
      'It is not logged yet; the app shows the foods and a log button itself, so do not mention logging and do not '
      'list the foods. Answer like a person, in one to three short sentences: begin "About ${thousands(n.kcal)} kcal '
      'and ${n.protein} g protein", then answer what I ask. Use exactly these numbers.]\n\n'
      '${asked.isEmpty ? 'What does this come to, and does it fit today?' : asked}';
}

/// Totals Kyno wrote out itself, against the rules, as the app counts them:
/// its own sum for the block becomes the card's.
String alignTotals(String text, MealPhotoReading meal, MealMarks n) {
  String swap(String t, num theirs, int ours, String unit) => theirs.round() == ours
      ? t
      : t.replaceAll(RegExp('(?<![\\d.,])${RegExp.escape(thousands(theirs))}(?=\\*{0,2}\\s*\\*{0,2}$unit)'), thousands(ours));
  final protein = meal.foods.fold<double>(0, (a, f) => a + f.proteinG);
  return swap(swap(text, meal.kcal, n.kcal, 'kcal'), protein, n.protein, r'g\*{0,2} protein');
}

final RegExp _wantsIdeas = RegExp(
  r'\b(?:what|which)\b[^?.!]*\b(?:should|can|could|shall|to|do)\b[^?.!]*\b(?:eat|have|cook|order|make)\b'
  r'|\b(?:suggest|suggestions?|ideas?|recommend|recipes?)\b',
  caseSensitive: false,
);

/// "What should I eat for dinner?" is about food nobody has eaten yet: it
/// gets the day's options, never a card to log.
bool asksForIdeas(String text) => _wantsIdeas.hasMatch(text) && !RegExp(r'\blog\b', caseSensitive: false).hasMatch(text);

// ─── A question answered from the phone ───────────────────────────────────────

final RegExp _asksNumbers = RegExp(
  r'^(?:hey\s+|hi\s+)?(?:kyno[,\s]+)?'
  r"(?:(?:how\s+(?:much|many)|what(?:'s|\s+is|\s+are)?)\s+(?:the\s+)?)?"
  r'(?:calories?|kcals?|cals?|protein|macros?)(?:\s+(?:and|&)\s+(?:calories?|protein|macros?))?'
  r'(?:\s+(?:are|is|do|does|there))*\s+(?:in|of|for|does|do)\s+(.+?)'
  r'(?:\s+(?:have|has|contains?))?\s*\??$',
  caseSensitive: false,
);
final RegExp _saysAte = RegExp(
  r'^(?:please\s+)?(?:log|add|i\s+(?:just\s+)?(?:had|ate|drank))\s+(.+?)\s*[.!]?$',
  caseSensitive: false,
);
final RegExp _pointing = RegExp(r'^(?:this|that|it|these|those|my|the)\b', caseSensitive: false);

/// The food in "how many calories in 2 roti and dal" or "I had a samosa";
/// null when the question is about something else, or only points at it.
String? foodAskedAbout(String text) {
  final t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.length > 160) return null;
  final food = (_asksNumbers.firstMatch(t) ?? _saysAte.firstMatch(t))?[1]?.trim();
  return food == null || food.length < 3 || _pointing.hasMatch(food) ? null : food;
}
