import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/services/kyno_reply.dart';
import 'package:kynetix/services/meal_photo_service.dart';
import 'package:kynetix/ui/k_format.dart';

// Kyno's reply arrives a few letters at a time. No part of the hidden block or
// of a mark may ever flash on screen, whatever the split.

const _block = '```meal\n'
    '{"is_food": true, "title": "roti with dal", "items": ['
    '{"name": "roti", "count": 2, "unit": "piece", "grams": 70, "kcal": 200, "protein_g": 6, "carbs_g": 40, "fat_g": 2, "fiber_g": 5, "confidence": 0.9},'
    '{"name": "dal tadka", "count": null, "unit": "g", "grams": 150, "kcal": 160, "protein_g": 8, "carbs_g": 20, "fat_g": 5, "fiber_g": 4, "confidence": 0.7}]}\n'
    '```\n\n';
const _answer = 'About **{{kcal}} kcal** and **{{protein}} g protein**. '
    "You'd still have {{kcal_left}} kcal left for dinner.";
const _marks = MealMarks(kcal: 1360, protein: 14, carbs: 60, fat: 7, kcalLeft: 840, proteinLeft: 60);

void main() {
  test('a whole reply: the foods, and the sentence with the app\'s numbers', () {
    final r = splitKynoReply('$_block$_answer', done: true);
    expect(r.meal!.foods.map((f) => f.line), ['2 roti', '150 g dal tadka']);
    expect(
      fillMealMarks(r.text, _marks, done: true),
      "About **1,360 kcal** and **14 g protein**. You'd still have 840 kcal left for dinner.",
    );
  });

  test('streamed letter by letter, nothing hidden ever shows', () {
    for (final lead in ['', 'Sure.\n\n']) {
      final whole = '$lead$_block$_answer';
      var shown = '';
      var counted = false;
      for (var i = 1; i <= whole.length; i++) {
        final r = splitKynoReply(whole.substring(0, i), done: false);
        counted |= r.counting;
        // The numbers land a moment after the block does.
        final text = fillMealMarks(r.text, i > lead.length + _block.length + 20 ? _marks : null, done: false);
        expect(text, isNot(contains('`')), reason: whole.substring(0, i));
        expect(text, isNot(contains('{')), reason: whole.substring(0, i));
        expect(text, isNot(contains('is_food')));
        if (text.trim().isNotEmpty && lead.isEmpty) expect(text.length, greaterThanOrEqualTo(shown.length));
        shown = text;
      }
      expect(counted, isTrue);
      expect(shown, endsWith('840 kcal left for dinner.'));
    }
  });

  test('digits where a mark belongs are still just a number', () {
    // The live model, 23 December.
    expect(fillMealMarks('About **{{313}} kcal** and {{ 1,865 }} kcal left', _marks, done: true),
        'About **313 kcal** and 1,865 kcal left');
    for (final half in ['About **{{', 'About **{{31', 'About **{{313}']) {
      expect(fillMealMarks(half, _marks, done: false), 'About **');
    }
  });

  test('over the target reads as over', () {
    const over = MealMarks(kcal: 900, protein: 20, carbs: 0, fat: 0, kcalLeft: -120, proteinLeft: -4);
    expect(fillMealMarks('{{kcal_left}} kcal left, {{protein_left}} g protein left.', over, done: true),
        '120 kcal over, 0 g protein left.');
    expect(fillMealMarks('**{{kcal_left}} kcal** left.', over, done: true), '**120 kcal** over.');
  });

  test('a number that never came takes its sentence with it', () {
    expect(fillMealMarks('Good pick. About {{kcal}} kcal. Add curd.', null, done: true), 'Good pick. Add curd.');
  });

  test('totals the AI wrote itself become the app\'s', () {
    final meal = splitKynoReply(_block, done: true).meal!;
    expect(
      alignTotals('About **360 kcal** and 14 g protein, not 1360 kcal. Milk has 360 mg.', meal,
          const MealMarks(kcal: 320, protein: 12, carbs: 0, fat: 0)),
      'About **320 kcal** and 12 g protein, not 1360 kcal. Milk has 360 mg.',
    );
  });

  test('a real reply: empty numbers, a katori, and its own totals', () {
    // Word for word what the live model sent on 23 December.
    const raw = '```meal\n{"is_food": true, "title": "roti with dal", "items": [{"name": "roti", "count": 2, "unit": "piece", '
        '"grams": null, "kcal": 200, "protein_g": 6, "carbs_g": null, "fat_g": null, "fiber_g": null, "confidence": 0.9}, '
        '{"name": "dal", "count": 1, "unit": "katori", "grams": null, "kcal": 113, "protein_g": 6, "carbs_g": null, '
        '"fat_g": null, "fiber_g": null, "confidence": 0.7}]}\n```\n\n'
        'About **313 kcal** and **12 g protein**. You\u2019d still have **1\u202F865 kcal** and **110 g protein** left.';
    final r = splitKynoReply(raw, done: true);
    expect(r.meal!.mealText, '2 roti, 1 katori dal');
    expect(r.meal!.foods.every((f) => f.priced && f.carbsG > 0), isTrue);
    const ours = MealMarks(kcal: 340, protein: 13, carbs: 0, fat: 0, kcalLeft: 1838, proteinLeft: 109);
    expect(alignTotals(r.text, r.meal!, ours),
        'About **340 kcal** and **13 g protein**. You\u2019d still have **1,838 kcal** and **109 g protein** left.');
    for (var i = raw.indexOf('About'); i <= raw.length; i++) {
      final part = splitKynoReply(raw.substring(0, i), done: false);
      final seen = alignTotals(part.text, part.meal!, ours, done: false);
      expect(seen, isNot(contains('313')), reason: seen);
      expect(seen, isNot(contains('865')), reason: seen);
    }
  });

  test('loose blocks still make a card', () {
    MealPhotoFood one(String item) => readMealBlock('{"items": [$item]}')!.foods.single;
    expect(one('{"name": "Masala Chai", "count": 1, "unit": "cup", "grams": 200, "kcal": 80, "protein_g": 2}').line, '1 cup masala chai');
    expect(one('{"name": "milk", "count": 1, "unit": "ml", "grams": 300, "kcal": 174, "protein_g": 9}').line, '300 ml milk');
    expect(one('{"name": "rice", "count": null, "unit": "g", "grams": 200, "kcal": 260, "protein_g": 5}').line, '200 g rice');
    expect(one('{"name": "curd", "unit": "bowls", "count": 2}').line, '2 bowl curd');
    final bare = one('{"name": "samosa"}');
    expect(bare.line, '1 samosa');
    expect(bare.priced, isFalse, reason: 'the app prices it, not with zero');
    expect(readMealBlock('{"is_food": false, "items": []}'), isNull);
    expect(readMealBlock('{"items": [{"name": "?"}]}'), isNull);
  });

  test('asking for ideas is not telling what was eaten', () {
    for (final q in ['what should I eat for dinner?', 'What can I have after gym', 'suggest a snack', 'dinner ideas', 'which dal to make tonight']) {
      expect(asksForIdeas(q), isTrue, reason: q);
    }
    for (final q in ['what should I log for this', 'how many calories in 2 roti', 'I had a samosa', 'is this ok to eat now', 'what are the macros in my dinner, 2 roti and dal']) {
      expect(asksForIdeas(q), isFalse, reason: q);
    }
  });

  test('sloppy blocks: unclosed, json fence, not a meal', () {
    final unclosed = splitKynoReply(_block.replaceAll('```\n\n', '\nLooks fine.'), done: true);
    expect(unclosed.meal, isNotNull);
    expect(unclosed.text, 'Looks fine.');
    final json = splitKynoReply('${_block.replaceFirst('meal', 'json')}Fine.', done: true);
    expect(json.meal, isNotNull);
    expect(json.text, 'Fine.');
    const code = 'Here:\n```json\n{"a": 1}\n```\nDone.';
    expect(splitKynoReply(code, done: true).text, code);
    expect(splitKynoReply('Plain answer with `code`.', done: true).text, 'Plain answer with `code`.');
  });

  test('which food a question is about', () {
    for (final (q, food) in [
      ('how many calories in 2 roti and dal', '2 roti and dal'),
      ('How much protein does 100 g paneer have?', '100 g paneer'),
      ('calories in a samosa?', 'a samosa'),
      ('Kyno, what are the macros of goatlife oats', 'goatlife oats'),
      ('I just had 3 idli and sambar.', '3 idli and sambar'),
      ('log 200 g curd', '200 g curd'),
    ]) {
      expect(foodAskedAbout(q), food, reason: q);
    }
    for (final q in ['how much protein do I need in a day', 'I had a bad day', 'I had a good workout', 'how many calories do I burn on a walk', 'protein in my diet', 'how much calories in this', 'what should I eat', 'why is my bench stuck', 'log this', 'how many calories did I eat today']) {
      expect(foodAskedAbout(q), isNull, reason: q);
    }
  });

  group('readable on a phone', () {
    test('thousands always take a comma', () {
      expect(commaThousands('2\u2009335 kcal, 1\u202F200 and 12\u00A0345'), '2,335 kcal, 1,200 and 12,345');
      expect(commaThousands('Day 2 335 kcal, 10\u00A0g, 5\u20092335'), 'Day 2 335 kcal, 10\u00A0g, 5\u20092335');
    });
    test('a narrow table stays, a wide one becomes a list', () {
      const narrow = '| Day | kcal |\n|---|---|\n| Mon | 2,100 |\n| Tue | 1,950 |';
      expect(phoneTables(narrow), narrow);
      const wide = 'Options:\n| Food | Amount | kcal | Protein |\n|:--|--:|---|---|\n'
          '| Whey+milk | 1 scoop + 250 ml | 265 | 32 g |\n| **Paneer** | 100 g | 295 | 18 g |\n\nPick one.';
      expect(
        phoneTables(wide),
        'Options:\n\n- **Whey+milk**  \n  1 scoop + 250\u00A0ml, 265\u00A0kcal, 32\u00A0g protein\n'
        '- **Paneer**  \n  100\u00A0g, 295\u00A0kcal, 18\u00A0g protein\n\n\nPick one.',
      );
      expect(
        phoneTables('| Lift | Last session | Protein (g) | Next |\n|--|--|--|--|\n| Bench | 60 kg x 8 | 32 | - |'),
        '- **Bench**  \n  Last session: 60\u00A0kg x 8, 32\u00A0g protein\n',
      );
      expect(phoneTables('a | b, no table'), 'a | b, no table');
    });
  });
}
