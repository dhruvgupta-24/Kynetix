import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// ─── Admin analytics (curators only) ─────────────────────────────────────────
// Reads analytics_dashboard, analytics_users and analytics_user_detail
// (supabase/migrations/20261222120000_analytics_dashboard.sql). Each checks
// the caller is in app_curators and raises otherwise. Parsing is lenient: a
// missing or odd field reads as zero or empty, never a crash, so a newer
// server can add fields without breaking older builds.
//
// Days are UTC days, as the server counts them.

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
double? _dbl(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
DateTime? _date(Object? v) {
  final d = v is String ? DateTime.tryParse(v) : null;
  return d == null ? null : DateTime(d.year, d.month, d.day);
}

Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};
List<Map<String, dynamic>> _list(Object? v) => [
      for (final x in (v is List ? v : const []))
        if (x is Map) Map<String, dynamic>.from(x),
    ];
Map<String, int> _counts(Object? v) => {for (final e in _map(v).entries) e.key: _int(e.value)};
List<String> _strings(Object? v) => [
      for (final x in (v is List ? v : const []))
        if (x is String && x.isNotEmpty) x,
    ];

// ── Dashboard ───────────────────────────────────────────────────────────────

/// One UTC day of activity. The dashboard fills [active] to [ai]; a user's
/// own series fills [events] and the per-action counts.
@immutable
class DayPoint {
  const DayPoint({
    required this.day,
    this.active = 0,
    this.newUsers = 0,
    this.meals = 0,
    this.workouts = 0,
    this.kyno = 0,
    this.errors = 0,
    this.ai = 0,
    this.events = 0,
  });

  factory DayPoint.fromJson(Map<String, dynamic> j) => DayPoint(
        day: _date(j['day']) ?? DateTime(2000),
        active: _int(j['active']),
        newUsers: _int(j['new_users']),
        meals: _int(j['meals']),
        workouts: _int(j['workouts']),
        kyno: _int(j['kyno']),
        errors: _int(j['errors']),
        ai: _int(j['ai']),
        events: _int(j['events']),
      );

  final DateTime day;
  final int active, newUsers, meals, workouts, kyno, errors, ai, events;
}

@immutable
class Headline {
  const Headline({
    this.totalUsers = 0,
    this.newUsers = 0,
    this.newPrev = 0,
    this.active = 0,
    this.activePrev = 0,
    this.dau = 0,
    this.wau = 0,
    this.mau = 0,
    this.avgDau30 = 0,
    this.wentQuiet = 0,
  });

  factory Headline.fromJson(Map<String, dynamic> j) => Headline(
        totalUsers: _int(j['total_users']),
        newUsers: _int(j['new_users']),
        newPrev: _int(j['new_prev']),
        active: _int(j['active']),
        activePrev: _int(j['active_prev']),
        dau: _int(j['dau']),
        wau: _int(j['wau']),
        mau: _int(j['mau']),
        avgDau30: _dbl(j['avg_dau_30']) ?? 0,
        wentQuiet: _int(j['went_quiet']),
      );

  final int totalUsers, newUsers, newPrev, active, activePrev, dau, wau, mau, wentQuiet;

  /// Average daily actives over the last 30 days.
  final double avgDau30;

  /// Average daily actives over monthly actives: how many days a month a
  /// typical active person opens the app, as a share. Null with no MAU.
  double? get stickiness => mau == 0 ? null : (avgDau30 / mau).clamp(0.0, 1.0);
}

/// How far the people who joined this period got.
@immutable
class Funnel {
  const Funnel({this.joined = 0, this.onboarded = 0, this.loggedMeal = 0, this.trained = 0, this.cameBack = 0, this.active7d = 0});

  factory Funnel.fromJson(Map<String, dynamic> j) => Funnel(
        joined: _int(j['joined']),
        onboarded: _int(j['onboarded']),
        loggedMeal: _int(j['logged_meal']),
        trained: _int(j['trained']),
        cameBack: _int(j['came_back']),
        active7d: _int(j['active_7d']),
      );

  final int joined, onboarded, loggedMeal, trained, cameBack, active7d;
}

/// Week [k] after signup: of [eligible] people whose week k has begun,
/// [retained] used the app during it.
@immutable
class RetentionCell {
  const RetentionCell({required this.k, required this.eligible, required this.retained});

  factory RetentionCell.fromJson(Map<String, dynamic> j) =>
      RetentionCell(k: _int(j['k']), eligible: _int(j['eligible']), retained: _int(j['retained']));

