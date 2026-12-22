import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/screens/analytics_screen.dart';
import 'package:kynetix/services/admin_analytics.dart';
import 'package:kynetix/widgets/analytics_charts.dart';

// The admin analytics screen and its data layer, against a fake source
// shaped like the live analytics_dashboard / analytics_users /
// analytics_user_detail output (synthetic people; no real accounts).

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> dashJson({int days = 30, DateTime? today}) {
  final t = DateUtils.dateOnly(today ?? DateTime.now());
  return {
    'generated_at': DateTime.now().toUtc().toIso8601String(),
    'days': days,
    'headline': {
      'total_users': 28, 'new_users': 3, 'new_prev': 7, 'active': 6, 'active_prev': 12,
      'dau': 2, 'wau': 3, 'mau': 7, 'avg_dau_30': 1.75, 'went_quiet': 8,
    },
    'series': [
      for (var i = days - 1; i >= 0; i--)
        {
          'day': _ymd(t.subtract(Duration(days: i))),
          'active': i % 3, 'new_users': i == 4 ? 2 : 0, 'meals': i % 5, 'workouts': i % 7 == 0 ? 1 : 0,
          'kyno': i % 4 == 0 ? 2 : 0, 'errors': i == 1 ? 3 : 0, 'ai': i % 6,
        },
    ],
    'funnel': {'joined': 3, 'onboarded': 2, 'logged_meal': 1, 'trained': 0, 'came_back': 1, 'active_7d': 0},
    'retention': [
      {'week': _ymd(t.subtract(const Duration(days: 14))), 'users': 2, 'cells': [{'k': 1, 'eligible': 2, 'retained': 1}]},
      {
        'week': _ymd(t.subtract(const Duration(days: 35))),
        'users': 3,
        'cells': [
          {'k': 1, 'eligible': 3, 'retained': 3},
          {'k': 2, 'eligible': 3, 'retained': 1},
          {'k': 3, 'eligible': 3, 'retained': 0},
        ],
      },
    ],
    'features': {
      'active': 6,
      'items': [
        {'key': 'meal_logged', 'events': 173, 'users': 4},
        {'key': 'meal_photo', 'events': 33, 'users': 1},
        {'key': 'kyno_message_sent', 'events': 15, 'users': 2},
        {'key': 'share_exported', 'events': 0, 'users': 0},
      ],
      'meal_methods': {'text': 110, 'photo': 33, 'quick': 23, 'barcode': 5, 'repeat': 2},
      'barcode_found': 5,
      'tabs': {'train': 44, 'nutrition': 25, 'kyno': 23, 'profile': 20},
      'workout': {'finished': 10, 'avg_sets': 14.4, 'avg_minutes': 45.6, 'prs': 6},
    },
    'versions': [
      {'version': '1.0.0+15', 'users': 3},
      {'version': '1.2.0+17', 'users': 2},
      {'version': '1.0.0-beta.12+2013', 'users': 1},
    ],
    'platforms': [],
    'quality': {
      'errors': 8, 'errors_prev': 14, 'error_users': 1,
      'top_errors': [
        {
          'type': 'flutter:LateError', 'message': "LateInitializationError: Field '_controller' has not been initialized.",
          'hits': 3, 'users': 1, 'last_at': DateTime.now().toUtc().toIso8601String(), 'versions': ['1.0.0+15'],
        },
      ],
      'cold_starts': 153, 'cold_start_p50': 295, 'cold_start_p90': 488, 'feedback': 0, 'kyno_reports': 0,
    },
    'ai': {'requests': 112, 'requests_prev': 166, 'images': 35, 'users': 4, 'chatgpt_linked': 1},
    'audience': {
      'ages': {'adult': 22, 'unknown': 4},
      'goals': {'Maintenance': 11, 'Lean Bulk': 4},
      'sign_in': {'google': 19, 'email': 9, 'phone': 2},
      'share_foods_off': 1, 'shared_foods': 356, 'shared_foods_new': 12,
    },
  };
}

