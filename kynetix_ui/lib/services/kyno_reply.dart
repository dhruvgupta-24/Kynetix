import 'dart:convert';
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
    final meal = readMealBlock(raw.substring(open.end, last + 1));
    return (text: '$before\n${raw.substring(last + 1)}'.trim(), meal: meal, counting: false);
  }
  final meal = readMealBlock(raw.substring(open.end, close));
  // A block that is not a meal (a snippet of JSON someone asked for) stays.
  if (meal == null && open[1]!.toLowerCase() == 'json') return (text: raw, meal: null, counting: false);
  final after = raw.substring(close + 3);
  final text = '${before.trimRight()}${before.trim().isEmpty ? '' : '\n\n'}${after.trimLeft()}';
  return (text: done ? text.trim() : text, meal: meal, counting: false);
}

const Set<String> _measures = {
  'katori', 'bowl', 'cup', 'glass', 'plate', 'scoop', 'spoon', 'tbsp', 'tsp', 'ladle', 'slice', //
};

/// The foods in Kyno's block. Models are loose with it: a number is null, a
/// unit is "katori". What is missing is worked out or left to the app's own
/// pricing, because a named food is always worth a card.
MealPhotoReading? readMealBlock(String body) {
  Object? j;
  try {
    j = jsonDecode(body.trim());
  } catch (_) {
    return null;
  }
  if (j is! Map || j['is_food'] == false || j['items'] is! List) return null;
  double? number(Object? v, double max) {
    final d = v is num ? v.toDouble() : (v is String ? double.tryParse(v.trim()) : null);
    return d != null && d.isFinite && d >= 0 && d <= max ? d : null;
  }

  final foods = <MealPhotoFood>[];
  for (final raw in (j['items'] as List).take(8)) {
    if (raw is! Map) continue;
    final name = '${raw['name'] ?? ''}'.toLowerCase().replaceAll(RegExp(r"[^a-z0-9 &'\-]+"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (name.length < 2 || name.length > 40 || foods.any((f) => f.name == name)) continue;
    final said = '${raw['unit'] ?? ''}'.toLowerCase().trim();
    final unit = said.length > 3 && said.endsWith('s') && said != 'glass' ? said.substring(0, said.length - 1) : said;
    final count = number(raw['count'], 30), grams = number(raw['grams'], 2000);
    final kcal = number(raw['kcal'], 2500), protein = number(raw['protein_g'], 200);
    // Energy that is not protein, split the way an ordinary meal is.
    final rest = math.max(0.0, (kcal ?? 0) - 4 * (protein ?? 0));
    final measure = _measures.contains(unit) ? unit : null;
    final weighed = measure == null && (unit == 'g' || unit == 'ml' || count == null) && grams != null && grams >= 1;
    foods.add(MealPhotoFood(
      name: name,
      count: weighed ? null : (count == null || count == 0 ? 1 : count),
      unit: weighed ? (unit == 'ml' ? 'ml' : 'g') : (measure == null ? 'piece' : 'g'),
      measure: weighed ? null : measure,
      grams: grams ?? 0,
      kcal: kcal ?? 0,
      proteinG: protein ?? 0,
      carbsG: number(raw['carbs_g'], 400) ?? rest * 0.6 / 4,
      fatG: number(raw['fat_g'], 200) ?? rest * 0.4 / 9,
      fiberG: number(raw['fiber_g'], 100) ?? 0,
      confidence: number(raw['confidence'], 1) ?? 0.6,
      priced: kcal != null && kcal > 0 && protein != null,
    ));
  }
  if (foods.isEmpty) return null;
  final title = j['title'];
  return MealPhotoReading(
    foods: foods,
    title: title is String && title.trim().isNotEmpty && title.length <= 60 ? title.trim() : null,
  );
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
final RegExp _halfMark = RegExp(r'\{\{?[a-z_\d.,\s]*\}?$');

/// A number the model put where a mark's name goes: "{{313}} kcal".
final RegExp _numberMark = RegExp(r'\{\{\s*(\d[\d.,]*)\s*\}\}');

/// "{{kcal_left}} kcal** left": over the target reads as over, not "-120 left".
final RegExp _over = RegExp(r'\{\{\s*kcal_left\s*\}\}(\*{0,2}\s*kcal\*{0,2})\s+left\b');

/// [text] with [n] in its marks. While the reply streams, it stops short of a
/// mark that cannot be filled yet; once [done], a sentence whose number never
/// came is dropped rather than shown with a hole.
String fillMealMarks(String text, MealMarks? n, {required bool done}) {
  if (!text.contains('{')) return text;
  text = text.replaceAllMapped(_numberMark, (m) => m[1]!);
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

/// What Kyno is told about a meal the app has already priced, from a photo or
/// from the food named in the question: it answers in words, with these very
/// numbers.
String plateMessage(NutritionResult r, MealMarks n, String asked, {bool photo = true}) {
  final foods = [
    for (final i in r.items) '${foodAmount(i.quantity, i.unit)} ${i.name} (${i.calories.mid.round()} kcal)',
  ].join(', ');
  final left = [
    if (n.kcalLeft case final k?) k < 0 ? '${-k} kcal over the target' : '$k kcal left',
    if (n.proteinLeft case final p?) '${math.max(0, p)} g protein left',
  ].join(' and ');
  return '[${photo ? 'I sent a photo of my food. The app read it as' : 'The app looked up the food I ask about'}: $foods. '
      'Total: ${n.kcal} kcal, ${n.protein} g protein, ${n.carbs} g carbs, ${n.fat} g fat.'
      '${left.isEmpty ? '' : ' Today after it: $left.'} '
      'It is not logged yet; the app shows the foods and a log button itself, so do not mention logging and do not '
      'list the foods. Answer like a person, in one to three short sentences: begin "About ${thousands(n.kcal)} kcal '
      'and ${n.protein} g protein", then answer what I ask. Use exactly these numbers.]\n\n'
      '${asked.isEmpty ? 'What does this come to, and does it fit today?' : asked}';
}

final RegExp _saidKcal = RegExp(r'(?<![\d.,])(\d[\d,]*)(?=\*{0,2}\s*\*{0,2}kcal)');
final RegExp _saidProtein = RegExp(r'(?<![\d.,])(\d[\d,]*)(?=\*{0,2}\s*\*{0,2}g\*{0,2}\s+(?:of\s+)?protein)');
final RegExp _halfNumber = RegExp(r'\*{0,2}\d[\d,.]*\*{0,2}\s*(?:k|kc|kca|g\*{0,2}(?:\s+[a-z]{0,6})?)?$');

/// Totals Kyno wrote out itself, against the rules, as the app counts them:
/// its own sum for the block, and what it says is left after it, become the
/// card's. While the reply streams, a number waits for its unit, so none is
/// seen changing.
String alignTotals(String text, MealPhotoReading meal, MealMarks n, {bool done = true}) {
  final protein = meal.foods.fold<double>(0, (a, f) => a + f.proteinG).round(), kcal = meal.kcal.round();
  String swap(String t, RegExp said, int theirs, int ours, int? left) => t.replaceAllMapped(said, (m) {
        final v = int.tryParse(m[1]!.replaceAll(',', ''));
        if (v == null) return m[0]!;
        if (v == theirs) return thousands(ours);
        // What is left of the day, on their sum.
        if (left != null && left >= 0 && (v - (left + ours - theirs)).abs() <= 1) return thousands(left);
        return m[0]!;
      });
  var out = commaThousands(text);
  if (kcal > 0) out = swap(out, _saidKcal, kcal, n.kcal, n.kcalLeft);
  if (protein > 0) out = swap(out, _saidProtein, protein, n.protein, n.proteinLeft);
  return done ? out : out.replaceFirst(_halfNumber, '');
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
final RegExp _tellsToLog = RegExp(r'^(?:please\s+)?(?:log|add)\s+(.+?)\s*[.!]?$', caseSensitive: false);
final RegExp _saysAte = RegExp(r'^i\s+(?:just\s+)?(?:had|ate|drank)\s+(.+?)\s*[.!]?$', caseSensitive: false);
final RegExp _pointing = RegExp(r'^(?:this|that|it|these|those|my|the)\b', caseSensitive: false);

/// "How much protein do I need in a day" names no food, and neither does "I
/// had a bad day".
final RegExp _notFood = RegExp(
  r"\b(?:i|i'm|me|we|you|need|should|burn|burnt|burned|day|days|daily|today|yesterday|tonight|night|week|month|goal|target|"
  r'left|workout|session|gym|run|walk|time|sleep|nap|pain|ache|headache|cold|fever|injury|question|doubt|break)\b',
  caseSensitive: false,
);

/// The food whose numbers are asked for, or that is to be logged: "how many
/// calories in 2 roti and dal", "log 200 g curd". Null when the message is
/// about something else, or only points at the food ("in this").
String? foodToPrice(String text) => _foodIn(text, [_asksNumbers, _tellsToLog]);

/// Like [foodToPrice], and also what someone says they had.
String? foodAskedAbout(String text) => _foodIn(text, [_asksNumbers, _tellsToLog, _saysAte]);

String? _foodIn(String text, List<RegExp> ways) {
  final t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.length > 160) return null;
  for (final way in ways) {
    final food = way.firstMatch(t)?[1]?.trim();
    if (food == null) continue;
    return food.length < 3 || _pointing.hasMatch(food) || _notFood.hasMatch(food) ? null : food;
  }
  return null;
}