  final int k, eligible, retained;
  double get share => eligible == 0 ? 0 : retained / eligible;
}

@immutable
class Cohort {
  const Cohort({required this.week, required this.users, required this.cells});

  factory Cohort.fromJson(Map<String, dynamic> j) => Cohort(
        week: _date(j['week']) ?? DateTime(2000),
        users: _int(j['users']),
        cells: [for (final c in _list(j['cells'])) RetentionCell.fromJson(c)],
      );

  final DateTime week;
  final int users;
  final List<RetentionCell> cells;

  RetentionCell? cell(int k) {
    for (final c in cells) {
      if (c.k == k) return c;
    }
    return null;
  }
}

@immutable
class FeatureUse {
  const FeatureUse({required this.key, required this.events, required this.users});

  factory FeatureUse.fromJson(Map<String, dynamic> j) =>
      FeatureUse(key: '${j['key'] ?? ''}', events: _int(j['events']), users: _int(j['users']));

  final String key;
  final int events, users;

  /// Plain-language name for the feature list.
  String get label => switch (key) {
        'meal_logged' => 'Logged a meal',
        'meal_photo' => 'Logged a meal from a photo',
        'barcode_scanned' => 'Scanned a barcode',
        'meal_edited' => 'Edited a meal',
        'workout_started' => 'Started a workout',
        'workout_finished' => 'Finished a workout',
        'kyno_message_sent' => 'Asked Kyno',
        'kyno_photo' => 'Sent Kyno a photo',
        'share_exported' => 'Shared a workout card',
        'widget_pinned' => 'Added a home screen widget',
        'health_connected' => 'Connected Health Connect',
        'targets_changed' => 'Changed their targets',
        'feedback_sent' => 'Sent feedback',
        _ => key.replaceAll('_', ' '),
      };
}

@immutable
class WorkoutStats {
  const WorkoutStats({this.finished = 0, this.avgSets, this.avgMinutes, this.prs = 0});

  factory WorkoutStats.fromJson(Map<String, dynamic> j) => WorkoutStats(
        finished: _int(j['finished']),
        avgSets: _dbl(j['avg_sets']),
        avgMinutes: _dbl(j['avg_minutes']),
        prs: _int(j['prs']),
      );

  final int finished, prs;
  final double? avgSets, avgMinutes;
}

@immutable
class Usage {
  const Usage({
    this.active = 0,
    this.items = const [],
    this.mealMethods = const {},
    this.barcodeFound = 0,
    this.tabs = const {},
    this.workout = const WorkoutStats(),
  });

  factory Usage.fromJson(Map<String, dynamic> j) => Usage(
        active: _int(j['active']),
        items: [for (final f in _list(j['items'])) FeatureUse.fromJson(f)],
        mealMethods: _counts(j['meal_methods']),
        barcodeFound: _int(j['barcode_found']),
        tabs: _counts(j['tabs']),
        workout: WorkoutStats.fromJson(_map(j['workout'])),
      );

  /// Distinct people active this period: the denominator for adoption.
  final int active;
  final List<FeatureUse> items;
  final Map<String, int> mealMethods;
  final int barcodeFound;
  final Map<String, int> tabs;
  final WorkoutStats workout;

  FeatureUse? feature(String key) {
    for (final f in items) {
      if (f.key == key) return f;
    }
    return null;
  }

  static String methodLabel(String method) => switch (method) {
        'text' => 'Typed',
        'photo' => 'Photo',
        'quick' => 'Quick add',
        'barcode' => 'Barcode',
        'repeat' => 'Repeated a meal',
        _ => method.isEmpty ? 'Other' : '${method[0].toUpperCase()}${method.substring(1)}',
      };

  static String tabLabel(String tab) => switch (tab) {
        'nutrition' => 'Nutrition',
        'train' => 'Train',
        'kyno' => 'Kyno',
        'profile' => 'Profile',
        _ => tab,
      };
}

/// One build and how many active people were last seen on it.
@immutable
class VersionShare {
  const VersionShare({required this.version, required this.users});

  factory VersionShare.fromJson(Map<String, dynamic> j) =>
      VersionShare(version: '${j['version'] ?? ''}', users: _int(j['users']));

  /// As the app reports it: `name+code`, for example `1.2.0+17`.
  final String version;
  final int users;

  String get name => version.split('+').first;
  int? get code => version.contains('+') ? int.tryParse(version.split('+').last) : null;

