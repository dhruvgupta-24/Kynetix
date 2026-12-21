import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/services/item_parser.dart';

String _read(String text) =>
    ItemParser.parse(text).map((i) => '${i.quantity} ${i.unit} ${i.normalizedName}').join(' | ');

void main() {
  group('"slices" right after a number is the unit, not a food', () {
    test('2 slices bread / 2 slices of bread are one food: two slices of bread', () {
      for (final t in ['2 slices bread', '2 slices of bread', '2 slice bread', '2 bread slices']) {
        final items = ItemParser.parse(t);
        expect(items, hasLength(1), reason: '$t => ${_read(t)}');
        expect(items.single.normalizedName, 'bread', reason: t);
        expect(items.single.quantity, 2, reason: t);
        expect(items.single.unit, startsWith('slice'), reason: t);
      }
    });

    test('inside a meal it still splits where a new food starts', () {
      final items = ItemParser.parse('2 egg omelette with 2 slices bread');
      expect(items.map((i) => i.normalizedName), ['egg omelette', 'bread'], reason: _read('2 egg omelette with 2 slices bread'));
      expect(items.last.quantity, 2);
    });

    test('"bread slices" followed by a dish still splits off the dish', () {
      final items = ItemParser.parse('2 bread slices dal');
      expect(items.map((i) => i.normalizedName), ['bread', 'dal'], reason: _read('2 bread slices dal'));
    });
  });
}
