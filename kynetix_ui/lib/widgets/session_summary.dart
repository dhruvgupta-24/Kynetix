import '../models/workout_session.dart';
import '../screens/workout_session_screen.dart' show skipReasonLabel;
import '../services/workout_service.dart';
import '../ui/k_format.dart';

// ─── Reading a saved session ──────────────────────────────────────────────────
// What a finished workout has to say, worked out once from the session and the
// history before it: its new bests, how it compares with last time, what
// changed from the plan, which muscles it worked and how each lift is moving.
// Words and numbers only (no widgets), so the session page, the history rows
// and their tests read the same answers.

// ── Words ─────────────────────────────────────────────────────────────────────

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _monthsLong = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// "Mon".
String weekdayShort(DateTime d) => _weekdays[d.weekday - 1].substring(0, 3);

/// "8 Dec", with the year only when it isn't this one: "8 Dec 2025".
String dayMonth(DateTime d, {DateTime? now}) =>
    '${d.day} ${_months[d.month - 1]}${d.year == (now ?? DateTime.now()).year ? '' : ' ${d.year}'}';

/// "Monday 8 December", with the year only when it isn't this one.
String longDate(DateTime d, {DateTime? now}) =>
    '${_weekdays[d.weekday - 1]} ${d.day} ${_monthsLong[d.month - 1]}'
    '${d.year == (now ?? DateTime.now()).year ? '' : ' ${d.year}'}';

/// For showing a line that may wrap: a number stays with its unit, a set in
/// one piece ("85 kg × 8") and a day with its month.
String unbroken(String s) => s.replaceAll(RegExp(r'(?<=\d) (?=[A-Za-z])| (?=×)|(?<=×) '), '\u00A0');

/// "45 s", "1 min 15 s", "28 min", "1 h 5 min".
String holdText(int seconds) {
  if (seconds < 60) return '$seconds s';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  if (h > 0) return m == 0 ? '$h h' : '$h h $m min';
  return s == 0 ? '$m min' : '$m min $s s';
}

/// "400 m", "2.5 km".
String distanceText(double metres) =>
    metres >= 1000 ? '${amount(metres / 1000)} km' : '${metres.round()} m';

/// What was moved in a set: "85 kg", "BW + 10 kg", "BW", or how long or how
/// far for a hold or a cardio set (their stored weight counts for nothing).
String loadText(SetEntry s) {
  if (s.isTimeOrDistance) {
    final m = s.distanceMeters;
    return m != null && m > 0 ? distanceText(m) : holdText(s.durationSeconds ?? 0);
  }
  // A set saved with no load at all was done with bodyweight.
  if (s.externalLoadKg == null && s.weight <= 0) return 'BW';
  return s.loadLabel;
}

/// How many: "8 reps", or how long a distance took. Empty for a plain hold.
String repsText(SetEntry s) {
  if (!s.isTimeOrDistance) return plural(s.reps, 'rep');
  final m = s.distanceMeters, d = s.durationSeconds;
  return m != null && m > 0 && d != null && d > 0 ? holdText(d) : '';
}

/// A whole set: "85 kg × 8", "BW × 12", "1 min 15 s", "5 km in 28 min".
String liftText(SetEntry s) {
  if (!s.isTimeOrDistance) return '${loadText(s)} × ${s.reps}';
  final took = repsText(s);
  return took.isEmpty ? loadText(s) : '${loadText(s)} in $took';
}

/// "a", "a and b", "a, b and c".
String listText(List<String> parts) => switch (parts.length) {
      0 => '',
      1 => parts.first,
      _ => '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}',
    };

// ── New bests ─────────────────────────────────────────────────────────────────

/// A record set in a session, with what it beat.
class SessionBest {
  const SessionBest({required this.exerciseId, required this.name, required this.set, required this.previous});
  final String exerciseId;
  final String name;
  final SetEntry set;
  final SetEntry previous;
}

/// One line per exercise: its best working set, if it beat every earlier
/// session's best. The app's one rule (WorkoutService.beatsPreviousBest, the
/// same as the finish screen): a first-ever lift is a baseline, not a best.
List<SessionBest> sessionBests(WorkoutSession session, WorkoutService service) {
  final out = <SessionBest>[];
  for (final e in session.entries) {
    if (e.isSkipped) continue;
    final prev = service.bestSetBefore(e.exercise.id, session.date);
    if (prev == null) continue;
    SetEntry? best;
    for (final s in e.sets) {
      if (!s.isMainWorkingSet || !WorkoutService.beatsPreviousBest(s, prev)) continue;
      if (best == null || s.estimatedOneRepMax > best.estimatedOneRepMax) best = s;
    }
    if (best != null) {
      out.add(SessionBest(exerciseId: e.exercise.id, name: e.exercise.name, set: best, previous: prev));
    }
  }
  return out;
}

