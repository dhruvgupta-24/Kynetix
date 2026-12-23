import '../data/exercise_classification.dart';
import '../models/workout_split.dart' show ExerciseType;
import 'exercise_query_normalizer.dart';

/// Finds the library exercise a user-made name means, so a custom exercise
/// can borrow its demo. Two names match only when they say the same thing in
/// other words: word order, plurals, gym shorthand and a one-letter typo do
/// not matter, any other word does. A name with a word the library does not
/// know matches nothing, because a wrong demo is worse than none.
class ExerciseNameMatcher {
  /// [names] in order of preference: when two names say the same thing, the
  /// first one wins. [kitOf] tells what an exercise's demo is done with.
  ExerciseNameMatcher(Iterable<({String name, String id})> names, {required this.kitOf}) {
    for (final n in names) {
      final words = _words(n.name);
      if (words.isEmpty) continue;
      _byKey.putIfAbsent(_key(words), () => n.id);
      _vocabulary.addAll(words);
    }
  }

  final EquipmentKind Function(String id) kitOf;
  final Map<String, String> _byKey = {};
  final Set<String> _vocabulary = {};

  /// The id of the exercise [name] means, or null. [type] is what the user
  /// said it is loaded with; it fills in equipment the name leaves out.
  String? match(String name, {ExerciseType? type, String? muscle}) {
    final words = [for (final w in _words(name)) _corrected(w)];
    if (words.isEmpty || words.any((w) => !_vocabulary.contains(w))) return null;

    final named = words.any(_kitWords.contains);
    final said = named ? null : kitSaid(name, type: type, muscle: muscle);

    // Standing is what a gym name means when it gives no position.
    for (final extra in const [<String>[], ['standing']]) {
      final wanted = [...words, ...extra];
      final hit = _byKey[_key(wanted)];
      if (hit != null && sameKit(said, kitOf(hit))) return hit;

      if (words.contains('lever')) {
        // "Leg press machine" is the leg press, if that is on a machine.
        final bare = _byKey[_key([...wanted]..remove('lever'))];
        if (bare != null && kitOf(bare) == EquipmentKind.machine) return bare;
      }
      // One bare word ("bench") is no lift until the kit is told.
      if (named || (words.length < 2 && said == null)) continue;
      final kit = ExerciseClassifier.classify(name: name, muscle: muscle, storedType: type).equipment;
      final hits = {
        for (final w in _wordsFor(kit)) ?_byKey[_key([...wanted, w])],
      };
      // Cable and machine both have one: the name does not say which.
      if (hits.length > 1) return null;
      if (hits.isNotEmpty) return hits.single;
    }
    return null;
  }

  /// The kit the user gave [name], or null when they only said "isolation".
  static EquipmentKind? kitSaid(String name, {ExerciseType? type, String? muscle}) =>
      type == null || type == ExerciseType.isolation
          ? null
          : ExerciseClassifier.classify(name: name, muscle: muscle, storedType: type).equipment;

  /// False when a demo on [shown] would show other kit than was [said].
  static bool sameKit(EquipmentKind? said, EquipmentKind shown) {
    if (said == null || said == EquipmentKind.unknown || shown == EquipmentKind.unknown) return true;
    const bars = {EquipmentKind.barbell, EquipmentKind.ezBar, EquipmentKind.trapBar};
    const stacks = {
      EquipmentKind.cable, EquipmentKind.machine, EquipmentKind.cardioMachine, EquipmentKind.smithMachine,
    };
    if (bars.contains(said)) return bars.contains(shown);
    if (said == EquipmentKind.cableOrMachine) return stacks.contains(shown);
    return said == shown;
  }

  static const _kitWords = {
    'barbell', 'ez', 'trapbar', 'smith', 'dumbbell', 'kettlebell', 'cable', 'lever', 'band',
  };

  static List<String> _wordsFor(EquipmentKind kind) => switch (kind) {
        EquipmentKind.barbell => const ['barbell'],
        EquipmentKind.ezBar => const ['ez'],
        EquipmentKind.trapBar => const ['trapbar'],
        EquipmentKind.smithMachine => const ['smith'],
        EquipmentKind.dumbbell => const ['dumbbell'],
        EquipmentKind.kettlebell => const ['kettlebell'],
        EquipmentKind.cable => const ['cable'],
        EquipmentKind.machine => const ['lever'],
        EquipmentKind.cableOrMachine => const ['cable', 'lever'],
        EquipmentKind.band => const ['band'],
        _ => const [],
      };

