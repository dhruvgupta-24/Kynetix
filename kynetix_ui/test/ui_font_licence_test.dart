import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// main.dart lists every bundled font's SIL OFL text on the licence page. The
// texts must ship as assets, or the licence page fails to load them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Inter and Bricolage Grotesque licences are bundled', () async {
    final inter = await rootBundle.loadString('assets/fonts/inter/OFL.txt');
    expect(inter, contains('SIL Open Font License'));
    final bricolage = await rootBundle.loadString('assets/fonts/bricolage/OFL.txt');
    expect(bricolage, contains('Bricolage Grotesque'));
    expect(bricolage, contains('SIL Open Font License'));
  });
}