  /// Play builds have plain version codes. Website APKs and test builds add
  /// 1000 or more (the split-per-abi offset, or a test build number).
  bool get isStore => (code ?? 0) > 0 && code! < 1000;
}

@immutable
class TopError {
  const TopError({required this.type, required this.message, required this.hits, required this.users, this.lastAt, this.versions = const []});

  factory TopError.fromJson(Map<String, dynamic> j) => TopError(
        type: '${j['type'] ?? 'error'}',
        message: '${j['message'] ?? ''}',
        hits: _int(j['hits']),
        users: _int(j['users']),
        lastAt: _time(j['last_at']),
        versions: _strings(j['versions']),
      );

  final String type, message;
  final int hits, users;
  final DateTime? lastAt;
  final List<String> versions;

  /// `flutter:LateError` reads as `LateError`.
  String get shortType => type.contains(':') ? type.split(':').last : type;
}

@immutable
class Quality {
  const Quality({
    this.errors = 0,
    this.errorsPrev = 0,
    this.errorUsers = 0,
    this.topErrors = const [],
    this.coldStarts = 0,
    this.coldStartP50,
    this.coldStartP90,
    this.feedback = 0,
    this.kynoReports = 0,
  });

  factory Quality.fromJson(Map<String, dynamic> j) => Quality(
        errors: _int(j['errors']),
        errorsPrev: _int(j['errors_prev']),
        errorUsers: _int(j['error_users']),
        topErrors: [for (final e in _list(j['top_errors'])) TopError.fromJson(e)],
        coldStarts: _int(j['cold_starts']),
        coldStartP50: _dbl(j['cold_start_p50'])?.round(),
        coldStartP90: _dbl(j['cold_start_p90'])?.round(),
        feedback: _int(j['feedback']),
        kynoReports: _int(j['kyno_reports']),
      );

  final int errors, errorsPrev, errorUsers, coldStarts, feedback, kynoReports;
  final List<TopError> topErrors;
  final int? coldStartP50, coldStartP90;
}

@immutable
class AiUse {
  const AiUse({this.requests = 0, this.requestsPrev = 0, this.images = 0, this.users = 0, this.chatgptLinked = 0});

  factory AiUse.fromJson(Map<String, dynamic> j) => AiUse(
        requests: _int(j['requests']),
        requestsPrev: _int(j['requests_prev']),
        images: _int(j['images']),
        users: _int(j['users']),
        chatgptLinked: _int(j['chatgpt_linked']),
      );

  final int requests, requestsPrev, images, users, chatgptLinked;
}

@immutable
class Audience {
  const Audience({
    this.ages = const {},
    this.goals = const {},
    this.signIn = const {},
    this.shareFoodsOff = 0,
    this.sharedFoods = 0,
    this.sharedFoodsNew = 0,
  });

  factory Audience.fromJson(Map<String, dynamic> j) => Audience(
        ages: _counts(j['ages']),
        goals: _counts(j['goals']),
        signIn: _counts(j['sign_in']),
        shareFoodsOff: _int(j['share_foods_off']),
        sharedFoods: _int(j['shared_foods']),
        sharedFoodsNew: _int(j['shared_foods_new']),
      );

  final Map<String, int> ages, goals, signIn;
  final int shareFoodsOff, sharedFoods, sharedFoodsNew;

  static String signInLabel(String provider) => switch (provider) {
        'google' => 'Google',
        'email' => 'Email',
        'phone' => 'Phone',
        _ => provider,
      };

  static String ageLabel(String bucket) => switch (bucket) {
        'adult' => 'Adults',
        'teen' => 'Teens (13 to 17)',
        _ => 'Age not given',
      };
}

@immutable
class Dashboard {
  const Dashboard({
    required this.days,
    this.generatedAt,
    this.headline = const Headline(),
    this.series = const [],
    this.funnel = const Funnel(),
    this.retention = const [],
    this.usage = const Usage(),
    this.versions = const [],
    this.quality = const Quality(),
    this.ai = const AiUse(),
    this.audience = const Audience(),
  });

