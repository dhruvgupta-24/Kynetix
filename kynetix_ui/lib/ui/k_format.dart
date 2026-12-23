// Small display helpers so numbers and counts read the same everywhere.

/// "1 set", "3 sets", "1 exercise". Pass [plural] for irregular words.
String plural(num count, String singular, {String? plural}) {
  final c = count is double && count == count.roundToDouble() ? count.toInt() : count;
  final word = c == 1 ? singular : (plural ?? '${singular}s');
  return '$c $word';
}

/// Whole-number display (rounds, never truncates): 201.6 → "202".
String whole(num value) => value.round().toString();

/// Grams/ml with at most one decimal and no trailing ".0": 40.0 → "40", 12.5 → "12.5".
String amount(num value) {
  final r = (value * 10).round() / 10;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(1);
}

/// Whole number with thousands separators (rounds): 2181.4 → "2,181".
String thousands(num value) {
  final n = value.round();
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// A weight for reading: 57.5 → "57.5 kg", 6783 → "6,783 kg".
String kgText(num value) => '${value.abs() >= 1000 ? thousands(value) : amount(value)} kg';

/// Time since something, the way you'd say it: "just now", "7 h ago",
/// "yesterday", "5 days ago", "3 weeks ago". Days count midnights, so
/// something from last night is "yesterday" even at 8 am.
String agoText(DateTime then, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final d = n.difference(then);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(then.year, then.month, then.day)).inHours / 24;
  final whole = days.round();
  if (whole == 0) return '${d.inHours} h ago';
  if (whole == 1) return 'yesterday';
  if (whole < 14) return '$whole days ago';
  if (whole < 60) return '${whole ~/ 7} weeks ago';
  return '${whole ~/ 30} months ago';
}

/// Kynetix never shows an em dash: AI replies and imported text get commas
/// instead. "Dal, rice — 420 kcal" → "Dal, rice, 420 kcal".
String noEmDash(String s) {
  final dash = String.fromCharCode(0x2014);
  if (!s.contains(dash)) return s;
  return s
      .replaceAll(RegExp(r'\s*' + dash + r'\s*'), ', ')
      .replaceAll(', ,', ',');
}

final RegExp _looseBold = RegExp(r'\*\*(\s*)([^*\n]+?)(\s*)\*\*');

/// Bold the way the model meant it. "**130 g + **" is not bold in Markdown
/// (no space may touch the marks) and would show its asterisks; the spaces
/// move outside.
String tightBold(String s) => s.replaceAllMapped(_looseBold, (m) => '${m[1]}**${m[2]}**${m[3]}');

/// "2 335" with a thin or fixed space, as some models write it, becomes
/// "2,335" like every other number in the app. A normal space is left alone:
/// "day 2 335 kcal" is two numbers.
String commaThousands(String s) =>
    s.replaceAllMapped(RegExp('(\\d)[\u2009\u202F\u00A0](?=\\d{3}(?!\\d))'), (m) => '${m[1]},');

/// How a food's amount reads: "2 pcs", "150 g", "1 bowl".
String foodAmount(double q, String unit) {
  final n = q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(q * 2 == (q * 2).roundToDouble() ? 1 : 2);
  return switch (unit) {
    'serving' || 'piece' => q == 1 ? '1 pc' : '$n pcs',
    _ => '$n $unit',
  };
}

/// Most characters a table row can hold on a phone before words break.
const int _tableChars = 34;

final RegExp _tableRow = RegExp(r'^\s*\|.*\|\s*$');
final RegExp _tableRule = RegExp(r'^\s*\|?[\s:|-]*-[\s:|-]*\|?\s*$');

/// One cell of a table as part of a sentence: ("Protein (g)", "32") reads
/// "32 g protein", ("Amount", "250 ml") just "250 ml".
String _fact(String head, String value) {
  final h = head.toLowerCase().replaceAll(RegExp(r'\s*\(.*\)'), '').trim();
  final number = RegExp(r'^[~≈]?[\d.,]+$').hasMatch(value);
  final text = switch (h) {
    'amount' || 'quantity' || 'qty' || 'serving' || 'portion' || 'size' || '' => value,
    'kcal' || 'calories' || 'cal' || 'energy' => number ? '$value kcal' : value,
    'protein' || 'carbs' || 'fat' || 'fiber' || 'fibre' when number => '$value g $h',
    'protein' || 'carbs' || 'fat' || 'fiber' || 'fibre' when value.endsWith('g') => '$value $h',
    _ => '$head: $value',
  };
  // A number never parts from its unit at the end of a line.
  return text.replaceAllMapped(RegExp(r'(\d) (kcal|kg|g|ml)\b'), (m) => '${m[1]}\u00A0${m[2]}');
}

/// Markdown tables that fit a phone stay tables; a wider one becomes a list,
/// one item a row with its first cell as the name, so no word is ever split
/// down a narrow column.
String phoneTables(String md) {
  if (!md.contains('|')) return md;
  List<String> cells(String line) {
    var t = line.trim();
    if (t.startsWith('|')) t = t.substring(1);
    if (t.endsWith('|')) t = t.substring(0, t.length - 1);
    return [for (final c in t.split('|')) c.trim()];
  }

  String plain(String c) => c.replaceAll(RegExp(r'[*_`]'), '');
  final lines = md.split('\n');
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final isTable = _tableRow.hasMatch(lines[i]) && i + 1 < lines.length && _tableRule.hasMatch(lines[i + 1]);
    if (!isTable) {
      out.add(lines[i]);
      continue;
    }
    final head = cells(lines[i]);
    final rows = <List<String>>[];
    var j = i + 2;
    for (; j < lines.length && lines[j].trimLeft().startsWith('|'); j++) {
      rows.add(cells(lines[j]));
    }
    final widest = [
      for (var c = 0; c < head.length; c++)
        [head, ...rows].map((r) => c < r.length ? plain(r[c]).length : 0).reduce((a, b) => a > b ? a : b),
    ];
    if (head.length <= 3 && widest.fold(0, (a, b) => a + b) <= _tableChars) {
      out.addAll(lines.sublist(i, j));
    } else {
      if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
      for (final r in rows) {
        final facts = [
          for (var c = 1; c < r.length; c++)
            if (r[c].isNotEmpty && r[c] != '-') _fact(c < head.length ? plain(head[c]) : '', r[c]),
        ];
        final name = plain(r.first);
        out.add('- ${name.isEmpty ? '' : '**$name**'}${facts.isEmpty ? '' : '${name.isEmpty ? '' : '  \n  '}${facts.join(', ')}'}');
      }
      out.add('');
    }
    i = j - 1;
  }
  return out.join('\n');
}
