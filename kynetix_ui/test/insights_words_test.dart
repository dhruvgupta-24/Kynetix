import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kynetix/models/insights_models.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/insights_screen.dart';
import 'package:kynetix/screens/profile_screen.dart';
import 'package:kynetix/services/profile_service.dart';

// Reports in plain words: days, not "hit rates"; a change of nothing reads as
// no change, never "-0%"; and Settings writes numbers the way they are said.

InsightsTally _tally({int logged = 7, double share = 1, int protein = 0, int calories = 0, int trained = 4, double quality = 0}) =>
    InsightsTally.of(
      ConsistencyScore(
        loggingConsistency: share,
        proteinAdherence: protein / logged,
        calorieAdherence: calories / logged,
        gymAttendance: 1,
        mealQuality: quality,
        score: 50,
      ),
      logged: logged,
      trained: trained,
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(url: 'https://mock.supabase.co', publishableKey: 'mock-anon-key');
    } catch (_) {}
  });

  test('shares count back into whole days', () {
    final week = _tally(logged: 6, share: 6 / 7, protein: 4, calories: 1, quality: 0.718);
    expect((week.days, week.logged, week.protein, week.calories, week.quality), (7, 6, 4, 1, 72));
    expect(week.ofLogged, ' of 6 logged days');
    // A week still running: 3 of the 3 days so far.
    final running = _tally(logged: 3, share: 1);
    expect(running.days, 3);
    expect(running.ofLogged, ' of 3 days');
    // A whole month.
    expect(_tally(logged: 21, share: 21 / 31).days, 31);
  });

  test('a change of nothing is no change, whichever side of zero it falls', () {
    for (final v in [0.0, -0.0, 0.3, -0.3, -0.49, double.nan, double.infinity]) {
      expect(insightsShift(v), 'No change', reason: '$v');
    }
    expect(insightsShift(12.4), 'Up 12%');
    expect(insightsShift(-8.2), 'Down 8%');
    expect(insightsShift(1240), 'Up 1,240%');
    expect(insightsShift(-100), 'None yet');

    const than = 'the week before';
    // Meal quality fell by 0.3 of a point: this printed "Meal quality -0%".
    final line = insightsChangeLine(_tally(quality: 0.597), _tally(quality: 0.600), than: than);
    expect(line, 'No change from the week before.');
    expect(insightsScoreLine(0, than: than), 'The same score as the week before.');
    expect(insightsGainLine(const TopImprovement(metric: ImprovementMetric.mealQuality, label: '', delta: 0.2)),
        'Meal quality improved the most.');
  });

  test('what changed is said in days', () {
    final now = _tally(logged: 7, protein: 3, calories: 1, trained: 3, quality: 0.70);
    final before = _tally(logged: 5, share: 5 / 7, protein: 1, calories: 2, trained: 3, quality: 0.66);
    expect(
      insightsChangeLine(now, before, than: 'the week before'),
      'Against the week before: 2 more logged days, 2 more protein days, 1 fewer calorie day and meal quality up 4 points. '
      'No change in training.',
    );
    expect(insightsScoreLine(-1, than: 'October'), 'Down 1 point on October.');
  });

  testWidgets('Settings writes thousands, ranges and eating styles as they are said', (tester) async {
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Arjun', age: 25, gender: 'Male', height: 178, weight: 72.4, workoutDaysMin: 4, workoutDaysMax: 5,
      goal: 'Fat Loss', portionAnchor: PortionAnchor.carbAnchored,
    );
    tester.view.physicalSize = const Size(411, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('4 to 5 a week'), findsOneWidget);
    expect(find.text('Roti or rice first'), findsOneWidget);
    final words = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').toList();
    expect(words.where((w) => RegExp(r'\d,\d{3} kcal').hasMatch(w)), isNotEmpty);
    expect(words.where((w) => RegExp(r'\d{4,}').hasMatch(w)), isEmpty, reason: 'no bare thousands');
  });
}