/// The heaviest lift of the day by estimated max, for one line about the
/// session; null when nothing was lifted (holds and cardio only).
({String name, SetEntry set})? topLiftOf(WorkoutSession session) {
  ({String name, SetEntry set})? top;
  for (final e in session.entries) {
    if (e.isSkipped) continue;
    for (final s in e.sets) {
      if (!s.isMainWorkingSet || s.isTimeOrDistance) continue;
      final better = top == null ||
          s.estimatedOneRepMax > top.set.estimatedOneRepMax ||
          (s.estimatedOneRepMax == top.set.estimatedOneRepMax && s.reps > top.set.reps);
      if (better) top = (name: e.exercise.name, set: s);
    }
  }
  return top;
}

// ── The session's headline number ─────────────────────────────────────────────

/// Kilos moved: the number the finish screen and the share card show (working
/// and drop sets, never warm-ups). A session that moved no plates counts
/// reps instead, and one of holds or cardio alone counts sets.
({int value, String unit}) headlineOf(WorkoutSession session) {
  final kg = session.totalVolume.round();
  if (kg > 0) return (value: kg, unit: 'kg');
  final reps = repsOf(session);
  if (reps > 0) return (value: reps, unit: reps == 1 ? 'rep' : 'reps');
  final sets = session.totalSets;
  return (value: sets, unit: sets == 1 ? 'set' : 'sets');
}

/// Reps of every set that did work (warm-ups, holds and cardio aside).
int repsOf(WorkoutSession session) {
  var n = 0;
  for (final e in session.entries) {
    if (e.isSkipped) continue;
    for (final s in e.sets) {
      if (s.countsAsVolume && !s.isTimeOrDistance) n += s.reps;
    }
  }
  return n;
}

// ── Compared with last time ───────────────────────────────────────────────────

/// The last session of the same day before [session], if there is one.
WorkoutSession? previousOf(WorkoutSession session, WorkoutService service) {
  for (final s in service.sessionsForSplitDay(session.splitDayName)) {
    if (s.id != session.id && s.date.isBefore(session.date)) return s;
  }
  return null;
}

/// What changed since [before], and only what changed, as one sentence:
/// "963 kg less and 2 min longer than Push on 14 Dec."
String comparedWith(WorkoutSession session, WorkoutSession before, {DateTime? now}) {
  final changes = <String>[];
  final byReps = session.totalVolume <= 0;
  final diff = byReps
      ? repsOf(session) - repsOf(before)
      : session.totalVolume.round() - before.totalVolume.round();
  if (diff != 0) {
    final n = diff.abs();
    changes.add(byReps
        ? '${thousands(n)} ${diff > 0 ? 'more' : 'fewer'} ${n == 1 ? 'rep' : 'reps'}'
        : '${thousands(n)} kg ${diff > 0 ? 'more' : 'less'}');
  }
  final sets = session.totalSets - before.totalSets;
  if (sets != 0) {
    changes.add('${sets.abs()} ${sets > 0 ? 'more' : 'fewer'} ${sets.abs() == 1 ? 'set' : 'sets'}');
  }
  final a = session.durationMinutes, b = before.durationMinutes;
  if (a != null && b != null && a != b) {
    changes.add('${(a - b).abs()} min ${a > b ? 'longer' : 'shorter'}');
  }
  final day = before.splitDayName.trim();
  final then = '${day.isEmpty ? 'last time' : day} on ${dayMonth(before.date, now: now)}';
  if (changes.isEmpty) return 'Matched $then, ${byReps ? 'rep for rep' : 'kilo for kilo'}.';
  return '${listText(changes)} than $then.';
}

// ── Changes from the plan ─────────────────────────────────────────────────────

enum PlanChangeKind { skipped, missed, swapped, added }

/// One thing that went differently from the plan, as a sentence.
class PlanChange {
  const PlanChange(this.kind, this.text);
  final PlanChangeKind kind;
  final String text;
}