  factory Dashboard.fromJson(Map<String, dynamic> j) => Dashboard(
        days: _int(j['days']),
        generatedAt: _time(j['generated_at']),
        headline: Headline.fromJson(_map(j['headline'])),
        series: [for (final d in _list(j['series'])) DayPoint.fromJson(d)],
        funnel: Funnel.fromJson(_map(j['funnel'])),
        retention: [for (final c in _list(j['retention'])) Cohort.fromJson(c)],
        usage: Usage.fromJson(_map(j['features'])),
        versions: [for (final v in _list(j['versions'])) VersionShare.fromJson(v)],
        quality: Quality.fromJson(_map(j['quality'])),
        ai: AiUse.fromJson(_map(j['ai'])),
        audience: Audience.fromJson(_map(j['audience'])),
      );

  final int days;
  final DateTime? generatedAt;
  final Headline headline;
  final List<DayPoint> series;
  final Funnel funnel;
  final List<Cohort> retention;
  final Usage usage;
  final List<VersionShare> versions;
  final Quality quality;
  final AiUse ai;
  final Audience audience;

  /// The highest Play version code anyone active is on.
  int? get latestStoreCode {
    int? best;
    for (final v in versions) {
      if (v.isStore && (best == null || v.code! > best)) best = v.code;
    }
    return best;
  }

  /// Active people last seen on a Play build older than [latestStoreCode].
  int get onOldStoreBuild {
    final latest = latestStoreCode;
    if (latest == null) return 0;
    return versions.where((v) => v.isStore && v.code! < latest).fold(0, (s, v) => s + v.users);
  }
}

// ── Users ───────────────────────────────────────────────────────────────────

/// Where someone stands, from when they joined and when they were last seen.
enum UserSegment {
  fresh('New'),
  active('Active'),
  quiet('Quiet'),
  gone('Gone');

  const UserSegment(this.label);
  final String label;
}

@immutable
class AdminUser {
  const AdminUser({
    required this.id,
    this.email = '',
    this.name = '',
    this.signedUp,
    this.lastSeen,
    this.age,
    this.goal,
    this.providers = const [],
    this.appVersion,
    this.platform,
    this.activeDays = 0,
    this.meals = 0,
    this.workouts = 0,
    this.kyno = 0,
    this.errors = 0,
    this.aiRequests = 0,
    this.daysLogged = 0,
    this.workoutsTotal = 0,
    this.strip = const [],
  });

  factory AdminUser.fromJson(Map<String, dynamic> j) => AdminUser(
        id: '${j['user_id'] ?? ''}',
        email: (j['email'] as String?) ?? '',
        name: ((j['name'] as String?) ?? '').trim(),
        signedUp: _time(j['signed_up_at']),
        lastSeen: _time(j['last_seen_at']),
        age: j['age'] is num ? (j['age'] as num).toInt() : null,
        goal: (j['goal'] as String?)?.trim(),
        providers: _strings(j['providers']),
        appVersion: j['app_version'] as String?,
        platform: j['platform'] as String?,
        activeDays: _int(j['active_days']),
        meals: _int(j['meals']),
        workouts: _int(j['workouts']),
        kyno: _int(j['kyno']),
        errors: _int(j['errors']),
        aiRequests: _int(j['ai_requests']),
        daysLogged: _int(j['days_logged']),
        workoutsTotal: _int(j['workouts_total']),
        strip: [for (final v in (j['strip'] is List ? j['strip'] as List : const [])) _int(v)],
      );

  final String id, email, name;
  final DateTime? signedUp, lastSeen;
  final int? age;
  final String? goal, appVersion, platform;
  final List<String> providers;
  final int activeDays, meals, workouts, kyno, errors, aiRequests, daysLogged, workoutsTotal;

  /// Events per day for the last 14 days, oldest first.
  final List<int> strip;

  String get title => name.isNotEmpty ? name : (email.isNotEmpty ? email : 'No name');
  bool get isTeen => age != null && age! < 18;

  bool joinedWithin(DateTime now, int days) => signedUp != null && now.difference(signedUp!).inDays < days;
  bool seenWithin(DateTime now, int days) => lastSeen != null && now.difference(lastSeen!).inDays < days;

  /// New beats everything else for the first week; then by last seen:
  /// within 7 days active, within 30 quiet, else gone.
  UserSegment segment(DateTime now) {
    if (joinedWithin(now, 7)) return UserSegment.fresh;
    if (seenWithin(now, 7)) return UserSegment.active;
    if (seenWithin(now, 30)) return UserSegment.quiet;
    return UserSegment.gone;
  }

  /// A rough "how engaged" score for sorting: active days dominate, then
  /// the core actions.
  int get engagement => activeDays * 10 + meals + workouts * 3 + kyno * 2;
}

