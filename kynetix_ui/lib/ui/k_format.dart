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