/// What was skipped, not reached, swapped or added. Empty when the session
/// went to plan (or had none), so the page says nothing at all.
List<PlanChange> planChangesOf(WorkoutSession session) {
  final out = <PlanChange>[];
  final done = {for (final e in session.entries) if (!e.isEmpty || e.isSubstitution) e.exercise.id};
  final replaced = {
    for (final e in session.entries)
      if (e.isSubstitution) ...[?e.substitutedForExerciseId, ?e.substitutedForExerciseName],
  };
  for (final e in session.entries) {
    final name = e.exercise.name;
    if (e.isSubstitution) {
      final was = e.substitutedForExerciseName?.trim() ?? '';
      out.add(PlanChange(
        PlanChangeKind.swapped,
        was.isEmpty ? 'Swapped in $name.' : 'Swapped $was for $name.',
      ));
    } else if (e.isTemporaryAddition && !e.isEmpty) {
      out.add(PlanChange(PlanChangeKind.added, 'Added $name.'));
    }
    if (e.isSkipped) {
      final why = skipReasonLabel(e.skipReason?.trim() ?? '');
      out.add(PlanChange(PlanChangeKind.skipped, why.isEmpty ? 'Skipped $name.' : 'Skipped $name. $why.'));
    }
  }
  for (final p in session.plannedExercises ?? const []) {
    if (done.contains(p.id) || replaced.contains(p.id) || replaced.contains(p.name)) continue;
    out.add(PlanChange(PlanChangeKind.missed, "Didn't get to ${p.name}."));
  }
  return out;
}

// ── Muscles ───────────────────────────────────────────────────────────────────

/// Working sets per muscle, most first (warm-ups and skipped lifts aside).
List<({String muscle, int sets})> musclesOf(WorkoutSession session) {
  final sets = <String, int>{};
  for (final e in session.entries) {
    if (e.isSkipped) continue;
    final n = e.logicalSets.where((g) => !g.isWarmUp).length;
    if (n > 0) sets.update(e.exercise.muscleGroup, (v) => v + n, ifAbsent: () => n);
  }
  // A stable order: equal muscles stay in the order they were trained.
  final keys = sets.keys.toList();
  final out = [for (final k in keys) (muscle: k, sets: sets[k]!)];
  out.sort((a, b) => a.sets == b.sets ? keys.indexOf(a.muscle) - keys.indexOf(b.muscle) : b.sets - a.sets);
  return out;
}

// ── How a lift is moving ──────────────────────────────────────────────────────

/// What a lift is judged by: its estimated max, or for moves without a load
/// the most reps, the longest hold or the farthest distance.
enum LiftMeasure { estimatedMax, reps, time, distance }

/// One session of a lift: its value and the set behind it.
class LiftPoint {
  const LiftPoint(this.date, this.value, this.set);
  final DateTime date;
  final double value;
  final SetEntry set;
}

/// A lift up to and including one session, oldest first.
class LiftHistory {
  const LiftHistory({required this.measure, required this.points, required this.records});

  final LiftMeasure measure;
  final List<LiftPoint> points;

  /// Indexes in [points] that beat everything before them. Only an estimated
  /// max can be a record; that is the app's one rule for a new best.
  final Set<int> records;

  LiftPoint get latest => points.last;

  bool get _bodyweight => latest.set.externalLoadKg != null;

  /// The measure and its value: "Estimated max 80 kg", "Longest hold 45 s".
  String valueText(LiftPoint p) => switch (measure) {
        LiftMeasure.estimatedMax when _bodyweight && p.value <= 0 => 'Bodyweight only',
        LiftMeasure.estimatedMax => 'Estimated max ${_bodyweight ? 'BW + ' : ''}${amount(p.value)} kg',
        LiftMeasure.reps => 'Most reps ${p.value.round()}',
        LiftMeasure.time => 'Longest ${holdText(p.value.round())}',
        LiftMeasure.distance => 'Farthest ${distanceText(p.value)}',
      };

  /// One plain line: where the lift stands and which way it went.
  /// "Estimated max 80 kg, up 2.5 kg since 8 Dec".
  String summary({DateTime? now}) {
    final head = valueText(latest);
    if (points.length < 2) return '$head, first time logged';
    final before = points[points.length - 2];
    final diff = latest.value - before.value;
    if (_text(diff.abs()) == _text(0)) {
      // Flat: say how long it has been, not only that it is.
      var i = points.length - 2;
      while (i > 0 && _text((points[i - 1].value - latest.value).abs()) == _text(0)) {
        i--;
      }
      final since = dayMonth(points[i].date, now: now);
      return i == points.length - 2 ? '$head, same as $since' : '$head, steady since $since';
    }
    return '$head, ${diff > 0 ? 'up' : 'down'} ${_text(diff.abs())} since ${dayMonth(before.date, now: now)}';
  }

