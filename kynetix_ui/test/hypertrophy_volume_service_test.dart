import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/hypertrophy_volume_service.dart';

void main() {
  group('HypertrophyVolumeService', () {
    final now = DateTime(2026, 11, 11, 14, 0); // Wednesday

    test('computes direct and compound assist sets accurately', () {
      final benchPress = const Exercise(
        id: 'bench',
        name: 'Barbell Bench Press',
        muscleGroup: 'Chest',
        type: ExerciseType.barbellCompound,
      );
      final barbellRow = const Exercise(
        id: 'row',
        name: 'Barbell Bent Over Row',
        muscleGroup: 'Back',
        type: ExerciseType.barbellCompound,
      );

      final session = WorkoutSession(
        id: 's1',
        splitDayName: 'Push/Pull',
        date: DateTime(2026, 11, 10, 10, 0), // Tuesday of same week
        entries: [
          ExerciseEntry(
            exercise: benchPress,
            sets: const [
              SetEntry(weight: 50, reps: 10, setType: SetType.warmUp), // Warmup (ignored)
              SetEntry(weight: 80, reps: 8, setType: SetType.normal),   // Working
              SetEntry(weight: 80, reps: 8, setType: SetType.normal),   // Working
              SetEntry(weight: 80, reps: 7, setType: SetType.normal),   // Working
              SetEntry(weight: 80, reps: 6, setType: SetType.normal),   // Working (4 working sets)
            ],
          ),
          ExerciseEntry(
            exercise: barbellRow,
            sets: const [
              SetEntry(weight: 70, reps: 8, setType: SetType.normal),
              SetEntry(weight: 70, reps: 8, setType: SetType.normal),
              SetEntry(weight: 70, reps: 8, setType: SetType.normal),
              SetEntry(weight: 70, reps: 8, setType: SetType.normal), // 4 working sets
            ],
          ),
        ],
      );

      final report = HypertrophyVolumeService.compute(
        sessions: [session],
        now: now,
      );

      expect(report.totalWorkingSets, 8);

      final chest = report.muscles.firstWhere((m) => m.muscle == 'Chest');
      expect(chest.directSets, 4.0);
      expect(chest.indirectSets, 0.0);
      expect(chest.effectiveSets, 4.0);
      expect(chest.zone, HypertrophyZone.underStimulated); // 4 < 10

      final back = report.muscles.firstWhere((m) => m.muscle == 'Back');
      expect(back.directSets, 4.0);
      expect(back.effectiveSets, 4.0);

      // Bench press (4 sets) + Barbell row (4 sets) each contribute 0.5x to Arms:
      // Arms get 2.0 (from bench) + 2.0 (from row) = 4.0 indirect sets!
      final arms = report.muscles.firstWhere((m) => m.muscle == 'Arms');
      expect(arms.directSets, 0.0);
      expect(arms.indirectSets, 4.0);
      expect(arms.effectiveSets, 4.0);
    });

    test('reaches optimal zone with sufficient weekly volume', () {
      final squat = const Exercise(
        id: 'squat',
        name: 'Barbell Back Squat',
        muscleGroup: 'Quads',
        type: ExerciseType.barbellCompound,
      );

      // 3 workouts this week with 4 working sets each = 12 sets
      final s1 = WorkoutSession(
        id: 's1',
        splitDayName: 'Legs A',
        date: DateTime(2026, 11, 9, 10, 0), // Monday
        entries: [
          ExerciseEntry(
            exercise: squat,
            sets: List.generate(4, (_) => const SetEntry(weight: 100, reps: 6)),
          ),
        ],
      );
      final s2 = WorkoutSession(
        id: 's2',
        splitDayName: 'Legs B',
        date: DateTime(2026, 11, 11, 10, 0), // Wednesday
        entries: [
          ExerciseEntry(
            exercise: squat,
            sets: List.generate(4, (_) => const SetEntry(weight: 100, reps: 6)),
          ),
        ],
      );
      final s3 = WorkoutSession(
        id: 's3',
        splitDayName: 'Legs C',
        date: DateTime(2026, 11, 13, 10, 0), // Friday
        entries: [
          ExerciseEntry(
            exercise: squat,
            sets: List.generate(4, (_) => const SetEntry(weight: 100, reps: 6)),
          ),
        ],
      );

      final report = HypertrophyVolumeService.compute(
        sessions: [s1, s2, s3],
        now: now,
      );

      final quads = report.muscles.firstWhere((m) => m.muscle == 'Quads');
      expect(quads.directSets, 12.0);
      expect(quads.effectiveSets, 12.0);
      expect(quads.zone, HypertrophyZone.optimal); // 10 <= 12 <= 20
      expect(quads.isOptimal, isTrue);
      expect(report.musclesInOptimalZone >= 1, isTrue);
    });

    test('ignores sessions from previous week', () {
      final bench = const Exercise(
        id: 'bench',
        name: 'Bench Press',
        muscleGroup: 'Chest',
        type: ExerciseType.barbellCompound,
      );

      final lastWeekSession = WorkoutSession(
        id: 'old',
        splitDayName: 'Push',
        date: DateTime(2026, 11, 1, 10, 0), // Sunday of previous week
        entries: [
          ExerciseEntry(
            exercise: bench,
            sets: List.generate(10, (_) => const SetEntry(weight: 80, reps: 8)),
          ),
        ],
      );

      final report = HypertrophyVolumeService.compute(
        sessions: [lastWeekSession],
        now: now,
      );

      expect(report.totalWorkingSets, 0);
      expect(report.isEmpty, isTrue);
    });
  });
}
