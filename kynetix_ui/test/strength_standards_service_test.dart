import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/services/strength_standards_service.dart';

void main() {
  group('StrengthStandardsService', () {
    test('matches canonical lift names correctly', () {
      expect(StrengthStandardsService.hasStandard('Barbell Bench Press'), isTrue);
      expect(StrengthStandardsService.hasStandard('Incline Barbell Bench Press'), isTrue);
      expect(StrengthStandardsService.hasStandard('Barbell Back Squat'), isTrue);
      expect(StrengthStandardsService.hasStandard('Front Squat'), isTrue);
      expect(StrengthStandardsService.hasStandard('Conventional Deadlift'), isTrue);
      expect(StrengthStandardsService.hasStandard('Romanian Deadlift (RDL)'), isTrue);
      expect(StrengthStandardsService.hasStandard('Standing Barbell Overhead Press'), isTrue);
      expect(StrengthStandardsService.hasStandard('Bent Over Barbell Row'), isTrue);
      expect(StrengthStandardsService.hasStandard('Barbell Hip Thrust'), isTrue);
      expect(StrengthStandardsService.hasStandard('Barbell Bicep Curl'), isTrue);
      expect(StrengthStandardsService.hasStandard('Dumbbell Bench Press'), isTrue);
      expect(StrengthStandardsService.hasStandard('Seated Dumbbell Shoulder Press'), isTrue);
      expect(StrengthStandardsService.hasStandard('Dumbbell Curl'), isTrue);

      // Movements without strength level standards
      expect(StrengthStandardsService.hasStandard('Lateral Raise'), isFalse);
      expect(StrengthStandardsService.hasStandard('Treadmill Running'), isFalse);
    });

    test('evaluates male bench press intermediate tier correctly', () {
      final res = StrengthStandardsService.evaluate(
        exerciseName: 'Barbell Bench Press',
        bestE1rmKg: 80.0,
        bodyweightKg: 80.0, // Ratio = 1.0
        gender: 'male',
        age: 28,
      )!;

      expect(res.liftKey, 'bench');
      expect(res.tier, StrengthTier.intermediate);
      expect(res.ratio, 1.0);
      expect(res.nextTier, StrengthTier.advanced);
      expect(res.nextTierTargetKg, 120.0); // 1.50 * 80 kg
      expect(res.kgToNextTier, 40.0);
      expect(res.progressFraction, 0.0); // Exactly at start of intermediate
    });

    test('evaluates female squat intermediate tier correctly', () {
      final res = StrengthStandardsService.evaluate(
        exerciseName: 'Barbell Squat',
        bestE1rmKg: 75.0,
        bodyweightKg: 60.0, // Ratio = 1.25
        gender: 'female',
        age: 25,
      )!;

      expect(res.liftKey, 'squat');
      expect(res.tier, StrengthTier.intermediate);
      expect(res.ratio, 1.25);
      expect(res.nextTier, StrengthTier.advanced);
      expect(res.nextTierTargetKg, 90.0); // 1.50 * 60 kg
      expect(res.kgToNextTier, 15.0);
    });

    test('applies McCulloch masters age coefficient for age 50+', () {
      // At age 60, coefficient is 1.30.
      final coef40 = StrengthStandardsService.ageCoefficient(40);
      final coef60 = StrengthStandardsService.ageCoefficient(60);

      expect(coef40, 1.0);
      expect(coef60, 1.30);

      // Bench standard for Intermediate is 1.00 at age 40, but 1.00 / 1.30 = 0.77 at age 60.
      final resYoung = StrengthStandardsService.evaluate(
        exerciseName: 'Bench Press',
        bestE1rmKg: 65.0,
        bodyweightKg: 80.0, // Ratio = 0.8125
        gender: 'male',
        age: 25,
      )!;
      // For young lifter, 0.8125 is Novice (Intermediate is 1.00)
      expect(resYoung.tier, StrengthTier.novice);

      final resMaster = StrengthStandardsService.evaluate(
        exerciseName: 'Bench Press',
        bestE1rmKg: 65.0,
        bodyweightKg: 80.0, // Ratio = 0.8125
        gender: 'male',
        age: 60,
      )!;
      // For 60-year old master, threshold is adjusted down to 0.77, so 0.8125 qualifies as Intermediate!
      expect(resMaster.tier, StrengthTier.intermediate);
    });

    test('handles elite tier lifter (no higher tier)', () {
      final res = StrengthStandardsService.evaluate(
        exerciseName: 'Conventional Deadlift',
        bestE1rmKg: 240.0,
        bodyweightKg: 80.0, // Ratio = 3.0 (Elite threshold is 3.0)
        gender: 'male',
      )!;

      expect(res.tier, StrengthTier.elite);
      expect(res.isElite, isTrue);
      expect(res.nextTier, isNull);
      expect(res.kgToNextTier, isNull);
      expect(res.progressFraction, 1.0);
    });
  });
}