List<Map<String, dynamic>> usersJson() {
  final now = DateTime.now().toUtc();
  String ago(Duration d) => now.subtract(d).toIso8601String();
  return [
    {
      'user_id': 'u-asha', 'email': 'asha@example.com', 'name': 'Asha', 'signed_up_at': ago(const Duration(days: 60)),
      'last_seen_at': ago(const Duration(hours: 2)), 'age': 28, 'goal': 'Maintenance', 'providers': ['google'],
      'app_version': '1.2.0+17', 'active_days': 27, 'meals': 114, 'workouts': 5, 'kyno': 4, 'errors': 0,
      'ai_requests': 33, 'days_logged': 267, 'workouts_total': 94, 'strip': [1, 2, 0, 0, 3, 4, 2, 0, 1, 5, 2, 2, 8, 4],
    },
    {
      'user_id': 'u-ravi', 'email': 'ravi@example.com', 'name': '', 'signed_up_at': ago(const Duration(days: 3)),
      'last_seen_at': ago(const Duration(days: 2)), 'age': 16, 'providers': ['email'], 'app_version': '1.0.0+15',
      'active_days': 2, 'meals': 3, 'workouts': 0, 'kyno': 1, 'errors': 3, 'strip': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0],
    },
    {
      'user_id': 'u-meera', 'email': 'meera@example.com', 'name': 'Meera', 'signed_up_at': ago(const Duration(days: 90)),
      'last_seen_at': ago(const Duration(days: 12)), 'active_days': 1, 'meals': 1, 'strip': List.filled(14, 0),
    },
    {
      'user_id': 'u-old', 'email': 'old@example.com', 'name': 'Old Timer', 'signed_up_at': ago(const Duration(days: 200)),
      'last_seen_at': ago(const Duration(days: 80)), 'strip': List.filled(14, 0),
    },
  ];
}

Map<String, dynamic> detailJson() {
  final now = DateTime.now();
  final today = DateUtils.dateOnly(now);
  String at(DateTime d) => d.toUtc().toIso8601String();
  return {
    'profile': {
      'email': 'asha@example.com', 'name': 'Asha', 'age': 28, 'goal': 'Maintenance',
      'signed_up_at': at(now.subtract(const Duration(days: 60))), 'providers': ['google', 'email'],
      'share_foods': false, 'chatgpt': true,
    },
    'totals': {
      'days_logged': 267, 'workouts': 94, 'events': 881, 'first_event': at(now.subtract(const Duration(days: 62))),
      'kyno': 19, 'ai_requests': 100, 'achievements': 5, 'shared_foods': 12,
    },
    'series': [
      for (var i = 29; i >= 0; i--)
        {'day': _ymd(today.subtract(Duration(days: i))), 'events': i % 4, 'meals': i % 2, 'workouts': 0, 'kyno': 0, 'ai': 1},
    ],
    'versions': [
      {'version': '1.2.0+17', 'first_at': at(now.subtract(const Duration(hours: 5))), 'last_at': at(now)},
    ],
    'platforms': [
      {'platform': 'android W1UMS36H', 'last_at': at(now)},
    ],
    'errors': [],
    'timeline': [
      {'created_at': at(today.add(const Duration(hours: 9))), 'name': 'meal_logged', 'props': {'method': 'photo', 'kcal_bucket': '400_599'}},
      {'created_at': at(today.add(const Duration(hours: 8))), 'name': 'app_open', 'props': {'cold_start_ms': 210}},
      {
        'created_at': at(today.subtract(const Duration(hours: 5))),
        'name': 'workout_finished',
        'props': {'sets': 18, 'duration_min': 13, 'prs': 5},
      },
    ],
  };
}

class FakeSource implements AdminAnalyticsSource {
  FakeSource({this.failDashboard = false});
  bool failDashboard;
  final dashCalls = <int>[];
  final detailCalls = <String>[];

  @override
  Future<Dashboard> dashboard(int days) async {
    dashCalls.add(days);
    if (failDashboard) throw Exception('offline');
    return Dashboard.fromJson(dashJson(days: days));
  }

  @override
  Future<List<AdminUser>> users(int days) async => [for (final u in usersJson()) AdminUser.fromJson(u)];

  @override
  Future<UserDetail?> userDetail(String userId, int days) async {
    detailCalls.add(userId);
    return userId == 'u-asha' ? UserDetail.fromJson(detailJson()) : null;
  }
}

Future<void> pumpScreen(WidgetTester tester, FakeSource source, {Size size = const Size(400, 860), double textScale = 1, bool reduced = false}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale), disableAnimations: reduced),
      child: child!,
    ),
    home: AnalyticsScreen(key: UniqueKey(), source: source),
  ));
  await tester.pumpAndSettle();
}

