import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_format.dart';

void main() {
  test('bold with a space inside its marks still reads as bold', () {
    expect(tightBold('around **130 g + ** on'), 'around **130 g +**  on');
    expect(tightBold('**\u202F40 kg\u00A0**now'), '\u202F**40 kg**\u00A0now');
  });
  test('good Markdown, half a reply and plain stars are left alone', () {
    for (final s in [
      '**a** and **b** then **c**',
      'streaming **half a wo',
      '**done** then **half',
      '* a list\n* of two',
      '2 * 3 ** 4',
      '',
    ]) {
      expect(tightBold(s), s);
    }
  });
}
