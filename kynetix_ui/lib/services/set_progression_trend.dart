import '../models/workout_session.dart';

/// Direction of progression compared to the counterpart set from last session.
enum ProgressionDirection {
  up,    // Outperformed previous set (more weight, more reps, or higher e1RM)
  same,  // Matched previous set load and reps
  down,  // Underperformed previous set
}

/// The metric that decided the progression outcome.
enum ProgressionFactor {
  weight,
  reps,
  both,
  e1rm,
  duration,
  distance,
}

/// Result of evaluating a set against its counterpart from the previous session.
class SetProgressionTrendResult {
  final ProgressionDirection direction;
  final ProgressionFactor factor;
  final double deltaWeight;
  final int deltaReps;
  final double deltaE1rm;
  final int? deltaDurationSeconds;
  final double? deltaDistanceMeters;

  const SetProgressionTrendResult({
    required this.direction,
    required this.factor,
    this.deltaWeight = 0.0,
    this.deltaReps = 0,
    this.deltaE1rm = 0.0,
    this.deltaDurationSeconds,
    this.deltaDistanceMeters,
  });

  bool get isUp => direction == ProgressionDirection.up;
  bool get isSame => direction == ProgressionDirection.same;
  bool get isDown => direction == ProgressionDirection.down;

  /// Compact glyph for the badge: '↑', '=', '↓'.
  String get glyph => switch (direction) {
    ProgressionDirection.up   => '↑',
    ProgressionDirection.same => '=',
    ProgressionDirection.down => '↓',
  };

  /// Short, glanceable label for in-row chip:
  /// Examples: "+2.5 kg", "+1 rep", "+2.5 kg, +1 rep", "+1.8 kg e1RM", "=", "-2.5 kg".
  String get compactLabel {
    if (isSame) return '=';

    String fmtW(double v) {
      final r = (v.abs() * 100).round() / 100;
      if (r == r.roundToDouble()) return '${r.toInt()} kg';
      final s = r.toStringAsFixed(1);
      return '$s kg';
    }

    String fmtR(int r) {
      final abs = r.abs();
      return abs == 1 ? '1 rep' : '$abs reps';
    }

    switch (factor) {
      case ProgressionFactor.weight:
        final prefix = deltaWeight > 0 ? '+' : '-';
        return '$prefix${fmtW(deltaWeight)}';

      case ProgressionFactor.reps:
        final prefix = deltaReps > 0 ? '+' : '-';
        return '$prefix${fmtR(deltaReps)}';

      case ProgressionFactor.both:
        final pw = deltaWeight > 0 ? '+' : '-';
        final pr = deltaReps > 0 ? '+' : '-';
        return '$pw${fmtW(deltaWeight)}, $pr${fmtR(deltaReps)}';

      case ProgressionFactor.e1rm:
        final prefix = deltaE1rm > 0 ? '+' : '-';
        final val = (deltaE1rm.abs() * 10).round() / 10;
        final s = val == val.roundToDouble() ? val.toInt().toString() : val.toStringAsFixed(1);
        return '$prefix$s kg e1RM';

      case ProgressionFactor.duration:
        final sec = deltaDurationSeconds ?? 0;
        final prefix = sec > 0 ? '+' : '-';
        return '$prefix${sec.abs()}s';

      case ProgressionFactor.distance:
        final dist = deltaDistanceMeters ?? 0.0;
        final prefix = dist > 0 ? '+' : '-';
        return '$prefix${dist.abs().round()}m';
    }
  }

  /// Full descriptive label for screen readers and tooltips.
  String get accessibleLabel {
    if (isSame) return 'Same performance as last session';
    final dirWord = isUp ? 'more' : 'less';
    switch (factor) {
      case ProgressionFactor.weight:
        return '${deltaWeight.abs().toStringAsFixed(1)} kg $dirWord than last time';
      case ProgressionFactor.reps:
        final count = deltaReps.abs();
        final repWord = count == 1 ? 'rep' : 'reps';
        return '$count $repWord $dirWord than last time';
      case ProgressionFactor.both:
        return '${deltaWeight.abs().toStringAsFixed(1)} kg and ${deltaReps.abs()} reps $dirWord than last time';
      case ProgressionFactor.e1rm:
        return isUp
            ? 'Higher estimated 1RM (+${deltaE1rm.abs().toStringAsFixed(1)} kg) than last time'
            : 'Lower estimated 1RM (-${deltaE1rm.abs().toStringAsFixed(1)} kg) than last time';
      case ProgressionFactor.duration:
        return '${deltaDurationSeconds?.abs()} seconds $dirWord than last time';
      case ProgressionFactor.distance:
        return '${deltaDistanceMeters?.abs().round()} metres $dirWord than last time';
    }
  }
}

/// Pure evaluation engine for set-by-set progressive overload comparison.
abstract class SetProgressionTrend {
  static const double _eps = 0.01;
  static const double _e1rmEps = 0.2; // 200g threshold for e1RM equivalence