Future<void> openView(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).first);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  group('parsing', () {
    test('reads every section of the dashboard', () {
      final d = Dashboard.fromJson(dashJson());
      expect(d.days, 30);
      expect(d.headline.active, 6);
      expect(d.headline.stickiness, closeTo(1.75 / 7, 1e-9));
      expect(d.series, hasLength(30));
      expect(d.series.last.day, DateUtils.dateOnly(DateTime.now()));
      expect(d.funnel.onboarded, 2);
      expect(d.retention.last.cell(2)!.share, closeTo(1 / 3, 1e-9));
      expect(d.retention.last.cell(5), isNull);
      expect(d.usage.feature('meal_photo')!.users, 1);
      expect(d.usage.mealMethods['quick'], 23);
      expect(d.quality.topErrors.single.shortType, 'LateError');
      expect(d.ai.chatgptLinked, 1);
      expect(d.audience.signIn['google'], 19);
    });

    test('garbage reads as zeros, never a crash', () {
      final d = Dashboard.fromJson({
        'headline': 'nope',
        'series': [1, 'x', {'day': 'bad', 'active': 'many'}],
        'retention': {'week': 1},
        'features': {'items': 'none', 'meal_methods': [1, 2]},
        'versions': null,
      });
      expect(d.headline.active, 0);
      expect(d.headline.stickiness, isNull);
      expect(d.series.single.active, 0);
      expect(d.retention, isEmpty);
      expect(d.usage.items, isEmpty);
      expect(d.versions, isEmpty);
      expect(AdminUser.fromJson(const {}).title, 'No name');
      expect(UserDetail.fromJson(const {}).timeline, isEmpty);
    });

    test('Play builds, the latest one, and who is behind', () {
      final d = Dashboard.fromJson(dashJson());
      final beta = d.versions.firstWhere((v) => v.version.startsWith('1.0.0-beta'));
      expect(beta.isStore, isFalse, reason: 'website APKs carry a 1000+ code');
      expect(d.latestStoreCode, 17);
      expect(d.onOldStoreBuild, 3);
      expect(const VersionShare(version: 'odd', users: 1).isStore, isFalse);
    });

    test('segments: new first, then by last seen', () {
      final now = DateTime.now();
      final users = [for (final u in usersJson()) AdminUser.fromJson(u)];
      expect(users.map((u) => u.segment(now)).toList(), [UserSegment.active, UserSegment.fresh, UserSegment.quiet, UserSegment.gone]);
      expect(users[1].isTeen, isTrue);
      expect(users[0].engagement, greaterThan(users[2].engagement));
    });

    test('events read in plain words with their details', () {
      expect(describeEvent('meal_logged', {'method': 'photo', 'kcal_bucket': '400_599'}),
          (title: 'Logged a meal', detail: 'Photo · 400 to 599 kcal'));
      expect(describeEvent('meal_logged', {'kcal_bucket': 'under_200'}).detail, 'under 200 kcal');
      expect(describeEvent('meal_edited', {'kcal_bucket': '900_plus'}).detail, '900+ kcal');
      expect(describeEvent('workout_finished', {'sets': 18, 'duration_min': 13, 'prs': 0}).detail, '18 sets · 13 min');
      expect(describeEvent('kyno_message_sent', {'has_photo': true}).title, 'Asked Kyno with a photo');
      expect(describeEvent('screen_view', {'tab': 'train'}).title, 'Went to Train');
      expect(describeEvent('barcode_scanned', {'found': false}).title, "Scanned a barcode we didn't know");
      expect(describeEvent('something_new', const {}).title, 'something new');
    });

    test('axis tops and shares', () {
      expect(niceCeil(0), 1);
      expect(niceCeil(3), 5);
      expect(niceCeil(11), 20);
      expect(niceCeil(50), 50);
      expect(niceCeil(173), 200);
      expect(percent(1, 3), '33%');
      expect(percent(1, 0), '0%');
    });
  });

  group('screen', () {
    testWidgets('overview leads with active people and the change', (tester) async {
      final source = FakeSource();
      await pumpScreen(tester, source);
      expect(source.dashCalls, [30]);
      expect(find.text('Active people, last 30 days'), findsOneWidget);
      expect(find.text('6'), findsWidgets);
      expect(find.text('6 vs previous 30 days'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget, reason: 'stickiness 1.75 of 7');
      await tester.scrollUntilVisible(find.text('How new people get on'), 300);
      expect(find.text('Finished setup'), findsOneWidget);
      expect(find.text('2 of 3'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Who comes back'), 300);
      await tester.scrollUntilVisible(find.text('100%'), 200);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a day reads it; the numbers sheet lists every day', (tester) async {
      await pumpScreen(tester, FakeSource());
      final chart = find.byType(ADailyBars).first;
      await tester.scrollUntilVisible(chart, 200);
      final box = tester.getRect(find.descendant(of: chart, matching: find.byType(CustomPaint)).first);
      await tester.tapAt(Offset(box.right - 3, box.center.dy));
      await tester.pump();
      expect(find.textContaining('active · 0 new'), findsOneWidget);
      await tester.tap(find.text('See the numbers').first);
      await tester.pumpAndSettle();
      expect(find.text('Active people per day'), findsWidgets);
      expect(find.text('Today'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the time range refetches everything', (tester) async {
      final source = FakeSource();
      await pumpScreen(tester, source);
      await tester.tap(find.bySemanticsLabel(RegExp('Time range')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Last 7 days'));
      await tester.pumpAndSettle();
      expect(source.dashCalls, [30, 7]);
      expect(find.text('Active people, last 7 days'), findsOneWidget);
    });

    testWidgets('a failed refresh keeps the numbers; a failed first load offers retry', (tester) async {
      final source = FakeSource();
      await pumpScreen(tester, source);
      source.failDashboard = true;
      await tester.tap(find.bySemanticsLabel(RegExp('Time range')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Last 90 days'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't refresh. Showing what we had."), findsOneWidget);
      expect(find.text('Active people, last 30 days'), findsOneWidget, reason: 'the old numbers stay');

      final broken = FakeSource(failDashboard: true);
      await pumpScreen(tester, broken);
      expect(find.text("Couldn't load the numbers"), findsOneWidget);
      broken.failDashboard = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Active people, last 30 days'), findsOneWidget);
    });

    testWidgets('usage and health tabs render their sections', (tester) async {
      await pumpScreen(tester, FakeSource());
      await openView(tester, 'Usage');
      expect(find.text('Meals logged'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Logged a meal from a photo'), 300);
      expect(find.text('1 of 6 · 33×'), findsOneWidget);
      expect(find.text('nobody'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Typed'), 300);
      expect(find.text('110 · 64%'), findsOneWidget);

      await openView(tester, 'Health');
      expect(find.text('People with no errors, last 30 days'), findsOneWidget);
      expect(find.text('83%'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('LateError'), 300);
      await tester.scrollUntilVisible(find.text('App versions'), 300);
      expect(find.text('3 of 6 people are on an older Play build.'), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining('Not from Play', findRichText: true), 200);
      expect(find.textContaining('Latest', findRichText: true), findsOneWidget);
      expect(find.textContaining('Older', findRichText: true), findsOneWidget);
      await tester.scrollUntilVisible(find.text('295 ms'), 300);
      expect(tester.takeException(), isNull);
    });

    testWidgets('users: filters, search, sort and a person in depth', (tester) async {
      final source = FakeSource();
      await pumpScreen(tester, source);
      await openView(tester, 'Users');
      expect(find.text('4 people'), findsOneWidget);
      expect(find.text('New 1'), findsOneWidget);

      await tester.ensureVisible(find.text('Quiet 1'));
      await tester.tap(find.text('Quiet 1'));
      await tester.pumpAndSettle();
      expect(find.text('Meera'), findsOneWidget);
      expect(find.text('Asha'), findsNothing);

      await tester.ensureVisible(find.text('All 4'));
      await tester.tap(find.text('All 4'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'RAVI');
      await tester.pumpAndSettle();
      expect(find.text('1 person'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('Nobody matches "zzz".'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sorted by last seen'));
      await tester.pumpAndSettle();
      expect(find.text('Sorted by most active'), findsOneWidget);

      await tester.tap(find.text('Asha'));
      await tester.pumpAndSettle();
      expect(source.detailCalls, ['u-asha']);
      expect(find.text('ChatGPT linked'), findsOneWidget);
      expect(find.text('Not sharing foods'), findsOneWidget);
      // The list page stays under the pushed detail page: scroll the top one.
      final page = find.byType(Scrollable).last;
      await tester.scrollUntilVisible(find.text('Timeline'), 400, scrollable: page);
      await tester.scrollUntilVisible(find.text('Logged a meal'), 300, scrollable: page);
      expect(find.text('Photo · 400 to 599 kcal'), findsOneWidget);
      expect(find.text('Opened the app'), findsNothing, reason: 'routine events hide by default');
      expect(find.text('Today'), findsWidgets);
      expect(find.text('Yesterday'), findsOneWidget);
      await tester.tap(find.text('Everything'));
      await tester.pumpAndSettle();
      expect(find.text('Opened the app'), findsOneWidget);
      expect(find.text('started in 210 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a deleted account says so', (tester) async {
      await pumpScreen(tester, FakeSource());
      await openView(tester, 'Users');
      await tester.tap(find.text('Meera'));
      await tester.pumpAndSettle();
      expect(find.text('This account no longer exists.'), findsOneWidget);
    });

    for (final reduced in [false, true]) {
      testWidgets('every view fits 360 dp at 1.3x text${reduced ? ' with animations off' : ''}', (tester) async {
        await pumpScreen(tester, FakeSource(), size: const Size(360, 740), textScale: 1.3, reduced: reduced);
        for (final view in ['Overview', 'Usage', 'Health', 'Users']) {
          await openView(tester, view);
          final list = find.byType(Scrollable).last;
          for (var i = 0; i < 14; i++) {
            await tester.drag(list, const Offset(0, -500));
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: view);
        }
      });
    }
  });
}
