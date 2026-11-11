import 'dart:math' as math;

/// The five internationally recognized lifter classification tiers.
/// Derived from strengthlevel.com aggregate population benchmarks.
enum StrengthTier {
  beginner,     // Stronger than ~5% of lifters (mastering basic technique)
  novice,       // Stronger than ~20% of lifters (consistent linear progression)
  intermediate, // Stronger than ~50% of lifters (trained lifter, solid base)
  advanced,     // Stronger than ~80% of lifters (multi-year dedicated strength)
  elite,        // Stronger than ~95% of lifters (competitive / exceptional)
}

extension StrengthTierX on StrengthTier {
  String get displayName => switch (this) {
    StrengthTier.beginner     => 'Beginner',
    StrengthTier.novice       => 'Novice',
    StrengthTier.intermediate => 'Intermediate',
    StrengthTier.advanced     => 'Advanced',
    StrengthTier.elite        => 'Elite',
  };

  String get lifterTitle => '$displayName Lifter';

  String get percentileDescription => switch (this) {
    StrengthTier.beginner     => 'Stronger than ~5% of lifters',
    StrengthTier.novice       => 'Stronger than ~20% of lifters',
    StrengthTier.intermediate => 'Stronger than ~50% of lifters',
    StrengthTier.advanced     => 'Stronger than ~80% of lifters',
    StrengthTier.elite        => 'Stronger than ~95% of lifters',
  };
}

/// Evaluation result for an exercise's best 1RM against bodyweight standards.
class StrengthStandardResult {
  final String liftKey;
  final String liftDisplayName;
  final StrengthTier tier;
  final double ratio;            // bestE1rm / bodyweight
  final double bestE1rmKg;
  final double bodyweightKg;
  final bool isPerBell;
  final List<double> thresholds; // [beginner, novice, intermediate, advanced, elite]
  final StrengthTier? nextTier;
  final double? nextTierTargetKg;
  final double? kgToNextTier;
  final double progressFraction; // 0.0 to 1.0 towards next tier

  const StrengthStandardResult({
    required this.liftKey,
    required this.liftDisplayName,
    required this.tier,
    required this.ratio,
    required this.bestE1rmKg,
    required this.bodyweightKg,
    this.isPerBell = false,
    required this.thresholds,
    this.nextTier,
    this.nextTierTargetKg,
    this.kgToNextTier,
    this.progressFraction = 1.0,
  });

  bool get isElite => tier == StrengthTier.elite;
}

/// Standards definition for a single canonical lift.
class LiftStandardDefinition {
  final String key;
  final String displayName;
  final bool isPerBell;
  final List<double> maleRatios;
  final List<double> femaleRatios;

  const LiftStandardDefinition({
    required this.key,
    required this.displayName,
    this.isPerBell = false,
    required this.maleRatios,
    required this.femaleRatios,
  });
}

