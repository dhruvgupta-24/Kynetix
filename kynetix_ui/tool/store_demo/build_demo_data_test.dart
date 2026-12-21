// Builds the demo account's history for the Play Store captures, with the
// app's own models and food pipeline, so every number is one a new account
// would really get (curated foods, not anyone's own edits).
//
//   1. python tool/store_demo/upload_demo_data.py fetch  <account-file>   (split.json)
//   2. flutter test tool/store_demo/build_demo_data_test.dart --dart-define=DEMO_TODAY=2026-12-21
//   3. python tool/store_demo/upload_demo_data.py upload <account-file>
//
// Not part of `flutter test` (it lives outside test/). Reads and writes
// build/store_demo/. Nothing here talks to the network.
//
// A dev tool that drives the app's test hooks on purpose (it is a test run,
// just not one CI runs).
// ignore_for_file: invalid_use_of_visible_for_testing_member, avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/nutrition_result.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/models/workout_session.dart';
import 'package:kynetix/models/workout_split.dart';
import 'package:kynetix/services/cloud_sync_service.dart';
import 'package:kynetix/services/global_food_service.dart';
import 'package:kynetix/services/nutrition_pipeline.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/shared_food_service.dart';
import 'package:kynetix/services/user_session_coordinator.dart';

const _dir = 'build/store_demo';

/// Working weight per exercise in week 1 (kg; per dumbbell for DB lifts),
/// and the step it climbs by every [_stepEvery] weeks.
const _base = <String, (double, double)>{
  'flat_bench_press': (52.5, 2.5),
  'incline_db_press': (18, 2),
  'cable_chest_fly': (12.5, 2.5),
  'pec_dec': (40, 5),
  'tri_pushdown': (22.5, 2.5),
  'overhead_tri_ext': (17.5, 2.5),
  'lat_pulldown': (55, 2.5),
  'close_grip_cable_row': (50, 2.5),
  'tbar_row': (35, 2.5),
  'cable_pullover': (17.5, 2.5),
  'incline_db_curl': (10, 1),
  'machine_preacher_curl': (20, 2.5),
  'db_shoulder_press': (18, 2),
  'cable_lateral_raise': (5, 1.25),
  'face_pull': (20, 2.5),
  'lateral_raise': (7, 1),
  'shrugs': (24, 2),
  'leg_extension': (45, 5),
  'leg_press': (140, 10),
  'leg_curl': (35, 2.5),
  'adductor_machine': (45, 5),
  'calf_raise': (40, 5),
  'incline_bench_press': (42.5, 2.5),
  'machine_shoulder_press': (30, 2.5),
  'rod_tricep_pushdown': (25, 2.5),
  'skullcrusher': (20, 2.5),
  'pullups': (0, 0),
  'wide_grip_seated_row': (45, 2.5),
  'rear_delt_fly': (8, 1),
  'bb_curl': (25, 2.5),
  'hammer_curl': (12, 1),
};
const _stepEvery = 2; // weeks per step

/// A plain Indian week of eating, rotated across days. Every food here is
/// in the curated tables (the build fails if one is not).
const _breakfasts = [
  '3 boiled eggs with 2 slices bread with 1 cup chai',
  '2 aloo paratha with 1 katori curd',
  '2 egg omelette with 2 slices bread',
  '1 bowl oats with 250 ml milk with 1 banana',
  '2 paratha with 1 katori curd',
];
const _lunches = [
  '4 roti with 1 katori dal with 1 ladle rice',
  '3 roti with 1 katori chicken curry with 1 ladle rice',
  '3 roti with 1 katori rajma with 1 ladle rice',
  '3 roti with 1 katori paneer bhurji',
  '1 katori chole with 2 ladle rice',
];
const _snacks = [
  '1 banana with 1 cup chai',
  '1 bowl sprouts',
  '1 katori curd with 1 banana',
];
const _shake = '1 scoop whey with 300 ml milk';
const _dinners = [
  '3 roti with 1 katori chicken curry',
  '3 roti with 1 katori palak paneer with 1 katori dal',
  '3 roti with 1 katori egg curry',
  '3 roti with 1 katori mix veg sabzi with 1 katori dal',
  '2 bowl khichdi with 1 katori curd',
];

