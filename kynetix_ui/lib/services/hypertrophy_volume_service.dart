import '../models/workout_session.dart';

/// Scientific hypertrophy volume zones based on Renaissance Periodization
/// (Israetel / Schoenfeld) volume landmarks:
/// - Under-stimulated (MEV): < 10 sets/week
/// - Optimal Hypertrophy Zone (MAV): 10–20 sets/week
/// - High Volume (MRV): > 20 sets/week
enum HypertrophyZone {
  underStimulated, // < 10 sets
  optimal,         // 10 - 20 sets
  highVolume,      // > 20 sets
}

extension HypertrophyZoneX on HypertrophyZone {
  String get label => switch (this) {
    HypertrophyZone.underStimulated => 'Building up',
    HypertrophyZone.optimal         => 'Optimal zone',
    HypertrophyZone.highVolume      => 'High volume',
  };
}

/// Volume progress for a single target muscle group.
class MuscleVolumeProgress {
  final String muscle;
  final double directSets;
  final double indirectSets;
  final double effectiveSets; // direct + indirect
  final HypertrophyZone zone;
  final double optimalFloor;   // 10.0
  final double optimalCeiling; // 20.0
  final double progressFraction; // 0.0 to 1.0 clamped against 20-set ceiling

  const MuscleVolumeProgress({
    required this.muscle,
    required this.directSets,
    required this.indirectSets,
    required this.effectiveSets,
    required this.zone,
    this.optimalFloor = 10.0,
    this.optimalCeiling = 20.0,
    required this.progressFraction,
  });

  bool get isOptimal => zone == HypertrophyZone.optimal;
  bool get isHigh => zone == HypertrophyZone.highVolume;
  bool get isUnder => zone == HypertrophyZone.underStimulated;

  String get setsDisplay {
    final s = effectiveSets == effectiveSets.roundToDouble()
        ? effectiveSets.toInt().toString()
        : effectiveSets.toStringAsFixed(1);
    return '$s sets';
  }

  String get statusDetail {
    if (effectiveSets < optimalFloor) {
      final diff = (optimalFloor - effectiveSets).ceil();
      return '$setsDisplay ($diff to optimal)';
    } else if (effectiveSets <= optimalCeiling) {
      return '$setsDisplay (Optimal)';
    } else {
      return '$setsDisplay (High volume)';
    }
  }
}

/// Comprehensive weekly hypertrophy volume report across all major muscle groups.
class WeeklyHypertrophyReport {
  final DateTime weekStart;
  final DateTime weekEnd;
  final List<MuscleVolumeProgress> muscles;
  final int totalWorkingSets;
  final int musclesInOptimalZone;

  const WeeklyHypertrophyReport({
    required this.weekStart,
    required this.weekEnd,
    required this.muscles,
    required this.totalWorkingSets,
    required this.musclesInOptimalZone,
  });

  bool get isEmpty => totalWorkingSets == 0;
}

/// Service that aggregates and analyzes weekly direct & compound assist hypertrophy volume.
abstract class HypertrophyVolumeService {
  static const double optimalMin = 10.0;
  static const double optimalMax = 20.0;

  /// Canonical target muscle groups tracked for weekly hypertrophy balance.
  static const List<String> canonicalMuscles = [
    'Chest',
    'Back',
    'Quads',
    'Hamstrings & Glutes',
    'Shoulders',
    'Arms',
    'Core',
  ];

