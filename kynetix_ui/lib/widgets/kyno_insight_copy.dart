import '../ui/k_format.dart';

// What the "Kyno noticed" card prints under its headline.
//
// The analysis writes its findings as one line that names the lift and speaks
// in shorthand ("Lat Pulldown: e1RM increased from 22.8kg to 26.0kg"). The
// insight keeps that line as it is, because the lift's name is read back out
// of it; the card's headline already says which lift it is, so here the same
// facts are put the way a coach would say them.

final RegExp _climbed = RegExp(r'^e1RM increased from ([\d.]+) ?kg to ([\d.]+) ?kg$');
final RegExp _stalled = RegExp(r'^Stalled at ([\d.]+) ?kg × (\d+) for ');
final RegExp _gluedUnit = RegExp(r'(\d)(kg|g)\b');

/// [evidence] in plain words, for a card headed [title].
String plainInsightEvidence({required String title, required String evidence}) {
  var text = evidence.trim();
  // The headline names the lift; don't say it again.
  final colon = text.indexOf(': ');
  if (colon > 0 && title.startsWith(text.substring(0, colon))) {
    text = text.substring(colon + 2);
  }

  final up = _climbed.firstMatch(text);
  if (up != null) {
    return 'Your estimated max went from ${_number(up[1]!)} to ${_number(up[2]!)} kg.';
  }
  final flat = _stalled.firstMatch(text);
  if (flat != null) {
    // A stall is three sessions in a row on the same top set.
    final kg = double.tryParse(flat[1]!) ?? 0;
    final reps = int.parse(flat[2]!);
    final top = kg == 0 ? '${plural(reps, 'rep')} at bodyweight' : '${amount(kg)} kg × $reps';
    return 'Your last three sessions all topped out at $top.';
  }
  return text.replaceAllMapped(_gluedUnit, (m) => '${m[1]} ${m[2]}');
}

String _number(String raw) {
  final v = double.tryParse(raw);
  return v == null ? raw : amount(v);
}