  /// The library word one typo away from [word], if there is exactly one.
  String _corrected(String word) {
    if (word.length < 3 || _vocabulary.contains(word)) return word;
    final near = [
      for (final v in _vocabulary)
        if (v[0] == word[0] &&
            (v.length - word.length).abs() <= 1 &&
            ExerciseQueryNormalizer.levenshteinDistance(v, word) == 1)
          v,
    ];
    return near.length == 1 ? near.single : word;
  }

  /// What [words] say, whatever their order and without the words a gym name
  /// may leave out of the same lift.
  static String _key(List<String> words) {
    final has = words.toSet();
    final angled = has.contains('press') && (has.contains('incline') || has.contains('decline'));
    final kept = [
      for (final w in words)
        if (!(angled && (w == 'bench' || w == 'chest')) &&
            !(w == 'flat' && has.contains('bench')) &&
            !(w == 'biceps' && has.contains('curl')) &&
            !(w == 'triceps' && has.contains('kickback')) &&
            !((w == 'lat' || w == 'lateral') && has.contains('pulldown')))
          w,
    ];
    return ((kept.length > 1 ? kept : [...words])..sort()).join(' ');
  }

  static final _upOrDown = RegExp(r'\b(pull|push|chin|sit|step|muscle) ?(up|down)s?\b');

  /// Different ways to write one thing, before the text is cut into words.
  static final List<(RegExp, String)> _phrases = [
    (RegExp(r'\bpress ?downs?\b'), 'pushdown'),
    (RegExp(r'\bskull ?crushers?\b'), 'lying triceps extension'),
    (RegExp(r'\b(single|1|one) ?(arm|hand)(ed)?\b'), 'one arm'),
    (RegExp(r'\b(single|1|one) ?leg(ged)? split squats?\b'), 'bulgarian split squat'),
    (RegExp(r'\b(single|1|one) ?leg(ged)?\b'), 'one leg'),
    (RegExp(r'\blow to high\b'), 'low'),
    (RegExp(r'\bpec ?de(c|ck)\b'), 'pecdeck'),
    (RegExp(r'\bt ?bar\b'), 'tbar'),
    (RegExp(r'\bv ?bar\b'), 'vbar'),
    (RegExp(r'\bcross ?overs?\b'), 'crossover'),
    (RegExp(r'\b(trap|hex) ?bar\b'), 'trapbar'),
    (RegExp(r'\bez ?(bar|barbell)\b'), 'ez'),
    (RegExp(r'\bsmith machine\b'), 'smith'),
    (RegExp(r'\bdead lifts?\b'), 'deadlift'),
  ];

  static const Map<String, String> _sameWord = {
    'db': 'dumbbell',
    'bb': 'barbell',
    'kb': 'kettlebell',
    'machine': 'lever',
    'leverage': 'lever',
    'sled': 'lever',
    'tricep': 'triceps',
    'bicep': 'biceps',
    'calves': 'calf',
    'flyes': 'fly',
    'flies': 'fly',
    'flys': 'fly',
    'narrow': 'close',
    'underhand': 'reverse',
  };

  static const _filler = {'a', 'the', 'with', 'on', 'of', 'to', 'and', 'in', 'grip', 'degree', 'degrees'};

  static List<String> _words(String name) {
    var text = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    text = text.replaceAllMapped(_upOrDown, (m) => '${m[1]}${m[2]}');
    for (final (pattern, plain) in _phrases) {
      text = text.replaceAll(pattern, plain);
    }
    return [
      for (final w in text.split(' '))
        if (w.isNotEmpty && !_filler.contains(w)) _sameWord[w] ?? _singular(w),
    ];
  }

  static String _singular(String w) {
    if (w.length < 4 || !w.endsWith('s') || w.endsWith('ss') || w.endsWith('ceps')) return w;
    return w.substring(0, w.length - (RegExp(r'(ss|ch|sh)es$').hasMatch(w) ? 2 : 1));
  }
}