/// Service providing strength standards classification based on 1RM and bodyweight.
abstract class StrengthStandardsService {
  static const List<LiftStandardDefinition> _standards = [
    LiftStandardDefinition(
      key: 'squat',
      displayName: 'Squat',
      maleRatios: [0.75, 1.25, 1.50, 2.25, 2.75],
      femaleRatios: [0.50, 0.75, 1.25, 1.50, 2.00],
    ),
    LiftStandardDefinition(
      key: 'bench',
      displayName: 'Bench Press',
      maleRatios: [0.50, 0.75, 1.00, 1.50, 2.00],
      femaleRatios: [0.25, 0.50, 0.75, 1.00, 1.50],
    ),
    LiftStandardDefinition(
      key: 'deadlift',
      displayName: 'Deadlift',
      maleRatios: [1.00, 1.50, 2.00, 2.50, 3.00],
      femaleRatios: [0.50, 1.00, 1.25, 1.75, 2.50],
    ),
    LiftStandardDefinition(
      key: 'press',
      displayName: 'Overhead Press',
      maleRatios: [0.35, 0.55, 0.80, 1.05, 1.35],
      femaleRatios: [0.20, 0.35, 0.50, 0.75, 1.00],
    ),
    LiftStandardDefinition(
      key: 'row',
      displayName: 'Barbell Row',
      maleRatios: [0.50, 0.75, 1.00, 1.50, 1.75],
      femaleRatios: [0.25, 0.40, 0.65, 0.90, 1.20],
    ),
    LiftStandardDefinition(
      key: 'frontSquat',
      displayName: 'Front Squat',
      maleRatios: [0.55, 0.80, 1.20, 1.60, 2.00],
      femaleRatios: [0.35, 0.55, 0.85, 1.15, 1.50],
    ),
    LiftStandardDefinition(
      key: 'incline',
      displayName: 'Incline Bench Press',
      maleRatios: [0.40, 0.65, 0.85, 1.20, 1.50],
      femaleRatios: [0.20, 0.40, 0.60, 0.85, 1.10],
    ),
    LiftStandardDefinition(
      key: 'rdl',
      displayName: 'Romanian Deadlift',
      maleRatios: [0.60, 1.00, 1.40, 1.90, 2.40],
      femaleRatios: [0.40, 0.65, 1.00, 1.40, 1.80],
    ),
    LiftStandardDefinition(
      key: 'hipThrust',
      displayName: 'Hip Thrust',
      maleRatios: [0.50, 1.00, 1.75, 2.50, 3.25],
      femaleRatios: [0.50, 1.00, 1.50, 2.25, 3.00],
    ),
    LiftStandardDefinition(
      key: 'curl',
      displayName: 'Barbell Curl',
      maleRatios: [0.20, 0.40, 0.60, 0.85, 1.15],
      femaleRatios: [0.10, 0.20, 0.40, 0.60, 0.85],
    ),
    LiftStandardDefinition(
      key: 'dbBench',
      displayName: 'Dumbbell Bench Press',
      isPerBell: true,
      maleRatios: [0.20, 0.35, 0.50, 0.75, 1.00],
      femaleRatios: [0.10, 0.20, 0.35, 0.50, 0.70],
    ),
    LiftStandardDefinition(
      key: 'dbPress',
      displayName: 'Dumbbell Shoulder Press',
      isPerBell: true,
      maleRatios: [0.15, 0.25, 0.40, 0.60, 0.80],
      femaleRatios: [0.10, 0.15, 0.25, 0.40, 0.55],
    ),
    LiftStandardDefinition(
      key: 'dbCurl',
      displayName: 'Dumbbell Curl',
      isPerBell: true,
      maleRatios: [0.10, 0.20, 0.30, 0.45, 0.60],
      femaleRatios: [0.05, 0.10, 0.20, 0.30, 0.40],
    ),
  ];

  static final Map<String, LiftStandardDefinition> _byKey = {
    for (final s in _standards) s.key: s,
  };

  /// McCulloch's masters coefficients: scales thresholds for masters lifters age 40+.
  static const List<(int, double)> _mastersAgeAnchors = [
    (40, 1.00),
    (45, 1.06),
    (50, 1.13),
    (55, 1.21),
    (60, 1.30),
    (65, 1.43),
    (70, 1.59),
    (75, 1.79),
    (80, 2.03),
  ];

  /// Computes McCulloch coefficient for a given age.
  static double ageCoefficient(int? age) {
    if (age == null || age <= 40) return 1.0;
    if (age >= 80) return 2.03;
    for (var i = 1; i < _mastersAgeAnchors.length; i++) {
      final (a1, c1) = _mastersAgeAnchors[i];
      if (age <= a1) {
        final (a0, c0) = _mastersAgeAnchors[i - 1];
        return c0 + (c1 - c0) * (age - a0) / (a1 - a0);
      }
    }
    return 1.0;
  }

