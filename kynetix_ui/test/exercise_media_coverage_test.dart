import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/data/exercise_classification.dart';
import 'package:kynetix/models/exercise_definition.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/exercise_identity.dart';
import 'package:kynetix/services/exercise_library_service.dart';
import 'package:kynetix/services/exercise_media_service.dart';

/// Every exercise the app can show must resolve to a demo that really exists
/// in the dataset, and the app's own ids must point at the right movement.
///
/// test/fixtures/exercise_media_verified_ids.json is the dataset's media
/// index (file stem to dataset exercise name). Each stem was checked to
/// return HTTP 200 for both `videos/<stem>.gif` and `images/<stem>.jpg` on
/// jsDelivr, so this test catches broken or invented ids without network.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> verified;
  final service = ExerciseMediaService.instance;

  String stem(String file) => file.substring(0, file.lastIndexOf('.'));

  setUpAll(() async {
    final raw = jsonDecode(
      File('test/fixtures/exercise_media_verified_ids.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    verified = (raw['media'] as Map<String, dynamic>).cast<String, String>();
    await ExerciseLibraryService.instance.initialize();
  });

  void expectVerified(
    ({String? image, String? gif, String? canonicalId}) r,
    String label,
  ) {
    expect(r.gif, isNotNull, reason: '$label has no demo');
    expect(r.image, isNotNull, reason: '$label has no thumbnail');
    expect(verified.containsKey(stem(r.gif!)), isTrue,
        reason: '$label points at unknown gif ${r.gif}');
    expect(stem(r.image!), stem(r.gif!),
        reason: '$label thumbnail and demo disagree');
  }

  test('fixture covers the whole dataset', () {
    expect(verified.length, greaterThanOrEqualTo(1324));
  });

  test('every library exercise resolves to a verified demo of itself', () {
    final defs = ExerciseLibraryService.instance.allDefinitions;
    expect(defs.length, greaterThan(1300));
    for (final def in defs) {
      final r = service.resolveMedia(definition: def);
      expectVerified(r, '${def.id} ${def.name}');
      // Dataset-backed entries must show their own dataset id, never a
      // neighbour's.
      if (RegExp(r'^\d{4}$').hasMatch(def.id)) {
        expect(r.gif!.startsWith('${def.id}-'), isTrue,
            reason: '${def.id} ${def.name} shows ${r.gif}');
      }
    }
  });

  test('every built-in and default split exercise resolves to a verified demo', () {
    final all = <Exercise>[
      ...deduplicatedLibrary,
      ...exerciseLibraryByDay.values.expand((e) => e),
      for (final day in developersChoiceSplit.days) ...day.exercises,
    ];
    expect(all, isNotEmpty);
    for (final ex in all) {
      expectVerified(service.resolveMedia(exercise: ex), '${ex.id} ${ex.name}');
      // The session screen and picker go through the url helpers.
      expect(service.getAnimationUrl(ex), isNotNull, reason: ex.id);
    }
  });

  test('every explicit override is a verified dataset id', () {
    ExerciseMediaService.mediaOverrides.forEach((id, media) {
      expect(verified.containsKey(stem(media.gif)), isTrue, reason: id);
      expect(stem(media.image), stem(media.gif), reason: id);
    });
  });

  // The movement each app id must show, by the dataset's own name. Guards
  // against equipment, grip and bench angle mix-ups.
  const expectedMovement = <String, String>{
    'bench_press': 'barbell bench press',
    'flat_bench_press': 'barbell bench press',
    'incline_bench_press': 'barbell incline bench press',
    'incline_db_press': 'dumbbell incline bench press',
    'close_grip_bench': 'barbell close-grip bench press',
    'pec_dec': 'lever seated fly',
    'cable_chest_fly': 'cable middle fly',
    'chest_dip': 'chest dip',
    'dips': 'triceps dip',
    'deadlift': 'barbell deadlift',
    'rdl': 'barbell romanian deadlift',
    'squat': 'barbell full squat',
    'hack_squat': 'sled hack squat',
    'leg_press': 'sled 45° leg press',
    'leg_extension': 'lever leg extension',
    'leg_curl': 'lever lying leg curl',
    'standing_calf': 'lever standing calf raise',
    'calf_raise': 'lever seated calf raise',
    'adductor_machine': 'lever seated hip adduction',
    'bb_row': 'barbell bent over row',
    'db_row': 'dumbbell one arm bent-over row',
    'tbar_row': 'lever t bar row',
    'seated_cable_row': 'cable seated row',
    'close_grip_cable_row': 'cable seated row',
    'wide_grip_seated_row': 'cable seated wide-grip row',
    'lat_pulldown': 'cable pulldown',
    'pullups': 'pull-up',
    'cable_pullover': 'cable straight arm pulldown',
    'shrugs': 'dumbbell shrug',
    'ohp': 'barbell standing wide military press',
    'arnold_press': 'dumbbell arnold press',
    'db_shoulder_press': 'dumbbell seated shoulder press',
    'machine_shoulder_press': 'lever shoulder press v. 2',
    'lateral_raise': 'dumbbell lateral raise',
    'cable_lateral_raise': 'cable lateral raise',
    'face_pull': 'cable standing rear delt row (with rope)',
    'rear_delt_fly': 'lever seated reverse fly',
    'bb_curl': 'barbell curl',
    'db_curl': 'dumbbell biceps curl',
    'hammer_curl': 'dumbbell hammer curl',
    'incline_db_curl': 'dumbbell incline biceps curl',
    'cable_curl': 'cable curl',
    'machine_preacher_curl': 'lever preacher curl',
    'tri_pushdown': 'cable pushdown (with rope attachment)',
    'rod_tricep_pushdown': 'cable pushdown',
    'overhead_tri_ext': 'cable high pulley overhead tricep extension',
    'skullcrusher': 'barbell lying triceps extension skull crusher',
  };

  test('app exercise ids show the matching movement', () {
    expect(ExerciseMediaService.mediaOverrides.keys.toSet(),
        expectedMovement.keys.toSet());
    expectedMovement.forEach((id, movement) {
      final r = service.resolveMedia(id: id);
      expect(verified[stem(r.gif!)], movement, reason: id);
    });
  });

  test('aliases never cross equipment', () {
    String? shown(String name) {
      final r = service.resolveMedia(id: 'custom_x', name: name);
      return r.gif == null ? null : verified[stem(r.gif!)];
    }

    expect(shown('Chin-up'), 'chin-up');
    expect(shown('Barbell Shrug'), 'barbell shrug');
    expect(shown('Dumbbell Shrug'), 'dumbbell shrug');
    expect(shown('Dumbbell Bent Over Row'), 'dumbbell bent over row');
    expect(shown('Stiff Leg Deadlift'), 'barbell straight leg deadlift');
    expect(shown('Cable Pushdown'), 'cable pushdown');
    expect(shown('Rope Pushdown'), 'cable pushdown (with rope attachment)');
    expect(shown('Barbell Standing Overhead Triceps Extension'),
        'barbell standing overhead triceps extension');
    expect(shown('Incline Dumbbell Press'), 'dumbbell incline bench press');
    expect(shown('Face Pull'), 'cable standing rear delt row (with rope)');
  });

  // The library entry a demo file belongs to: its number is the file's.
  ExerciseDefinition datasetEntry(String gif) =>
      ExerciseLibraryService.instance.getById(gif.substring(0, 4))!;

  EquipmentKind kitOf(ExerciseDefinition d) => ExerciseClassifier.classify(
      id: d.id, name: d.canonicalName, equipment: d.equipment, muscle: d.targetMuscle).equipment;

  test("an app id and its demo use the same equipment", () {
    final byId = {for (final ex in deduplicatedLibrary) ex.id: ex};
    ExerciseMediaService.mediaOverrides.forEach((id, media) {
      final shown = datasetEntry(media.gif);
      final def = ExerciseLibraryService.instance.getById(id);
      if (def != null) {
        expect(def.equipment, shown.equipment, reason: '$id shows ${shown.canonicalName}');
        expect(def.gifRef, media.gif, reason: '$id: the library file and the service disagree');
      } else if (byId[id] != null) {
        expect(ExerciseClassifier.forExercise(byId[id]!).equipment, kitOf(shown),
            reason: '$id shows ${shown.canonicalName}');
      }
    });
  });

  test('names are clean: no broken letters, scan leftovers or known misspellings', () {
    final bad = <String>[];
    final broken = RegExp(r'[^\x20-\x7e°]|_|  |^ | $');
    // Which model or camera angle was drawn is not part of an exercise.
    final leftover = RegExp(r'\b(male|female|pov)\b', caseSensitive: false);
    final misspelt = RegExp(
      r'\b(revers|rollerer|rollerout|peacher|sitted|keens|depresor|breeding|supper legs|side bent|squad)\b',
      caseSensitive: false);
    for (final d in ExerciseLibraryService.instance.catalog) {
      for (final n in {d.canonicalName, d.displayName}) {
        if (n.isEmpty || broken.hasMatch(n) || leftover.hasMatch(n) || misspelt.hasMatch(n)) {
          bad.add('${d.id} "$n"');
        }
      }
      for (final a in d.aliases) {
        if (broken.hasMatch(a)) bad.add('${d.id} alias "$a"');
      }
    }
    expect(bad, isEmpty);
  });

  // Entries that may share a name: their GIFs were compared side by side and
  // show one movement (often from another angle). Any other two exercises
  // need names that say how they differ, or search shows only one of them.
  const sameMovement = <Set<String>>[
    {'arnold_press', '2137'},
    {'bb_row', '0027'},
    {'bench_press', '0025'},
    {'cable_lateral_raise', '0178'},
    {'hammer_curl', '0313'},
    {'incline_db_press', '0314'},
    {'lateral_raise', '0334'},
    {'seated_cable_row', '0861'},
    {'pec_dec', '0596'},
    {'0088', '1371'},
    {'0422', '1680'},
    {'0432', '0434'},
    {'2799', '2800'},
    {'2801', '2802'},
  ];

  test('two exercises share a name only when they are one movement', () {
    final byName = <String, Set<String>>{};
    for (final d in ExerciseLibraryService.instance.catalog) {
      (byName['${d.displayName.toLowerCase()} | ${d.equipmentGroup}'] ??= {}).add(d.id);
    }
    byName.forEach((name, ids) {
      if (ids.length < 2) return;
      expect(sameMovement.any((s) => s.containsAll(ids)), isTrue, reason: '$name: $ids');
    });
  });

  test('an old name still finds its exercise', () {
    const renamed = {
      'Barbell Revers Wrist Curl': '0079',
      'Dumbbell Over Bench Revers Wrist Curl': '0368',
      'Wrist Rollerer': '0859',
      'Wheel Rollerout': '0857',
      'Sled 45 Leg Press': '0739',
      'Barbell Lying Lifting (on Hip)': '0058',
      'Dumbbell Incline Breeding': '0316',
      'Cycle Cross Trainer': '2331',
      'Forward Lunge (male)': '3470',
    };
    renamed.forEach((name, id) {
      final hits = ExerciseLibraryService.instance.search(query: name, limit: 5);
      expect(hits.map((d) => d.id), contains(ExerciseIdentity.instance.idOf(id)), reason: name);
    });
  });

  group('a custom exercise', () {
    // What the user said it is loaded with decides nothing here unless a row
    // gives it; "isolation" is what a custom exercise is when nothing is said.
    String? shown(String name, [ExerciseType type = ExerciseType.isolation]) {
      final ex = Exercise(id: 'custom_1', name: name, muscleGroup: '', type: type);
      ExerciseLibraryService.instance.registerCustomExercises([ex]);
      addTearDown(() => ExerciseLibraryService.instance.registerCustomExercises([]));
      final gif = service.resolveMedia(exercise: ex).gif;
      // The picker hands over a definition, the session an exercise.
      expect(service.resolveMedia(definition: ExerciseDefinition.fromExercise(ex)).gif, gif, reason: name);
      return gif == null ? null : verified[stem(gif)];
    }

    test('borrows the demo its name means, or shows none', () {
      const names = <String, String?>{
        'Forearm Machine': null,
        'Decline Dragon Fly': null,
        'Dragon Fly': null,
        'Preacher Curl': null, // barbell, dumbbell, cable or machine?
        'Smith Calf Raises': 'smith standing leg calf raise',
        'Smith Incline Press': 'smith incline bench press',
        'Smith Shoulder Press': 'smith shoulder press',
        'Low To High Cable Fky': 'cable low fly',
        'Dumbell Skull Crusher': 'dumbbell lying triceps extension',
        'Cable Shrugs': 'cable shrug',
        'Cable Preacher Curl': 'cable preacher curl',
        'Machine Preacher Curl': 'lever preacher curl',
        'Wide Grip Seated Rows': 'cable seated wide-grip row',
        'Close Grip Seated Cable Row': 'cable seated row',
        'Rod Tricep Pushdown': 'cable pushdown',
        'Flat Bench Press': 'barbell bench press',
        'Incline Bench Press': 'barbell incline bench press',
        'Pull Ups': 'pull-up',
        'Hack Squat': 'sled hack squat',
        'Machine Shoulder Press': 'lever shoulder press v. 2',
        // A bare word is no exercise.
        'Bench': null,
        'Curl': null,
        'Machine': null,
      };
      names.forEach((name, movement) => expect(shown(name), movement, reason: name));
    });

    test('never shows other equipment than the user picked', () {
      expect(shown('Preacher Curl', ExerciseType.dumbbell), 'dumbbell preacher curl');
      expect(shown('Preacher Curl', ExerciseType.barbellCompound), 'barbell preacher curl');
      expect(shown('Preacher Curl', ExerciseType.cableMachine), isNull); // which of the two?
      expect(shown('Bench Press', ExerciseType.dumbbell), 'dumbbell bench press');
      expect(shown('Shrugs', ExerciseType.barbellCompound), 'barbell shrug');
      expect(shown('Lateral Raise', ExerciseType.barbellCompound), isNull);
    });

    test('keeps the position and grip its name gives', () {
      expect(shown('Calf Raise'), 'lever standing calf raise');
      expect(shown('Smith Seated Calf Raise'), 'smith toe raise'); // seated, heels lift
      expect(shown('Seated Leg Curl'), 'lever seated leg curl');
      expect(shown('Wide Grip Lat Pulldown'), 'cable pulldown (pro lat bar)');
      expect(shown('Reverse Grip Lat Pulldown'), 'cable underhand pulldown');
      expect(shown('Cable Crunch'), 'cable kneeling crunch');
      expect(shown('Close Grip Lat Pulldown'), isNull);
    });
  });

  test('finding a demo never changes what history is filed under', () {
    for (final name in ['Smith Calf Raises', 'Machine Chest Press', 'Preacher Curl', 'custom_1734']) {
      expect(service.getCanonicalId(name), name);
    }
    expect(service.getCanonicalId('Calf Raise'), 'calf_raise');
    expect(service.getCanonicalId('Wide Grip Lat Pulldown'), 'lat_pulldown');
    expect(service.getCanonicalId('ohp'), 'ohp');
  });

  test('cdn urls have a raw GitHub mirror for the single retry', () {
    final url = service.getAnimationUrl('lat_pulldown')!;
    expect(url, startsWith(ExerciseMediaService.cdnBaseVideos));
    expect(ExerciseMediaService.mirrorUrlFor(url),
        '${ExerciseMediaService.rawBaseVideos}/0198-RVwzP10.gif');
    expect(ExerciseMediaService.mirrorUrlFor('https://example.com/x.gif'), isNull);
  });
}