// ── One user ────────────────────────────────────────────────────────────────

@immutable
class AppEvent {
  const AppEvent({required this.at, required this.name, this.props = const {}, this.version});

  factory AppEvent.fromJson(Map<String, dynamic> j) => AppEvent(
        at: _time(j['created_at']) ?? DateTime(2000),
        name: '${j['name'] ?? ''}',
        props: _map(j['props']),
        version: j['app_version'] as String?,
      );

  final DateTime at;
  final String name;
  final Map<String, dynamic> props;
  final String? version;

  /// App opens and tab switches: plentiful, rarely interesting.
  bool get isRoutine => name == 'app_open' || name == 'screen_view';

  String get title => describeEvent(name, props).title;
  String? get detail => describeEvent(name, props).detail;
}

@immutable
class SeenOn {
  const SeenOn({required this.label, this.firstAt, this.lastAt});
  final String label;
  final DateTime? firstAt, lastAt;
}

@immutable
class UserError {
  const UserError({required this.at, required this.type, required this.message, this.version});
  final DateTime at;
  final String type, message;
  final String? version;
}

@immutable
class UserDetail {
  const UserDetail({
    this.email = '',
    this.name = '',
    this.age,
    this.goal,
    this.signedUp,
    this.lastSignIn,
    this.providers = const [],
    this.shareFoods,
    this.chatgpt = false,
    this.daysLogged = 0,
    this.workouts = 0,
    this.events = 0,
    this.firstEvent,
    this.kyno = 0,
    this.aiRequests = 0,
    this.achievements = 0,
    this.sharedFoods = 0,
    this.series = const [],
    this.versions = const [],
    this.devices = const [],
    this.errors = const [],
    this.timeline = const [],
  });

  factory UserDetail.fromJson(Map<String, dynamic> j) {
    final p = _map(j['profile']);
    final t = _map(j['totals']);
    return UserDetail(
      email: (p['email'] as String?) ?? '',
      name: ((p['name'] as String?) ?? '').trim(),
      age: p['age'] is num ? (p['age'] as num).toInt() : null,
      goal: (p['goal'] as String?)?.trim(),
      signedUp: _time(p['signed_up_at']),
      lastSignIn: _time(p['last_sign_in_at']),
      providers: _strings(p['providers']),
      shareFoods: p['share_foods'] is bool ? p['share_foods'] as bool : null,
      chatgpt: p['chatgpt'] == true,
      daysLogged: _int(t['days_logged']),
      workouts: _int(t['workouts']),
      events: _int(t['events']),
      firstEvent: _time(t['first_event']),
      kyno: _int(t['kyno']),
      aiRequests: _int(t['ai_requests']),
      achievements: _int(t['achievements']),
      sharedFoods: _int(t['shared_foods']),
      series: [for (final d in _list(j['series'])) DayPoint.fromJson(d)],
      versions: [
        for (final v in _list(j['versions']))
          SeenOn(label: '${v['version'] ?? ''}', firstAt: _time(v['first_at']), lastAt: _time(v['last_at'])),
      ],
      devices: [
        for (final v in _list(j['platforms'])) SeenOn(label: '${v['platform'] ?? ''}', lastAt: _time(v['last_at'])),
      ],
      errors: [
        for (final e in _list(j['errors']))
          UserError(
            at: _time(e['created_at']) ?? DateTime(2000),
            type: '${e['type'] ?? 'error'}',
            message: '${e['message'] ?? ''}',
            version: e['app_version'] as String?,
          ),
      ],
      timeline: [for (final e in _list(j['timeline'])) AppEvent.fromJson(e)],
    );
  }

  final String email, name;
  final int? age;
  final String? goal;
  final DateTime? signedUp, lastSignIn, firstEvent;
  final List<String> providers;
  final bool? shareFoods;
  final bool chatgpt;
  final int daysLogged, workouts, events, kyno, aiRequests, achievements, sharedFoods;
  final List<DayPoint> series;
  final List<SeenOn> versions, devices;
  final List<UserError> errors;

  /// Newest first.
  final List<AppEvent> timeline;
}

// ── Event wording ───────────────────────────────────────────────────────────

String _kcalBucket(Object? b) {
  final s = '${b ?? ''}';
  final m = RegExp(r'^(\d+)_(\d+)$').firstMatch(s);
  if (m != null) return '${m[1]} to ${m[2]} kcal';
  if (RegExp(r'^\d+_plus$').hasMatch(s)) return '${s.split('_').first}+ kcal';
  if (RegExp(r'^under_\d+$').hasMatch(s)) return 'under ${s.split('_').last} kcal';
  return '';
}

