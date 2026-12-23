import 'dart:math' as math;

import '../models/exercise_definition.dart';
import '../models/workout_split.dart';
import 'exercise_identity.dart';

// ─── Finding exercises that are the same one ──────────────────────────────────
// Two confidences. The same name (however it is spelled, spaced or
// pluralised) is the same exercise and is joined for the person. A name that
// is only close is a question, never a change.

/// A library entry with its name already in [ExerciseDuplicates.words].
typedef NamedExercise = ({List<String> words, ExerciseDefinition definition});

/// Two exercises that look like one: [from] would be folded into [into].
class DuplicateSuggestion {
  const DuplicateSuggestion(this.from, this.into);
  final Exercise from, into;
}

class ExerciseDuplicates {
  const ExerciseDuplicates._();

  static final _spellings = <(RegExp, String)>[
    (RegExp(r'\bdumb+ells?\b|\bdumb+els?\b|\bdbs?\b'), 'dumbbell'),
    (RegExp(r'\bbar ?bells?\b|\bbb\b'), 'barbell'),
    (RegExp(r'\bpull ?ups?\b'), 'pull up'),
    (RegExp(r'\bchin ?ups?\b'), 'chin up'),
    (RegExp(r'\bpush ?ups?\b'), 'push up'),
    (RegExp(r'\bsit ?ups?\b'), 'sit up'),
    (RegExp(r'\bpush ?downs?\b'), 'pushdown'),
    (RegExp(r'\bpull ?downs?\b'), 'pulldown'),
    (RegExp(r'\bpull ?overs?\b'), 'pullover'),
    (RegExp(r'\bskull ?crushers?\b'), 'skull crusher'),
    (RegExp(r'\bfl(?:ys|yes|ies|ye)\b'), 'fly'),
    (RegExp(r'\btriceps?\b'), 'tricep'),
    (RegExp(r'\bbiceps?\b'), 'bicep'),
    (RegExp(r'\bpec ?de[ck]s?\b'), 'pec dec'),
    (RegExp(r'\bt ?bar\b'), 'tbar'),
  ];

  /// The words of [name], each in one spelling and the singular.
  static List<String> words(String name) {
    var s = name.toLowerCase().replaceAll(RegExp(r"['’]"), '').replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    for (final (re, to) in _spellings) {
      s = s.replaceAll(re, to);
    }
    return [
      for (final w in s.split(' '))
        if (w.isNotEmpty) w.length > 3 && w.endsWith('s') && !w.endsWith('ss') ? w.substring(0, w.length - 1) : w,
    ];
  }

  /// Equal for names that are the same name.
  static String nameKey(String name) => words(name).join(' ');

  static const _families = [
    {'back', 'upper back', 'lats', 'traps', 'spine', 'lower back'},
    {'shoulders', 'rear delts', 'traps'},
    {'quads', 'hamstrings', 'glutes', 'adductors', 'abductors', 'calves', 'legs'},
    {'biceps', 'forearms', 'arms'},
    {'triceps', 'arms'},
    {'core', 'abs'},
  ];

  /// Whether two muscle labels can be the same exercise's.
  static bool muscleFits(String a, String b) {
    final x = a.toLowerCase().trim(), y = b.toLowerCase().trim();
    return x == y || x.isEmpty || y.isEmpty || x == 'other' || y == 'other' || _families.any((f) => f.contains(x) && f.contains(y));
  }

  /// The one library exercise each name belongs to; null where two different
  /// exercises share the name.
  static Map<String, Exercise?> libraryNames(Iterable<ExerciseDefinition> library) {
    final out = <String, Exercise?>{};
    void put(String name, Exercise e) {
      final key = nameKey(name);
      if (key.isEmpty) return;
      final known = out[key];
      if (out.containsKey(key) && known?.id != e.id) {
        out[key] = null;
      } else {
        out[key] = e;
      }
    }

    final byId = <String, Exercise>{};
    for (final d in library) {
      if (d.id.startsWith('custom_')) continue;
      final e = byId[d.id] = plainly(d);
      put(d.canonicalName, e);
      if (d.displayName != d.canonicalName) put(d.displayName, e);
    }
    // The names the app's own plans use ("Flat Bench Press", "Pec Dec").
    for (final own in deduplicatedLibrary) {
      final id = ExerciseIdentity.libraryTwins[own.id] ?? own.id;
      put(own.name, byId[id] ?? deduplicatedLibrary.firstWhere((e) => e.id == id));
    }
    return out;
  }

  /// Custom exercises whose name says they are another custom one or a
  /// library exercise. [logged] is how many workouts each id appears in: the
  /// copy with the most history is the one that stays.
  static List<ExerciseMerge> sameName({
    required List<Exercise> customs,
    required Map<String, int> logged,
    required Map<String, Exercise?> library,
    required bool Function(String id) settled,
    required DateTime at,
  }) {
    final out = <ExerciseMerge>[];
    final groups = <String, List<Exercise>>{};
    for (final e in customs) {
      if (settled(e.id)) continue;
      final key = nameKey(e.name);
      if (key.isEmpty) continue;
      final own = library[key];
      if (own != null && muscleFits(own.muscleGroup, e.muscleGroup)) {
        out.add(ExerciseMerge(from: e, into: own, at: at, auto: true));
      } else {
        groups.putIfAbsent(key, () => []).add(e);
      }
    }
    for (final same in groups.values) {
      if (same.length < 2) continue;
      // Most logged first, then the older one.
      final order = same.indexed.toList()
        ..sort((a, b) {
          final byUse = (logged[b.$2.id] ?? 0).compareTo(logged[a.$2.id] ?? 0);
          return byUse != 0 ? byUse : a.$1.compareTo(b.$1);
        });
      final keep = order.first.$2;
      for (final (_, e) in order.skip(1)) {
        if (muscleFits(keep.muscleGroup, e.muscleGroup)) out.add(ExerciseMerge(from: e, into: keep, at: at, auto: true));
      }
    }
    return out;
  }