  /// Evaluates [current] set against its counterpart [previous] set.
  ///
  /// Returns null if:
  /// - [previous] is null (first time logging this set ordinal)
  /// - Either set is a warm-up (warm-ups do not drive overload progression)
  /// - Sets have no recorded reps/weight/duration
  static SetProgressionTrendResult? evaluate({
    required SetEntry current,
    required SetEntry? previous,
  }) {
    if (previous == null) return null;
    if (current.setType == SetType.warmUp || previous.setType == SetType.warmUp) {
      return null;
    }

    // 1. Timed holds
    if (current.durationSeconds != null && previous.durationSeconds != null) {
      final cSec = current.durationSeconds!;
      final pSec = previous.durationSeconds!;
      final delta = cSec - pSec;
      if (delta == 0) {
        return const SetProgressionTrendResult(
          direction: ProgressionDirection.same,
          factor: ProgressionFactor.duration,
          deltaDurationSeconds: 0,
        );
      }
      return SetProgressionTrendResult(
        direction: delta > 0 ? ProgressionDirection.up : ProgressionDirection.down,
        factor: ProgressionFactor.duration,
        deltaDurationSeconds: delta,
      );
    }

    // 2. Cardio distance
    if (current.distanceMeters != null && previous.distanceMeters != null) {
      final cDist = current.distanceMeters!;
      final pDist = previous.distanceMeters!;
      final delta = cDist - pDist;
      if (delta.abs() < _eps) {
        return const SetProgressionTrendResult(
          direction: ProgressionDirection.same,
          factor: ProgressionFactor.distance,
          deltaDistanceMeters: 0,
        );
      }
      return SetProgressionTrendResult(
        direction: delta > 0 ? ProgressionDirection.up : ProgressionDirection.down,
        factor: ProgressionFactor.distance,
        deltaDistanceMeters: delta,
      );
    }

    // 3. Resistance reps & load
    final cReps = current.reps;
    final pReps = previous.reps;
    if (cReps <= 0 || pReps <= 0) return null;

    final cLoad = current.externalLoadKg ?? current.weight;
    final pLoad = previous.externalLoadKg ?? previous.weight;

    final deltaLoad = cLoad - pLoad;
    final deltaR = cReps - pReps;

    final hasLoadDelta = deltaLoad.abs() >= _eps;
    final hasRepDelta = deltaR != 0;

    // Both load and reps identical
    if (!hasLoadDelta && !hasRepDelta) {
      return const SetProgressionTrendResult(
        direction: ProgressionDirection.same,
        factor: ProgressionFactor.weight,
        deltaWeight: 0,
        deltaReps: 0,
      );
    }

    // Weight changed, reps identical
    if (hasLoadDelta && !hasRepDelta) {
      return SetProgressionTrendResult(
        direction: deltaLoad > 0 ? ProgressionDirection.up : ProgressionDirection.down,
        factor: ProgressionFactor.weight,
        deltaWeight: deltaLoad,
        deltaReps: 0,
      );
    }

    // Reps changed, weight identical
    if (!hasLoadDelta && hasRepDelta) {
      return SetProgressionTrendResult(
        direction: deltaR > 0 ? ProgressionDirection.up : ProgressionDirection.down,
        factor: ProgressionFactor.reps,
        deltaWeight: 0,
        deltaReps: deltaR,
      );
    }

    // Both weight and reps changed in the SAME direction
    final loadDir = deltaLoad > 0 ? 1 : -1;
    final repDir = deltaR > 0 ? 1 : -1;

    if (loadDir == repDir) {
      return SetProgressionTrendResult(
        direction: loadDir > 0 ? ProgressionDirection.up : ProgressionDirection.down,
        factor: ProgressionFactor.both,
        deltaWeight: deltaLoad,
        deltaReps: deltaR,
      );
    }

    // Weight and reps moved in OPPOSITE directions:
    // (e.g. Heavier weight for fewer reps, or lighter weight for more reps)
    // Epley estimated 1RM resolves the true progressive overload:
    final cE1rm = current.estimatedOneRepMax;
    final pE1rm = previous.estimatedOneRepMax;
    final deltaE1rm = cE1rm - pE1rm;

    if (deltaE1rm.abs() < _e1rmEps) {
      return SetProgressionTrendResult(
        direction: ProgressionDirection.same,
        factor: ProgressionFactor.e1rm,
        deltaWeight: deltaLoad,
        deltaReps: deltaR,
        deltaE1rm: deltaE1rm,
      );
    }

    return SetProgressionTrendResult(
      direction: deltaE1rm > 0 ? ProgressionDirection.up : ProgressionDirection.down,
      factor: ProgressionFactor.e1rm,
      deltaWeight: deltaLoad,
      deltaReps: deltaR,
      deltaE1rm: deltaE1rm,
    );
  }
}