String _join(List<String?> parts) => [for (final p in parts) if (p != null && p.isNotEmpty) p].join(' · ');

/// A plain-language line for one analytics event: what the person did, and
/// the small details the event carries (never free text; events have none).
({String title, String? detail}) describeEvent(String name, Map<String, dynamic> props) {
  String? n(String k) => props[k] == null ? null : '${props[k]}';
  final title = switch (name) {
    'app_open' => 'Opened the app',
    'screen_view' => 'Went to ${Usage.tabLabel(n('tab') ?? 'a tab')}',
    'sign_in' => 'Signed in',
    'sign_out' => 'Signed out',
    'onboarding_step' => 'Setup step ${n('step') ?? ''}'.trim(),
    'onboarding_done' => 'Finished setup',
    'meal_logged' => 'Logged a meal',
    'meal_edited' => 'Edited a meal',
    'workout_started' => 'Started a workout',
    'workout_finished' => 'Finished a workout',
    'kyno_message_sent' => props['has_photo'] == true ? 'Asked Kyno with a photo' : 'Asked Kyno',
    'kyno_reply_reported' => 'Reported a Kyno reply',
    'barcode_scanned' => props['found'] == true ? 'Scanned a barcode' : "Scanned a barcode we didn't know",
    'share_opened' => 'Opened the share cards',
    'share_exported' => 'Shared a workout card',
    'widget_pinned' => 'Added a home screen widget',
    'health_connected' => 'Connected Health Connect',
    'targets_changed' => 'Changed their targets',
    'feedback_sent' => 'Sent feedback',
    'update_prompt_shown' => 'Saw the update prompt',
    'update_clicked' => 'Tapped update',
    'account_deleted' => 'Deleted their account',
    _ => name.replaceAll('_', ' '),
  };
  final detail = switch (name) {
    'app_open' => n('cold_start_ms') == null ? null : 'started in ${n('cold_start_ms')} ms',
    'sign_in' => n('method') == null ? null : Audience.signInLabel(n('method')!),
    'meal_logged' => _join([n('method') == null ? null : Usage.methodLabel(n('method')!), _kcalBucket(props['kcal_bucket'])]),
    'meal_edited' => _kcalBucket(props['kcal_bucket']),
    'workout_started' => n('exercises') == null ? null : '${n('exercises')} exercises',
    'workout_finished' => _join([
        n('sets') == null ? null : '${n('sets')} sets',
        n('duration_min') == null ? null : '${n('duration_min')} min',
        (props['prs'] is num && (props['prs'] as num) > 0) ? '${n('prs')} PRs' : null,
      ]),
    'widget_pinned' => n('size'),
    'targets_changed' => n('field'),
    'update_prompt_shown' || 'update_clicked' => n('version_code') == null ? null : 'build ${n('version_code')}',
    _ => null,
  };
  return (title: title, detail: (detail == null || detail.isEmpty) ? null : detail);
}

// ── Source ──────────────────────────────────────────────────────────────────

/// Where the screen gets its numbers. Tests pass a fake.
abstract class AdminAnalyticsSource {
  Future<Dashboard> dashboard(int days);
  Future<List<AdminUser>> users(int days);

  /// Null when the account no longer exists.
  Future<UserDetail?> userDetail(String userId, int days);
}

class SupabaseAdminAnalytics implements AdminAnalyticsSource {
  const SupabaseAdminAnalytics();

  static const _timeout = Duration(seconds: 20);
  SupabaseClient get _db => Supabase.instance.client;

  @override
  Future<Dashboard> dashboard(int days) async {
    final r = await _db.rpc('analytics_dashboard', params: {'days': days}).timeout(_timeout);
    return Dashboard.fromJson(_map(r));
  }

  @override
  Future<List<AdminUser>> users(int days) async {
    final r = await _db.rpc('analytics_users', params: {'days': days}).timeout(_timeout);
    return [for (final u in _list(r)) AdminUser.fromJson(u)];
  }

  @override
  Future<UserDetail?> userDetail(String userId, int days) async {
    final r = await _db.rpc('analytics_user_detail', params: {'uid': userId, 'days': days}).timeout(_timeout);
    return r is Map ? UserDetail.fromJson(Map<String, dynamic>.from(r)) : null;
  }
}