  /// Words that make a different exercise when only one name has them.
  static const _variant = {
    'reverse', 'one', 'single', 'alternate', 'alternating', 'incline', 'decline', 'close', 'wide', 'narrow', 'neutral', 'hammer',
    'front', 'rear', 'behind', 'overhead', 'kneeling', 'assisted', 'weighted', 'jump', 'half', 'full', 'cross', 'twisting', 'hang', //
  };
  static const _equipment = {
    'barbell', 'dumbbell', 'cable', 'machine', 'lever', 'smith', 'band', 'kettlebell', 'ez', 'rope', 'bodyweight', 'trap', //
  };

  static final Map<String, Exercise> _plain = {for (final e in deduplicatedLibrary) e.id: e};

  /// [d] under the app's own name for it, where it has one ("Bench Press").
  static Exercise plainly(ExerciseDefinition d) => _plain[d.id] ?? d.toExercise();

  /// The library with its names split into words, once.
  static List<NamedExercise> named(Iterable<ExerciseDefinition> library) => [
        for (final d in library)
          if (!d.id.startsWith('custom_')) (words: words(d.canonicalName), definition: d),
      ];

  /// The one exercise [name] is probably another name for: the person's own
  /// first, then the library's. Null when nothing is close, or when two fit
  /// equally well.
  static Exercise? closest(
    String name,
    String muscle, {
    required Iterable<Exercise> customs,
    required Iterable<NamedExercise> library,
  }) {
    final mine = words(name);
    if (mine.isEmpty) return null;
    Exercise? Function()? best;
    String? bestId;
    var score = 0.0, tie = false;
    void offer(String id, String theirMuscle, List<String> theirs, Exercise? Function() get) {
      if (!muscleFits(muscle, theirMuscle)) return;
      final s = likeness(mine, theirs);
      if (s < 0.72 || s < score) return;
      tie = s == score && bestId != null && bestId != id;
      score = s;
      bestId = id;
      best = get;
    }

    for (final e in customs) {
      offer(e.id, e.muscleGroup, words(e.name), () => e);
    }
    for (final n in library) {
      offer(n.definition.id, n.definition.muscleGroup, n.words, () => plainly(n.definition));
    }
    return tie ? null : best?.call();
  }

  /// Custom exercises that are probably another one, for the person to
  /// confirm. At most one guess each, and none when two fit equally well.
  /// Of two of the person's own, the one spelled right stays, then the one
  /// logged more ([logged]). [meant] knows gym words for the same movement
  /// ("skull crusher" is a lying triceps extension).
  static List<DuplicateSuggestion> similar({
    required List<Exercise> customs,
    required Iterable<NamedExercise> library,
    required Map<String, int> logged,
    required bool Function(String id) settled,
    Exercise? Function(Exercise custom)? meant,
  }) {
    final out = <DuplicateSuggestion>[];
    final open = [for (final e in customs) if (!settled(e.id)) e];
    final taken = <String>{};
    final spelled = {for (final n in library) ...n.words};
    int standing(Exercise e) => 1000000 * words(e.name).where(spelled.contains).length + (logged[e.id] ?? 0);
    for (final (i, e) in open.indexed) {
      if (taken.contains(e.id)) continue;
      // The library's exercise first, so two copies of it are one question
      // each, not a chain of them.
      final into = closest(e.name, e.muscleGroup, customs: const [], library: library) ??
          meant?.call(e) ??
          closest(
            e.name,
            e.muscleGroup,
            customs: open.skip(i + 1).where((x) => !taken.contains(x.id)),
            library: const [],
          );
      if (into == null || into.id == e.id) continue;
      final flip = into.id.startsWith('custom_') && standing(e) > standing(into);
      out.add(flip ? DuplicateSuggestion(into, e) : DuplicateSuggestion(e, into));
      taken.add(e.id);
      if (into.id.startsWith('custom_')) taken.add(into.id);
    }
    return out;
  }

  /// 0 to 1: how likely [a] names the same exercise as [b]. Every word of
  /// [a] has to be in [b] (give or take a typo), on the same equipment.
  static double likeness(List<String> a, List<String> b) {
    final left = List.of(b);
    var hits = 0.0;
    for (final w in a) {
      final at = left.indexWhere((x) => x == w);
      if (at >= 0) {
        left.removeAt(at);
        hits++;
        continue;
      }
      final near = left.indexWhere((x) => _typo(w, x));
      if (near < 0) return 0;
      left.removeAt(near);
      hits += 0.94;
    }
    // "Smith" missing from one side is another machine.
    final mine = a.where(_equipment.contains).toSet();
    if (mine.isNotEmpty && left.any(_equipment.contains)) return 0;
    if (mine.isEmpty && left.any(_equipment.contains)) hits -= 0.5;
    final variants = left.where(_variant.contains).length;
    return math.max(0, 2 * hits / (a.length + b.length) - 0.3 * variants);
  }

  /// One slip of the finger apart (two in a long word).
  static bool _typo(String a, String b) {
    if (a.length < 3 || b.length < 3 || (a.length - b.length).abs() > 1) return false;
    final allowed = math.min(a.length, b.length) >= 8 ? 2 : 1;
    // A three-letter word must keep its first letter: "fky" is "fly", "row"
    // is not "bow".
    if (a[0] != b[0]) return false;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = [i, ...List.filled(b.length, 0)];
      for (var j = 1; j <= b.length; j++) {
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce(math.min);
      }
      prev = cur;
    }
    return prev.last <= allowed;
  }
}