  /// Maps an exercise name or catalog ID to its canonical standard lift definition.
  static LiftStandardDefinition? matchStandard(String exerciseName, [String? exerciseId]) {
    final n = exerciseName.toLowerCase().trim();

    // Specific compounds first:
    // Front Squat
    if (n.contains('front squat')) return _byKey['frontSquat'];

    // Incline Bench
    if (n.contains('incline') && (n.contains('bench') || n.contains('press'))) {
      if (n.contains('dumbbell') || n.contains('db')) return _byKey['dbBench'];
      return _byKey['incline'];
    }

    // Romanian Deadlift / RDL
    if (n.contains('rdl') || n.contains('romanian deadlift')) return _byKey['rdl'];

    // Hip Thrust
    if (n.contains('hip thrust')) return _byKey['hipThrust'];

    // Dumbbell specific
    if (n.contains('dumbbell') || n.contains('db')) {
      if (n.contains('bench') || n.contains('chest press')) return _byKey['dbBench'];
      if (n.contains('shoulder press') || n.contains('overhead press') || n.contains('seated press')) {
        return _byKey['dbPress'];
      }
      if (n.contains('curl')) return _byKey['dbCurl'];
    }

    // Back Squat / Squat
    if (n.contains('squat') && !n.contains('split') && !n.contains('hack') && !n.contains('goblet')) {
      return _byKey['squat'];
    }

    // Flat Bench Press
    if (n.contains('bench press') || (n.contains('bench') && !n.contains('close grip') && !n.contains('reverse'))) {
      return _byKey['bench'];
    }

    // Deadlift (conventional / sumo)
    if (n.contains('deadlift') && !n.contains('stiff') && !n.contains('single leg')) {
      return _byKey['deadlift'];
    }

    // Overhead Press
    if (n.contains('overhead press') || n.contains('military press') || n.contains('ohp') ||
        (n.contains('barbell') && n.contains('shoulder press'))) {
      return _byKey['press'];
    }

    // Barbell Row / Pendlay Row
    if (n.contains('barbell row') || n.contains('bent over row') || n.contains('pendlay row') ||
        (n.contains('row') && n.contains('barbell'))) {
      return _byKey['row'];
    }

    // Barbell / EZ-Bar Curl
    if ((n.contains('barbell') || n.contains('ez bar') || n.contains('ez-bar')) && n.contains('curl')) {
      return _byKey['curl'];
    }

    return null;
  }

  /// Whether the given exercise has an applicable strength standard.
  static bool hasStandard(String exerciseName, [String? exerciseId]) {
    return matchStandard(exerciseName, exerciseId) != null;
  }

  /// Evaluates strength standard level for an exercise.
  static StrengthStandardResult? evaluate({
    required String exerciseName,
    String? exerciseId,
    required double bestE1rmKg,
    required double bodyweightKg,
    String? gender,
    int? age,
  }) {
    if (bestE1rmKg <= 0 || bodyweightKg <= 0) return null;

    final std = matchStandard(exerciseName, exerciseId);
    if (std == null) return null;

    final k = ageCoefficient(age);
    final isFemale = gender?.toLowerCase().trim() == 'female';
    final rawRatios = isFemale ? std.femaleRatios : std.maleRatios;

    // Apply age coefficient (threshold decreases for older lifters)
    final thresholds = rawRatios.map((r) => (r / k * 100).round() / 100).toList();

    final ratio = bestE1rmKg / bodyweightKg;

    // Determine current tier
    StrengthTier tier = StrengthTier.beginner;
    if (ratio >= thresholds[4]) {
      tier = StrengthTier.elite;
    } else if (ratio >= thresholds[3]) {
      tier = StrengthTier.advanced;
    } else if (ratio >= thresholds[2]) {
      tier = StrengthTier.intermediate;
    } else if (ratio >= thresholds[1]) {
      tier = StrengthTier.novice;
    } else {
      tier = StrengthTier.beginner;
    }

    final tierIdx = tier.index;
    final hasNext = tierIdx < StrengthTier.values.length - 1;
    final nextTier = hasNext ? StrengthTier.values[tierIdx + 1] : null;

    double? nextTierTargetKg;
    double? kgToNextTier;
    double progressFraction = 1.0;

    if (hasNext) {
      final curThreshold = thresholds[tierIdx];
      final nextThreshold = thresholds[tierIdx + 1];
      nextTierTargetKg = (nextThreshold * bodyweightKg * 2).ceil() / 2.0;
      kgToNextTier = math.max(0.5, nextTierTargetKg - bestE1rmKg);

      final span = nextThreshold - curThreshold;
      if (span > 0) {
        progressFraction = ((ratio - curThreshold) / span).clamp(0.0, 1.0);
      }
    }

    return StrengthStandardResult(
      liftKey: std.key,
      liftDisplayName: std.displayName,
      tier: tier,
      ratio: (ratio * 100).round() / 100,
      bestE1rmKg: (bestE1rmKg * 10).round() / 10,
      bodyweightKg: (bodyweightKg * 10).round() / 10,
      isPerBell: std.isPerBell,
      thresholds: thresholds,
      nextTier: nextTier,
      nextTierTargetKg: nextTierTargetKg,
      kgToNextTier: kgToNextTier,
      progressFraction: progressFraction,
    );
  }
}
