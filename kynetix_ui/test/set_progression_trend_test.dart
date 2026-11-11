import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/services/set_progression_trend.dart';

void main() {
  group('SetProgressionTrend', () {
    test('returns null when previous set is null', () {
      final cur = const SetEntry(weight: 60, reps: 8);
      expect(SetProgressionTrend.evaluate(current: cur, previous: null), isNull);
    });

    test('excludes warm-up sets', () {
      final cur = const SetEntry(weight: 40, reps: 10, setType: SetType.warmUp);
      final prev = const SetEntry(weight: 35, reps: 10, setType: SetType.warmUp);
      expect(SetProgressionTrend.evaluate(current: cur, previous: prev), isNull);

      final work = const SetEntry(weight: 60, reps: 8, setType: SetType.normal);
      expect(SetProgressionTrend.evaluate(current: cur, previous: work), isNull);
      expect(SetProgressionTrend.evaluate(current: work, previous: prev), isNull);
    });

    test('detects matched performance', () {
      final cur = const SetEntry(weight: 80, reps: 6);
      final prev = const SetEntry(weight: 80, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.same);
      expect(res.factor, ProgressionFactor.weight);
      expect(res.compactLabel, '=');
      expect(res.glyph, '=');
    });

    test('detects weight progression at same reps', () {
      final cur = const SetEntry(weight: 82.5, reps: 6);
      final prev = const SetEntry(weight: 80, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.weight);
      expect(res.compactLabel, '+2.5 kg');
      expect(res.glyph, '↑');
    });

    test('detects weight regression at same reps', () {
      final cur = const SetEntry(weight: 77.5, reps: 6);
      final prev = const SetEntry(weight: 80, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.down);
      expect(res.factor, ProgressionFactor.weight);
      expect(res.compactLabel, '-2.5 kg');
      expect(res.glyph, '↓');
    });

    test('detects reps progression at same weight', () {
      final cur = const SetEntry(weight: 100, reps: 8);
      final prev = const SetEntry(weight: 100, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.reps);
      expect(res.compactLabel, '+2 reps');
      expect(res.glyph, '↑');
    });

    test('detects single rep progression', () {
      final cur = const SetEntry(weight: 100, reps: 7);
      final prev = const SetEntry(weight: 100, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.reps);
      expect(res.compactLabel, '+1 rep');
    });

    test('detects reps regression at same weight', () {
      final cur = const SetEntry(weight: 100, reps: 5);
      final prev = const SetEntry(weight: 100, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.down);
      expect(res.factor, ProgressionFactor.reps);
      expect(res.compactLabel, '-1 rep');
      expect(res.glyph, '↓');
    });

    test('detects progression when both weight and reps increase', () {
      final cur = const SetEntry(weight: 82.5, reps: 8);
      final prev = const SetEntry(weight: 80, reps: 7);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.both);
      expect(res.compactLabel, '+2.5 kg, +1 rep');
    });

    test('detects regression when both weight and reps decrease', () {
      final cur = const SetEntry(weight: 77.5, reps: 5);
      final prev = const SetEntry(weight: 80, reps: 6);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.down);
      expect(res.factor, ProgressionFactor.both);
      expect(res.compactLabel, '-2.5 kg, -1 rep');
    });

    test('resolves divergent weight/reps via Epley 1RM (heavier wins)', () {
      // 70 x 6 = e1RM 84.0 kg vs 60 x 8 = e1RM 76.0 kg (delta +8.0 kg)
      final cur = const SetEntry(weight: 70, reps: 6);
      final prev = const SetEntry(weight: 60, reps: 8);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.e1rm);
      expect(res.compactLabel, '+8 kg e1RM');
    });

    test('resolves divergent weight/reps via Epley 1RM (lighter drops e1RM)', () {
      // 65 x 4 = e1RM ~73.67 kg vs 60 x 8 = e1RM 76.0 kg (delta -2.33 kg)
      final cur = const SetEntry(weight: 65, reps: 4);
      final prev = const SetEntry(weight: 60, reps: 8);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.down);
      expect(res.factor, ProgressionFactor.e1rm);
      expect(res.compactLabel, '-2.3 kg e1RM');
    });

    test('handles timed sets', () {
      final cur = const SetEntry(weight: 0, reps: 0, durationSeconds: 45);
      final prev = const SetEntry(weight: 0, reps: 0, durationSeconds: 30);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.duration);
      expect(res.compactLabel, '+15s');
    });

    test('handles cardio distance sets', () {
      final cur = const SetEntry(weight: 0, reps: 0, distanceMeters: 1500);
      final prev = const SetEntry(weight: 0, reps: 0, distanceMeters: 1000);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.distance);
      expect(res.compactLabel, '+500m');
    });

    test('handles bodyweight with external load', () {
      final cur = const SetEntry(weight: 0, reps: 8, externalLoadKg: 10);
      final prev = const SetEntry(weight: 0, reps: 8, externalLoadKg: 7.5);
      final res = SetProgressionTrend.evaluate(current: cur, previous: prev)!;

      expect(res.direction, ProgressionDirection.up);
      expect(res.factor, ProgressionFactor.weight);
      expect(res.compactLabel, '+2.5 kg');
    });
  });
}