DateTime _today() {
  const raw = String.fromEnvironment('DEMO_TODAY');
  final now = DateTime.now();
  if (raw.isEmpty) return DateTime(now.year, now.month, now.day);
  final d = DateTime.parse(raw);
  return DateTime(d.year, d.month, d.day);
}

double _round(double kg, double step) => step <= 0 ? kg : (kg / step).round() * step;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'https://mock.supabase.co', anonKey: 'mock-anon-key');
    await GlobalFoodService.instance.init(fetchRemote: false);
  });

  test('build the demo account data', () async {
    final today = _today();
    final rng = math.Random(7);
    final prefs = await SharedPreferences.getInstance();
    await UserSessionCoordinator.instance.clearAllUserServices();
    SharedFoodService.instance.resetForTesting();
    SharedFoodService.instance.fetcherOverride = (_) async => const [];
    await UserSessionCoordinator.instance.initializeForUser('store_demo', prefsOverride: prefs);
    ProfileService.instance.currentUserProfile = UserProfile(
        name: 'Demo', age: 27, gender: 'male', height: 175, weight: 72,
        workoutDaysMin: 4, workoutDaysMax: 5, goal: 'Lean Bulk', portionAnchor: PortionAnchor.carbAnchored);

    // ── Meals: the 13 days before today ──────────────────────────────────
    final offCurated = <String>{};
    final cache = <String, NutritionResult>{};
    Future<NutritionResult> price(String text) async {
      final hit = cache[text];
      if (hit != null) return hit;
      final r = await NutritionPipeline.instance.estimateMeal(text);
      for (final i in r.items) {
        if (i.offlineGuess || NutritionPipeline.usedSharedNumbers(r, i.name)) {
          offCurated.add('$text -> ${i.name} (${r.estimationAudit?.memoryMatchUsed})');
        }
      }
      return cache[text] = r;
    }

    final days = <Map<String, dynamic>>[];
    for (var back = 13; back >= 1; back--) {
      final d = today.subtract(Duration(days: back));
      final log = DayLog();
      final plan = <(MealSection, String, int, int)>[
        (MealSection.breakfast, _breakfasts[back % _breakfasts.length], 8, 20 + rng.nextInt(25)),
        (MealSection.lunch, _lunches[(back * 3 + 1) % _lunches.length], 13, 10 + rng.nextInt(40)),
        if (back % 7 != 3) (MealSection.eveningSnack, _shake, 17, rng.nextInt(30)),
        (MealSection.eveningSnack, _snacks[back % _snacks.length], 18, 10 + rng.nextInt(30)),
        (MealSection.dinner, _dinners[(back * 2 + 3) % _dinners.length], 20, 30 + rng.nextInt(25)),
        if (back % 4 != 1) (MealSection.lateNight, '300 ml milk', 22, 30 + rng.nextInt(20)),
      ];
      for (final (section, text, h, m) in plan) {
        final at = DateTime(d.year, d.month, d.day, h, m);
        final r = await price(text);
        log.add(section, MealEntry(
          // Two snacks can share a section, so snacks carry their time too.
          id: 'demo_${dateKey(d).replaceAll('-', '')}_${section.name}${section == MealSection.eveningSnack ? '_$h' : ''}',
          rawInput: text,
          result: r,
          addedAt: at,
          updatedAt: at,
          section: section,
          dayOfWeek: at.weekday,
          parsedFoods: const [],
          finalSavedInput: text,
        ));
      }
      // An earlier build gave both snacks one id; retire it (the server keeps
      // the tombstone, so the old copy never comes back).
      days.add(CloudSyncService.dayMergeParams(dateKey(d), log, {
        'demo_${dateKey(d).replaceAll('-', '')}_eveningSnack': DateTime(today.year, today.month, today.day).toUtc().toIso8601String(),
      }));
      var kcal = 0.0, protein = 0.0;
      for (final sec in MealSection.values) {
        for (final e in log.entriesFor(sec)) {
          kcal += e.result.calories.mid;
          protein += e.result.protein.mid;
        }
      }
      print('${dateKey(d)}  ${kcal.round()} kcal  ${protein.round()} g');
    }
    expect(offCurated, isEmpty, reason: 'every demo food must come from the curated tables:\n${offCurated.join('\n')}');

    // ── Workouts: four weeks of the split, a missed day here and there ────
    final split = jsonDecode(File('$_dir/split.json').readAsStringSync()) as Map<String, dynamic>;
    final byWeekday = <int, (String, List<Exercise>)>{};
    for (final day in (split['days'] as List).cast<Map<String, dynamic>>()) {
      final ex = (day['exercises'] as List? ?? const []).cast<Map<String, dynamic>>();
      if (ex.isEmpty) continue;
      byWeekday[day['weekday'] as int] = (day['name'] as String, ex.map(Exercise.fromJson).toList());
    }
    final sessions = <Map<String, dynamic>>[];
    const skip = {9, 17, 24}; // days back with no workout: life happens
    for (var back = 28; back >= 1; back--) {
      if (skip.contains(back)) continue;
      final d = today.subtract(Duration(days: back));
      final day = byWeekday[d.weekday];
      if (day == null) continue;
      final week = (28 - back) ~/ 7; // 0..3
      final entries = <ExerciseEntry>[];
      for (final ex in day.$2) {
        final (base, step) = _base[ex.id] ?? (20.0, 2.5);
        final w = _round(base + step * (week ~/ _stepEvery), step <= 0 ? 0 : step / 2);
        final topReps = 10 - (week % _stepEvery); // reps climb, then the weight does
        entries.add(ExerciseEntry(exercise: ex, sets: [
          for (var s = 0; s < 3; s++) SetEntry(weight: w, reps: math.max(6, topReps - s)),
        ]));
      }
      final start = DateTime(d.year, d.month, d.day, 7, 10 + rng.nextInt(30));
      final session = WorkoutSession(
        id: 'ws_demo_${dateKey(d).replaceAll('-', '')}',
        date: start,
        splitDayName: day.$1,
        splitDayWeekday: d.weekday,
        entries: entries,
        durationMinutes: 48 + rng.nextInt(16),
      );
      sessions.add(CloudSyncService.workoutRow(session, 'USER_ID'));
    }

    // ── Weigh-ins: a lean bulk, every two or three days ───────────────────
    final weights = <Map<String, dynamic>>[];
    for (var back = 35; back >= 1; back -= 2 + (back % 3 == 0 ? 1 : 0)) {
      final d = today.subtract(Duration(days: back));
      final trend = 70.9 + (35 - back) * (1.2 / 34);
      final kg = ((trend + (rng.nextDouble() - 0.5) * 0.5) * 10).round() / 10;
      weights.add({'date_key': dateKey(d), 'weight_kg': kg});
    }

    final out = {
      'today': dateKey(today),
      'days': days,
      'sessions': sessions,
      'weights': weights,
      'priced': {for (final e in cache.entries) e.key: {'kcal': e.value.calories.mid.round(), 'protein': e.value.protein.mid.round()}},
    };
    File('$_dir/demo_data.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(out));
    print('days ${days.length}, sessions ${sessions.length}, weights ${weights.length}');
    for (final e in cache.entries) {
        print('${e.value.calories.mid.round().toString().padLeft(5)} kcal ${e.value.protein.mid.round().toString().padLeft(3)} g  ${e.key}');
    }
  });
}