  /// How far it moved over its last [sessions] sessions, in its own unit:
  /// above zero is better.
  double changeOver(int sessions) =>
      latest.value - points[points.length < sessions ? 0 : points.length - sessions].value;

  /// [changeOver] in words: "+6.3 kg", "-1 rep", "Steady".
  String changeText(int sessions) {
    final d = changeOver(sessions);
    if (points.length < 2 || _text(d.abs()) == _text(0)) return 'Steady';
    return '${d > 0 ? '+' : '-'}${_text(d.abs())}';
  }

  /// The session that went best.
  LiftPoint get bestPoint => points.reduce((a, b) => b.value > a.value ? b : a);

  /// The measure by name, for a heading: "Estimated max".
  String get measureName => switch (measure) {
        LiftMeasure.estimatedMax => 'Estimated max',
        LiftMeasure.reps => 'Most reps',
        LiftMeasure.time => 'Longest time',
        LiftMeasure.distance => 'Farthest distance',
      };

  String _text(double v) => switch (measure) {
        LiftMeasure.estimatedMax => '${amount(v)} kg',
        LiftMeasure.reps => plural(v.round(), 'rep'),
        LiftMeasure.time => holdText(v.round()),
        LiftMeasure.distance => distanceText(v),
      };

  /// The last [n] sessions, with their records re-indexed.
  LiftHistory last(int n) {
    if (points.length <= n) return this;
    final cut = points.length - n;
    return LiftHistory(
      measure: measure,
      points: points.sublist(cut),
      records: {for (final r in records) if (r >= cut) r - cut},
    );
  }
}

/// [entry] in the light of every earlier session that trained it; null when
/// it has no sets of its own. Skipped days are left out: a day off is not a
/// lift of 0 kg.
LiftHistory? liftHistory(ExerciseEntry entry, DateTime date, WorkoutService service) {
  if (entry.isSkipped || entry.sets.isEmpty) return null;
  final past = service
      .historyFor(entry.exercise.id, limit: null)
      .where((h) => !h.entry.isSkipped && h.entry.sets.isNotEmpty && h.date.isBefore(date))
      .toList();
  return liftHistoryOf([...past, (date: date, entry: entry)]);
}

/// The same for any run of logged entries, in any order.
LiftHistory? liftHistoryOf(List<({DateTime date, ExerciseEntry entry})> logs) {
  final sorted = logs.where((h) => !h.entry.isSkipped && h.entry.sets.isNotEmpty).toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  if (sorted.isEmpty) return null;

  Iterable<SetEntry> setsOf(ExerciseEntry e) {
    final working = e.sets.where((s) => s.isMainWorkingSet);
    return working.isEmpty ? e.sets : working;
  }

  bool any(bool Function(SetEntry) test) => sorted.any((h) => setsOf(h.entry).any(test));
  final measure = any((s) => s.estimatedOneRepMax > 0)
      ? LiftMeasure.estimatedMax
      : any((s) => (s.distanceMeters ?? 0) > 0)
          ? LiftMeasure.distance
          : any((s) => (s.durationSeconds ?? 0) > 0)
              ? LiftMeasure.time
              : LiftMeasure.reps;
  double value(SetEntry s) => switch (measure) {
        LiftMeasure.estimatedMax => s.estimatedOneRepMax,
        LiftMeasure.reps => s.isTimeOrDistance ? 0 : s.reps.toDouble(),
        LiftMeasure.time => (s.durationSeconds ?? 0).toDouble(),
        LiftMeasure.distance => s.distanceMeters ?? 0,
      };

  final points = <LiftPoint>[
    for (final h in sorted)
      () {
        final top = setsOf(h.entry).reduce((a, b) => value(b) > value(a) ? b : a);
        return LiftPoint(h.date, value(top), top);
      }(),
  ];
  final records = <int>{};
  if (measure == LiftMeasure.estimatedMax) {
    var best = points.first.value;
    for (var i = 1; i < points.length; i++) {
      if (points[i].value > best + 0.01) {
        records.add(i);
        best = points[i].value;
      }
    }
  }
  return LiftHistory(measure: measure, points: points, records: records);
}