  /// Computes the weekly hypertrophy volume from logged workout sessions.
  static WeeklyHypertrophyReport compute({
    required List<WorkoutSession> sessions,
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    final today = DateTime(t.year, t.month, t.day);
    // Week window: Monday 00:00:00 through Sunday 23:59:59
    final monday = today.subtract(Duration(days: today.weekday - 1));
    final sunday = monday.add(const Duration(days: 6, hours: 23, minutes: 59, seconds: 59));

    final directMap = <String, double>{for (final m in canonicalMuscles) m: 0.0};
    final indirectMap = <String, double>{for (final m in canonicalMuscles) m: 0.0};
    int totalSets = 0;

    for (final s in sessions) {
      if (s.isEmpty) continue;
      final d = DateTime(s.date.year, s.date.month, s.date.day);
      if (d.isBefore(monday) || d.isAfter(sunday)) continue;

      for (final e in s.entries) {
        if (e.isSkipped || e.isEmpty) continue;
        final workingSetsCount = e.sets.where((x) => x.isMainWorkingSet).length;
        if (workingSetsCount == 0) continue;

        totalSets += workingSetsCount;
        final primary = _mapToCanonical(e.exercise.muscleGroup, e.exercise.name);
        if (primary != null) {
          directMap[primary] = (directMap[primary] ?? 0.0) + workingSetsCount;
        }

        // Secondary assist sets from compound lifts
        final compoundAssists = _compoundAssistMuscles(e.exercise.name, e.exercise.muscleGroup);
        for (final assist in compoundAssists) {
          if (assist != primary) {
            indirectMap[assist] = (indirectMap[assist] ?? 0.0) + (workingSetsCount * 0.5);
          }
        }
      }
    }

    final progressList = <MuscleVolumeProgress>[];
    int inOptimal = 0;

    for (final m in canonicalMuscles) {
      final direct = directMap[m] ?? 0.0;
      final indirect = indirectMap[m] ?? 0.0;
      final effective = direct + indirect;

      final HypertrophyZone zone;
      if (effective < optimalMin) {
        zone = HypertrophyZone.underStimulated;
      } else if (effective <= optimalMax) {
        zone = HypertrophyZone.optimal;
        inOptimal++;
      } else {
        zone = HypertrophyZone.highVolume;
      }

      final fraction = (effective / optimalMax).clamp(0.0, 1.0);

      progressList.add(
        MuscleVolumeProgress(
          muscle: m,
          directSets: direct,
          indirectSets: indirect,
          effectiveSets: effective,
          zone: zone,
          progressFraction: fraction,
        ),
      );
    }

    // Sort: muscles with volume first, then canonical order
    progressList.sort((a, b) {
      if (a.effectiveSets > 0 && b.effectiveSets == 0) return -1;
      if (a.effectiveSets == 0 && b.effectiveSets > 0) return 1;
      return b.effectiveSets.compareTo(a.effectiveSets);
    });

    return WeeklyHypertrophyReport(
      weekStart: monday,
      weekEnd: sunday,
      muscles: progressList,
      totalWorkingSets: totalSets,
      musclesInOptimalZone: inOptimal,
    );
  }

  /// Maps exercise muscle group strings or names to canonical muscle groups.
  static String? _mapToCanonical(String muscle, String exerciseName) {
    final m = muscle.toLowerCase().trim();
    final n = exerciseName.toLowerCase().trim();

    if (m.contains('chest') || n.contains('bench press') || n.contains('push up') || n.contains('fly')) {
      return 'Chest';
    }
    if (m.contains('back') || m.contains('lat') || m.contains('trap') || n.contains('row') || n.contains('pull up') || n.contains('pulldown')) {
      return 'Back';
    }
    if (m.contains('quad') || n.contains('squat') || n.contains('leg press') || n.contains('lunge') || n.contains('leg extension')) {
      return 'Quads';
    }
    if (m.contains('hamstring') || m.contains('glute') || n.contains('deadlift') || n.contains('rdl') || n.contains('hip thrust') || n.contains('leg curl')) {
      return 'Hamstrings & Glutes';
    }
    if (m.contains('shoulder') || m.contains('delt') || n.contains('overhead press') || n.contains('military press') || n.contains('lateral raise')) {
      return 'Shoulders';
    }
    if (m.contains('bicep') || m.contains('tricep') || m.contains('arm') || m.contains('forearm') || n.contains('curl') || n.contains('tricep') || n.contains('dip')) {
      return 'Arms';
    }
    if (m.contains('abs') || m.contains('core') || m.contains('oblique') || n.contains('plank') || n.contains('crunch')) {
      return 'Core';
    }

    return null;
  }

  /// Identifies secondary assist muscles that receive ~0.5x indirect volume from compound movements.
  static List<String> _compoundAssistMuscles(String exerciseName, String muscleGroup) {
    final n = exerciseName.toLowerCase().trim();
    final m = muscleGroup.toLowerCase().trim();

    // Chest compounds (Bench press, dips, push-ups) recruit triceps and anterior delts
    if (m.contains('chest') || n.contains('bench press') || n.contains('dip') || n.contains('push up')) {
      if (!n.contains('fly') && !n.contains('cable crossover')) {
        return const ['Arms', 'Shoulders'];
      }
    }

    // Back compounds (Rows, pull-ups, pulldowns) recruit biceps and rear delts
    if (m.contains('back') || m.contains('lat') || n.contains('row') || n.contains('pull up') || n.contains('pulldown')) {
      if (!n.contains('shrug') && !n.contains('pullover')) {
        return const ['Arms', 'Shoulders'];
      }
    }

    // Overhead press compounds recruit triceps
    if (m.contains('shoulder') || n.contains('overhead press') || n.contains('military press') || n.contains('shoulder press')) {
      if (!n.contains('lateral raise') && !n.contains('rear delt') && !n.contains('front raise')) {
        return const ['Arms'];
      }
    }

    // Squat / leg press compounds recruit glutes
    if (n.contains('squat') || n.contains('leg press') || n.contains('lunge')) {
      return const ['Hamstrings & Glutes'];
    }

    // Deadlift compounds recruit upper back / traps
    if (n.contains('deadlift') || n.contains('rdl')) {
      return const ['Back'];
    }

    return const [];
  }
}
