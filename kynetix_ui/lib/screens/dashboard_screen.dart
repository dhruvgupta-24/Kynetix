import 'package:flutter/foundation.dart' show listEquals, ValueListenable;
import 'package:flutter/material.dart';
import 'dart:async' show Timer;
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'app_shell.dart';
import '../ui/k_meal_mark.dart';
import '../config/app_theme.dart';
import '../ui/k_toast.dart';
import 'barcode_scanner_screen.dart';
import '../screens/onboarding_screen.dart';
import '../screens/day_detail_screen.dart';
import '../models/day_log.dart';
import '../models/carry_forward_record.dart';
import '../models/day_status.dart' show DayMark, DayMarks;
import '../services/health_service.dart';
import '../services/nutrition_target_engine.dart';
import '../services/persistence_service.dart';
import '../widgets/body_log_widgets.dart';
import '../widgets/fasting_card.dart';
import '../widgets/fast_dial.dart';
import '../widgets/log_meal_tiles.dart';
import '../widgets/muscle_crop.dart';
import '../widgets/muscle_regions.dart';
import '../services/fasting_service.dart';
import '../widgets/nutrients_summary_card.dart';
import '../services/body_metrics_service.dart';
import '../models/quick_add_item.dart';
import '../services/quick_add_service.dart';
import '../services/meal_repeat_service.dart';
import '../services/profile_service.dart';
import '../services/widget_service.dart';
import '../services/workout_service.dart';
import '../services/user_session_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/insights_report_service.dart';
import '../services/nutrition_momentum.dart';
import '../widgets/nutrition_momentum_widgets.dart';
import '../models/insights_models.dart';
import 'insights_screen.dart';
import 'workout_screen.dart';
import 'add_meal_screen.dart';
import 'meal_camera_screen.dart';
import '../ui/k_rolling.dart';
import '../ui/k_segmented.dart';
import '../ui/k_text_morph.dart';
import '../services/day_fuel.dart';
// The display totals moved to day_fuel.dart; screens that import this one
// keep reaching them here.
export '../services/day_fuel.dart' show displayKcal, displayProtein;
import '../widgets/k_equal_height_row.dart';

// ─── Screen ───────────────────────────────────────────────────────────────────
//
// Nutrition tab root. Lives inside AppShell, which paints the aurora (KTone.fuel)
// and floats a glass dock over the bottom of the body, so:
//   • the Scaffold is transparent,
//   • scroll content ends with dock clearance,
//   • the "Add Meal" button is lifted above the dock using the body's bottom
//     padding (AppShell's Scaffold adds the dock height to it via extendBody).
//
// Motion budget: one staggered entrance on first mount; the memorable moment is
// the concentric fuel rings (calories ember→saffron outside, protein jade
// inside) with counting numbers. Everything else is calm.

const _kMonthShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.initialDate});

  /// The day selected when the screen first shows (today when null).
  @visibleForTesting
  final DateTime? initialDate;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> with WidgetsBindingObserver {
  late DateTime _selectedDate = widget.initialDate ?? DateTime.now();
  late DateTime _focusedMonth = _selectedDate;

  /// Calendar starts as a compact week strip; expands to the full month grid.
  bool _calendarExpanded = false;

  /// Week shown by the collapsed strip after arrow navigation (null = derive
  /// from the selected date / today).
  DateTime? _weekAnchor;

  static final DateTime _baseMonth = DateTime(2024, 1, 1);
  late final PageController _calendarPageController;

  /// Collapsed strip: one page per week, swiped like the month grid.
  late final PageController _weekPageController;

  // ── Compact top bar ─────────────────────────────────────────────────────────
  // Once the greeting has scrolled away, a slim bar with the day and its rings
  // settles in under the status bar. [_compact] runs 0 (hidden) to 1 (shown)
  // with the scroll offset; only the bar listens, so scrolling never rebuilds
  // the page.
  final ScrollController _scroll = ScrollController();
  final ValueNotifier<double> _compact = ValueNotifier<double>(0);
  final GlobalKey _headerKey = GlobalKey();

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final h = _headerKey.currentContext?.size?.height ?? 80.0;
    // Starts as the greeting's last line slips under the top, done 24 px on.
    final v = ((_scroll.offset - (h - 20)) / 24).clamp(0.0, 1.0);
    // Two decimals is finer than the eye can tell, and keeps sub-pixel
    // scroll jitter from rebuilding the bar.
    _compact.value = (v * 100).roundToDouble() / 100;
  }

  void _scrollToTop() {
    AppShell.scrollControllerToTop(context, _scroll);
  }

  void _onTabReselected() {
    if (AppShell.tabReselected.value == 0 && mounted) {
      _scrollToTop();
    }
  }

  int _monthIndex(DateTime date) {
    return (date.year - _baseMonth.year) * 12 + date.month - _baseMonth.month;
  }

  DateTime _monthFromIndex(int index) {
    return DateTime(_baseMonth.year, _baseMonth.month + index, 1);
  }

  // ── Health Connect state ────────────────────────────────────────────────────
  HealthSyncResult?    _syncResult;
  List<WeightReading>? _weightHistory;  // 90-day weight from Health Connect
  bool _syncing     = false;
  bool _hcAvailable = false;

  /// Compact weight summary derived from latest Health Connect data.
  /// Null when no weight readings are available.
  WeightContext? get _weightContext {
    final all = _allWeights;
    return all.isNotEmpty ? WeightContext.fromHistory(all, goal: currentUserProfile?.goal) : null;
  }

  /// Health Connect weigh-ins plus the ones logged in Kynetix.
  List<WeightReading> get _allWeights => BodyMetricsService.instance.mergedReadings(_weightHistory);

  int _bodyTick = 0;
  void _onBodyChange() {
    if (mounted) setState(() => _bodyTick++);
  }

  /// A food suggested by the Nutrients screen: open the meal box with it.
  void _logFoodText(String text) {
    Navigator.of(context).push(
      kRiseRoute<dynamic>(
        builder: (_) => AddMealScreen(
          section: DayDetailScreen.getSectionForTimeAndDate(DateTime.now(), _selectedDate),
          date: _selectedDate,
          initialText: text,
        ),
      ),
    );
  }

  Future<void> _logWeight() async {
    final t = BodyMetricsService.instance.trend(external: _weightHistory ?? const []);
    final start = BodyMetricsService.instance.weightFor(_selectedDate) ??
        t.latest?.scaleKg ??
        currentUserProfile?.weight ??
        70.0;
    final saved = await showWeightLogSheet(
      context,
      date: _selectedDate,
      startKg: start,
      trendKg: t.latest?.trendKg,
      weeklyRateKg: t.weeklyRateKg,
    );
    if (saved == null || !mounted) return;
    WidgetService.updateWidgetData().ignore();
    final p = currentUserProfile;
    final trendKg = BodyMetricsService.instance.trend(external: _weightHistory ?? const []).latest?.trendKg ?? saved;
    // Targets run on the profile weight: offer to move it once the trend has
    // drifted a full kilo away, never silently.
    if (p != null && (trendKg - p.weight).abs() >= 1.0) {
      showKToast(
        context,
        'Your targets use ${p.weight.toStringAsFixed(1)} kg. Trend is ${trendKg.toStringAsFixed(1)} kg.',
        duration: const Duration(seconds: 8),
        actionLabel: 'Update',
        onAction: () async {
          final updated = p.copyWith(weight: (trendKg * 10).round() / 10);
          ProfileService.instance.currentUserProfile = updated;
          await ProfileService.instance.save(updated);
          await NutritionTargetEngine.instance.refreshTargetForDate(DateTime.now(), force: true);
          if (mounted) setState(() => _epoch++);
        },
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _calendarPageController = PageController(initialPage: _monthIndex(_focusedMonth));
    _weekPageController = PageController(initialPage: _weekIndex(_weekStartOf(_stripAnchor())));
    _scroll.addListener(_onScroll);
    // "Add meal" lives in the shell's dock, beside the nav pill.
    // Registered after the first frame: the dock rebuilds from this notifier,
    // and notifying mid-build is not allowed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppShell.addMealAction.value = _showAddMealOptionsSheet;
    });
    WorkoutService.instance.addListener(_onWorkoutServiceChange);
    // Settings now live on the Profile tab: pick up any change there when
    // Nutrition comes back into view.
    AppShell.currentTab.addListener(_onTabChange);
    AppShell.tabReselected.addListener(_onTabReselected);
    PersistenceService.dayLogNotifier.addListener(_onDayLogChange);
    BodyMetricsService.instance.changes.addListener(_onBodyChange);
    // The profile is saved again right after a cloud sync, which can swap in
    // today's log (and its stored target) without ringing the log bell.
    ProfileService.instance.profile.addListener(_onProfileChange);
    WidgetsBinding.instance.addObserver(this);
    // Show a loading indicator if user already connected
    if (currentUserProfile?.healthSyncEnabled == true) {
      _syncing = true;
    }
    _initHealth();

    // Check for calorie carry-forward adjustments on next day's launch
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkCalorieCarryForward();
    });
  }

  @override
  void dispose() {
    if (AppShell.addMealAction.value == _showAddMealOptionsSheet) {
      AppShell.addMealAction.value = null;
    }
    AppShell.currentTab.removeListener(_onTabChange);
    AppShell.tabReselected.removeListener(_onTabReselected);
    WorkoutService.instance.removeListener(_onWorkoutServiceChange);
    PersistenceService.dayLogNotifier.removeListener(_onDayLogChange);
    BodyMetricsService.instance.changes.removeListener(_onBodyChange);
    ProfileService.instance.profile.removeListener(_onProfileChange);
    WidgetsBinding.instance.removeObserver(this);
    _centreNoteTimer?.cancel();
    _calendarPageController.dispose();
    _weekPageController.dispose();
    _scroll.dispose();
    _compact.dispose();
    super.dispose();
  }

  // Each listener bumps its own tick; only the sections that read that source
  // are rebuilt (see _section below).
  void _onWorkoutServiceChange() {
    if (mounted) {
      setState(() => _workoutTick++);
    }
  }

  void _onDayLogChange() {
    if (mounted) {
      setState(() => _logTick++);
    }
  }

  // A plain rebuild: each section compares its inputs (the profile, the
  // selected day's log and stored target, the last cloud sync) and only the
  // ones that changed are rebuilt.
  void _onProfileChange() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the background: pick up a new calendar day or a sync that
    // wrote while the app was away.
    if (state == AppLifecycleState.resumed && mounted) setState(() {});
  }

  Future<void> _checkCalorieCarryForward() async {
    final profile = currentUserProfile;
    if (profile == null || !profile.carryForwardEnabled) return;

    final today = DateTime.now();
    final todayKey = dateKey(today);
    final yesterday = today.subtract(const Duration(days: 1));
    final yesterdayKey = dateKey(yesterday);

    // Carry-forward state is per user; keys are fixed to the user who opened
    // this check, so a later account switch cannot redirect them.
    final cfUserId = UserSessionCoordinator.instance.currentUserId;
    final resolvedKey = UserSessionCoordinator.carryForwardWriteKey(
        UserSessionCoordinator.kCarryForwardResolved, cfUserId);
    final historyKey = UserSessionCoordinator.carryForwardWriteKey(
        UserSessionCoordinator.kCarryForwardHistory, cfUserId);
    final prefs = await SharedPreferences.getInstance();
    final resolvedListRaw = UserSessionCoordinator.readCarryForwardList(
            prefs, UserSessionCoordinator.kCarryForwardResolved, cfUserId) ??
        [];
    if (resolvedListRaw.contains(yesterdayKey)) {
      debugPrint('[CarryForward] Yesterday $yesterdayKey already resolved');
      return;
    }

    final yesterdayLog = logFor(yesterday);
    final yesterdayConsumed = yesterdayLog.totalCaloriesMid;
    if (yesterdayConsumed == 0) {
      debugPrint('[CarryForward] Yesterday had 0 logged calories, skipping');
      return;
    }

    // The target the user actually saw yesterday (frozen when it was saved,
    // with that day's own profile and training plan), so the balance is
    // against a real number.
    final targetDay = NutritionTargetEngine().effectiveTargetForDate(
      yesterday,
      profile: profile.profileActiveOn(yesterday) ?? profile,
      health: _syncResult,
      log: yesterdayLog,
    );

    final yesterdayTarget = targetDay.calories;
    final diff = yesterdayConsumed - yesterdayTarget;
    final absDiff = diff.abs();

    final threshold = profile.carryForwardThreshold;
    if (absDiff < threshold) {
      debugPrint('[CarryForward] Deviation $absDiff < threshold $threshold, skipping');
      return;
    }

    // adjustment amount = -diff, capped at ±300
    final rawAdjustment = -diff;
    final adjustmentAmount = rawAdjustment.clamp(-300.0, 300.0);

    if (!mounted) return;

    final directionWord = diff > 0 ? 'above' : 'below';
    final absDiffInt = absDiff.round();
    final adjWord = adjustmentAmount > 0 ? 'increase' : 'decrease';
    final absAdjInt = adjustmentAmount.abs().round();

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: KColor.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: KRadius.xl,
            side: BorderSide(color: KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border),
          ),
          title: Row(
            children: [
              Icon(Icons.cached_rounded, color: KColor.ember),
              const SizedBox(width: KSpacing.sm),
              Expanded(
                child: Text('Balance out yesterday?', style: KText.h2),
              ),
            ],
          ),
          content: Text(
            'Yesterday landed $absDiffInt kcal $directionWord your target. No stress.\n\n'
            'Want to $adjWord today\'s target by $absAdjInt kcal to even it out? '
            'Still logging yesterday? Pick Not now and even it out later from Today\'s fuel.',
            style: KText.body.copyWith(color: KColor.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                resolvedListRaw.add(yesterdayKey);
                await prefs.setStringList(resolvedKey, resolvedListRaw);

                final historyRaw = UserSessionCoordinator.readCarryForwardList(
                        prefs, UserSessionCoordinator.kCarryForwardHistory, cfUserId) ??
                    [];
                final record = CarryForwardRecord(
                  date: todayKey,
                  yesterdayDate: yesterdayKey,
                  yesterdayTarget: yesterdayTarget,
                  yesterdayConsumed: yesterdayConsumed,
                  difference: diff,
                  adjustmentAmount: adjustmentAmount,
                  accepted: false,
                );
                historyRaw.add(jsonEncode(record.toJson()));
                await prefs.setStringList(historyKey, historyRaw);

                // Save inside today's gymDay so it syncs to cloud
                final todayLog = logFor(today);
                const defaultGymDay = GymDay.unpicked();
                todayLog.gymDay = (todayLog.gymDay ?? defaultGymDay).withCarryForwardRecord(record);
                await PersistenceService.saveDay(today);
              },
              style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
              child: Text(
                'Not now',
                style: KText.bodyMedium.copyWith(color: KColor.textSecondary),
              ),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(ctx);
                resolvedListRaw.add(yesterdayKey);
                await prefs.setStringList(resolvedKey, resolvedListRaw);

                final historyRaw = UserSessionCoordinator.readCarryForwardList(
                        prefs, UserSessionCoordinator.kCarryForwardHistory, cfUserId) ??
                    [];
                final record = CarryForwardRecord(
                  date: todayKey,
                  yesterdayDate: yesterdayKey,
                  yesterdayTarget: yesterdayTarget,
                  yesterdayConsumed: yesterdayConsumed,
                  difference: diff,
                  adjustmentAmount: adjustmentAmount,
                  accepted: true,
                );
                historyRaw.add(jsonEncode(record.toJson()));
                await prefs.setStringList(historyKey, historyRaw);

                final todayLog = logFor(today);
                todayLog.carryForwardAdjustment = adjustmentAmount;
                const defaultGymDay = GymDay.unpicked();
                todayLog.gymDay = (todayLog.gymDay ?? defaultGymDay).withCarryForwardRecord(record);
                await PersistenceService.saveDay(today);
                // Today's target is usually frozen already; recompute it so the
                // accepted adjustment actually applies (a manual override wins).
                await NutritionTargetEngine.instance.refreshTargetForDate(today);

                _refresh();
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: KColor.ink,
                foregroundColor: KColor.onInk,
                elevation: 0,
                minimumSize: const Size(64, 48),
                shape: const StadiumBorder(),
              ),
              child: Text(
                'Adjust today',
                style: KText.bodyMedium.copyWith(
                  color: KColor.onInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _initHealth() async {
    final available = await HealthService().isAvailable();
    if (!mounted) return;
    setState(() => _hcAvailable = available);

    if (available && (currentUserProfile?.healthSyncEnabled == true)) {
      _doSyncInternal(); // auto-refresh on every launch
    } else {
      if (mounted) setState(() => _syncing = false);
    }
  }


  // Called from UI "Connect" button — guarded against double-tap.
  Future<void> _doSync() async {
    if (_syncing) return;
    _doSyncInternal(userAsked: true);
  }

  // Internal sync — always runs regardless of the busy flag.
  // Sets _syncing=true itself so the UI shows a spinner.
  /// [userAsked]: the person tapped Connect, so a refusal or failure is told
  /// to them (the silent refresh at launch only logs it).
  Future<void> _doSyncInternal({bool userAsked = false}) async {
    if (!mounted) return;
    setState(() => _syncing = true);

    // Only ask for permission if user hasn't previously connected.
    // When healthSyncEnabled=true the user already granted access once;
    // calling hasPermission() on Android can unreliably return false and
    // trigger the permission dialog on every launch — avoid that.
    final alreadyConnected = currentUserProfile?.healthSyncEnabled == true;
    if (!alreadyConnected) {
      final hasPerm = await HealthService().hasPermission();
      if (!hasPerm) {
        final granted = await HealthService().requestPermission();
        if (!granted) {
          if (mounted) {
            setState(() => _syncing = false);
            if (userAsked) {
              showKToast(context, 'Health Connect access was not given. Allow steps and weight for Kynetix in Health Connect, then try again.',
                  kind: KToastKind.error, actionLabel: 'Try again', onAction: _doSync);
            }
          }
          return;
        }
      }
      final hasSleep = await HealthService().hasSleepPermission();
      if (!hasSleep) {
        await HealthService().requestSleepPermission();
      }
      final hasHrv = await HealthService().hasHrvPermission();
      if (!hasHrv) {
        await HealthService().requestHrvPermission();
      }
    }

    // Run step sync, weight sync, and sleep/HRV sync concurrently.
    // Weight, Sleep, and HRV permissions are separate: a denial does not block other results.
    // The profile this sync was started for. If the user signs out (or
    // switches account) while the platform calls are in flight, the results
    // are dropped instead of being written into whoever is signed in now.
    final syncUserId = UserSessionCoordinator.instance.currentUserId;
    final List<Object?> results;
    try {
      results = await Future.wait<Object?>([
        HealthService().sync(),
        HealthService().syncWeight(),
        HealthService().syncSleepAndHrv(),
      ]).timeout(const Duration(seconds: 45));
    } catch (e) {
      debugPrint('[Dashboard] Health sync failed: $e');
      if (mounted) {
        setState(() => _syncing = false);
        if (userAsked) {
          showKToast(context, "Couldn't read Health Connect just now.",
              kind: KToastKind.error, actionLabel: 'Try again', onAction: _doSync);
        }
      }
      return;
    }

    if (!mounted) return;

    final result        = results[0] as HealthSyncResult;
    final weightHistory = results[1] as List<WeightReading>;
    final sleepHrvData   = results[2] as Map<String, double?>;

    // Update WorkoutService with synced Sleep and HRV data
    await WorkoutService.instance.updateSleepAndHrv(
      sleepHours: sleepHrvData['sleep_hours'],
      hrvRmssd: sleepHrvData['hrv_rmssd'],
      hrvBaseline: sleepHrvData['hrv_baseline'],
    );

    // Signed out (or switched account) mid-sync: nothing to update.
    final profileNow = currentUserProfile;
    if (!mounted ||
        profileNow == null ||
        UserSessionCoordinator.instance.currentUserId != syncUserId) {
      if (mounted) setState(() => _syncing = false);
      return;
    }

    final avgSteps = result.effectiveAverageSteps;
    if (!result.hasError && result.hasData && avgSteps != null) {
      currentUserProfile = profileNow.copyWithHealth(
        averageDailySteps: avgSteps.toInt(),
        lastHealthSyncAt:  result.syncedAt,
      );
      ProfileService.instance.save(currentUserProfile!).ignore();
    }

    setState(() {
      _syncResult    = result;
      _weightHistory = weightHistory.isNotEmpty ? weightHistory : _weightHistory;
      _syncing       = false;
    });
    // New step average: today's frozen target follows it (past days keep
    // theirs). The refresh saves and refreshes the widget when it changes.
    if (result.hasData && !result.hasError) {
      NutritionTargetEngine.instance.refreshTargetForDate(DateTime.now()).ignore();
    }
    WidgetService.updateWidgetData().ignore();
  }

  // The profile can be cleared (sign-out, account deletion) while this screen
  // is still mounted for a frame or two; a neutral stand-in keeps the build
  // from throwing until the shell swaps the screen out.
  UserProfile get _profile => currentUserProfile ?? kFallbackUserProfile;

  // ── Engine-based target ───────────────────────────────────────────────────
  //
  // Single _effectiveDayTarget mirrors DayDetailScreen._dayTarget exactly.
  // Priority order:
  //   1. Actual logged WorkoutSession (highest truth — real volume/sets → load bonus)
  //   2. log.gymDay (user manually toggled / type-selected)
  //   3. WorkoutService split config for this date (auto-prefill)
  //   4. Rest day fallback
  //
  // Calling dayTarget() ONCE ensures dashboard and DayDetail always match,
  // including the ±200 kcal workout load bonus.

  // Both engine calls are fairly heavy and every section asks for them, so
  // they are memoised for the duration of one build (reset at the top of
  // build()). Outside build they are recomputed on demand.
  WeeklyTargetPlan? _planMemo;
  DayTarget? _targetMemo;
  bool _targetMemoValid = false;
  bool _inBuild = false;

  /// Streak and this week's challenges, once per build.
  NutritionMomentum? _momentumMemo;
  NutritionMomentum get _momentum {
    NutritionMomentum compute() => NutritionMomentum.compute(
          logs: dayLogStore,
          profile: _profile,
          now: DateTime.now(),
          fiberTargetG: _weeklyPlan.fiberTargetG,
        );
    if (_inBuild) return _momentumMemo ??= compute();
    return compute();
  }

  /// A finished challenge gets its moment once: checked after a build that
  /// may have finished one, and played only once the dashboard is in view
  /// (a meal logged in the editor finishes it while the editor is on top).
  String _celebrationCheckedFor = '';
  NutritionMomentum? _pendingCelebration;
  void _maybeCelebrate(NutritionMomentum m) {
    final key = m.challenges.map((c) => '${c.id}:${c.done}').join('|');
    if (key == _celebrationCheckedFor) return;
    _celebrationCheckedFor = key;
    if (m.doneCount == 0) return;
    _pendingCelebration = m;
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushCelebration());
  }

  Future<void> _flushCelebration() async {
    final m = _pendingCelebration;
    if (m == null || !_onScreen) return;
    _pendingCelebration = null;
    final toaster = KToaster.of(context);
    final fresh = await ChallengeCelebrations.instance.takeNewlyDone(m.challenges);
    if (fresh.isEmpty || !mounted) return;
    KHaptics.milestone();
    final all = m.doneCount == m.challenges.length;
    toaster.show(
      all
          ? 'All three done this week. That is how habits get built.'
          : 'Challenge done: ${fresh.first.title.toLowerCase()}.',
      kind: KToastKind.success,
    );
  }

  /// Whether this route is on top (no editor, day screen or sheet over it).
  bool _routeCurrent = true;

  /// The dashboard is what the user is looking at: its route is on top and
  /// Nutrition is the open tab.
  bool get _onScreen => mounted && _routeCurrent && AppShell.currentTab.value == 0;

  /// Moments that waited for the dashboard to come back into view.
  void _onBackOnScreen() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _flushCelebration();
      _checkTodayMoments();
    });
  }

  // ── Targets met ─────────────────────────────────────────────────────────
  //
  // Moment declaration: targets met
  //   trigger: once a day, the log that first meets both targets (protein
  //            hit, calories within 88 to 108% of the day's target), seen
  //            while the dashboard is in view
  //   change:  the line under the ring's number morphs to "Targets met" for
  //            ~2.4 s and back; today's calendar cell's brass wash fades in
  //   duration role: KTextMorph's letters, the wash on standard
  //   haptic:  KHaptics.success, once, on that log
  //   reduced motion: the words and the wash just change; the haptic stays
  //
  // Kept static so a remounted dashboard neither repeats nor invents it.
  static String _metDay = '';
  static bool _metSeen = false;
  static String _metCelebrated = '';

  /// Today's brass wash as last shown in view: a day completed while the
  /// editor was on top fades its wash in once the dashboard is back. Null
  /// until the first look.
  bool? _todayWashShown;
  String? _centreNote;
  Timer? _centreNoteTimer;
  int _momentsCheckedTick = -1;

  void _checkTodayMoments() {
    if (!_onScreen) return;
    final now = DateTime.now();
    final todayKey = dateKey(now);
    var changed = false;

    final completed = _DayMarks(_weeklyPlan.avgDailyCalories).of(todayKey) == _DayMark.completed;
    if (_todayWashShown != completed) {
      _todayWashShown = completed;
      changed = true;
    }

    final log = logFor(now);
    final target = NutritionTargetEngine().effectiveTargetForDate(now, profile: _profile, health: _syncResult);
    final tCal = target.calories.round();
    final tPro = target.protein.round();
    final cal = displayKcal(log);
    final pro = displayProtein(log);
    final met = tCal > 0 && tPro > 0 && pro >= tPro && cal >= tCal * 0.88 && cal <= tCal * 1.08;
    if (_metDay != todayKey) {
      // The first look today only records where the day stands.
      _metDay = todayKey;
    } else if (met && !_metSeen && _metCelebrated != todayKey && dateKey(_selectedDate) == todayKey) {
      _metCelebrated = todayKey;
      KHaptics.success();
      _centreNote = 'Targets met';
      _centreNoteTimer?.cancel();
      _centreNoteTimer = Timer(const Duration(milliseconds: 2400), () {
        if (mounted) setState(() => _centreNote = null);
      });
      changed = true;
    }
    _metSeen = met;
    if (changed && mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Depends on the route's isCurrent only, so this runs again when a
    // pushed screen or a sheet on top goes away.
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (current == _routeCurrent) return;
    _routeCurrent = current;
    if (current) _onBackOnScreen();
  }

  /// The badge closest to earned among the nutrition ones.
  AchievementProgress? get _nextNutritionBadge {
    const ids = {
      'logged_7_days', 'logged_30_days', 'logged_100_days',
      'protein_target_3_row', 'protein_target_7_row',
    };
    for (final p in InsightsReportService.instance.progress) {
      if (ids.contains(p.id) && p.current < p.target) return p;
    }
    return null;
  }

  WeeklyTargetPlan get _weeklyPlan {
    if (_inBuild) {
      return _planMemo ??=
          NutritionTargetEngine().weeklyPlan(_profile, health: _syncResult);
    }
    return NutritionTargetEngine().weeklyPlan(_profile, health: _syncResult);
  }

  DayTarget? get _effectiveDayTarget {
    if (_inBuild && _targetMemoValid) return _targetMemo;
    final t = NutritionTargetEngine().effectiveTargetForDate(_selectedDate, profile: _profile, health: _syncResult);
    if (_inBuild) {
      _targetMemo = t;
      _targetMemoValid = true;
    }
    return t;
  }

  // Live reads from the global store
  DayLog get _selectedLog      => logFor(_selectedDate);
  int get _consumedCalories => displayKcal(_selectedLog);
  int get _consumedProtein  => displayProtein(_selectedLog);
  double get _targetCalories   => _effectiveDayTarget?.calories ?? _weeklyPlan.avgDailyCalories;
  double get _targetProtein    => _effectiveDayTarget?.protein  ?? _weeklyPlan.avgDailyProtein;
  double get _targetFiber      => (14.0 * _targetCalories / 1000).clamp(20.0, 60.0);

  void _prevMonth() {
    if (!_calendarExpanded) return _stepWeek(-1);
    _turnPage(_calendarPageController, -1);
  }

  void _nextMonth() {
    if (!_calendarExpanded) return _stepWeek(1);
    _turnPage(_calendarPageController, 1);
  }

  /// Arrow taps on the collapsed strip slide the week pager, and its
  /// onPageChanged does the rest, so arrows and swipes behave the same.
  void _stepWeek(int dir) {
    if (!_weekPageController.hasClients) return _shiftWeek(dir * 7);
    _turnPage(_weekPageController, dir);
  }

  /// One page back or forward. With animations off KMotion.of gives zero,
  /// and Flutter's page animation can't take zero (a release build throws
  /// LateInitializationError from inside it), so that case jumps.
  void _turnPage(PageController controller, int dir) {
    if (!controller.hasClients) return;
    final d = KMotion.of(context, KMotion.standard);
    if (d == Duration.zero) {
      controller.jumpToPage((controller.page ?? controller.initialPage).round() + dir);
    } else if (dir < 0) {
      controller.previousPage(duration: d, curve: KMotion.emphasizedCurve);
    } else {
      controller.nextPage(duration: d, curve: KMotion.emphasizedCurve);
    }
  }

  // Weeks are counted from Monday 3 Jan 2000, in UTC days so DST never
  // shifts an index.
  static DateTime _weekStartOf(DateTime d) => DateTime(d.year, d.month, d.day - (d.weekday - 1));
  static int _weekIndex(DateTime weekStart) =>
      DateTime.utc(weekStart.year, weekStart.month, weekStart.day).difference(DateTime.utc(2000, 1, 3)).inDays ~/ 7;
  static DateTime _weekFromIndex(int i) => DateTime(2000, 1, 3 + i * 7);

  /// Keeps the week pager on the strip's week when something else moved it
  /// (picking a day, changing month while expanded). Never mid-swipe.
  void _syncWeekPager(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_weekPageController.hasClients) return;
      if (_weekPageController.position.isScrollingNotifier.value) return;
      if (_weekPageController.page?.round() != index) _weekPageController.jumpToPage(index);
    });
  }

  /// Collapsed strip: step one week at a time, keeping the month grid
  /// (offstage) in sync so expanding lands on the same month.
  void _shiftWeek(int days) {
    KHaptics.select();
    final a = _stripAnchor();
    final next = DateTime(a.year, a.month, a.day + days);
    setState(() {
      _weekAnchor = next;
      _focusedMonth = DateTime(next.year, next.month, 1);
    });
    final page = _monthIndex(next);
    if (_calendarPageController.hasClients &&
        _calendarPageController.page?.round() != page) {
      _calendarPageController.jumpToPage(page);
    }
  }

  void _toggleCalendar() {
    KHaptics.select();
    setState(() => _calendarExpanded = !_calendarExpanded);
  }

  void _selectDay(DateTime d) {
    KHaptics.select();
    setState(() {
      _selectedDate = d;
      _weekAnchor = null;
    });
    _openDay(d);
  }

  Future<void> _openDay(DateTime date) async {
    // No refresh on the way back: it rebuilt every section mid Hero flight.
    // Whatever the day screen changes rings the log bell (meals, targets,
    // the training pick), and sections rebuild from that.
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DayDetailScreen(
          date:          date,
          health:        _syncResult,
          weightContext: _weightContext,
          onDayChanged:  _adoptDay,
        ),
      ),
    );
  }

  /// The day screen settled on another day: select it here too, while the
  /// day screen still covers the dashboard, so the rings' Hero tags match
  /// and a back swipe flies them home to that day.
  void _adoptDay(DateTime d) {
    if (!mounted || DateUtils.isSameDay(d, _selectedDate)) return;
    setState(() {
      _selectedDate = d;
      _weekAnchor = null;
      _focusedMonth = DateTime(d.year, d.month, 1);
    });
    final page = _monthIndex(d);
    if (_calendarPageController.hasClients && _calendarPageController.page?.round() != page) {
      _calendarPageController.jumpToPage(page);
    }
  }

  /// Scan a packaged product and log it to the selected day.
  Future<void> _scanBarcode() async {
    final outcome = await openBarcodeFlow(context, date: _selectedDate);
    if (outcome?.entry != null) _refresh();
  }

  /// Snap the plate and log it to the selected day.
  Future<void> _snapMeal() async {
    await openMealPhotoFlow(context, date: _selectedDate, onChanged: _refresh);
  }

  /// Describe a meal to Kyno for the section that fits the time of day.
  Future<void> _describeMeal() async {
    final section = DayDetailScreen.getSectionForTimeAndDate(DateTime.now(), _selectedDate);
    final entry = await Navigator.of(context).push<dynamic>(
      kRiseRoute<dynamic>(
        builder: (_) => AddMealScreen(section: section, date: _selectedDate),
      ),
    );
    if (entry != null) _refresh();
  }

  /// One tap from the + sheet: logs it, closes the sheet, offers Undo.
  void _confirmLogged(String what, List<MealEntry> added) {
    _refresh();
    showKToast(
      context,
      what,
      kind: KToastKind.success,
      actionLabel: 'Undo',
      onAction: () async {
        await MealRepeatService.undo(_selectedDate, added);
        _refresh();
      },
    );
  }

  Future<void> _relogRecent(RecentFood food) async {
    KHaptics.commit();
    final section = DayDetailScreen.getSectionForTimeAndDate(DateTime.now(), _selectedDate);
    final added = await MealRepeatService.relog(_selectedDate, [food.entry], section: section);
    if (!mounted) return;
    _confirmLogged('Logged ${food.name}, ${thousands(food.kcal.round())} kcal', added);
  }

  Future<void> _logQuickAdd(QuickAddItem item) async {
    KHaptics.commit();
    final section = DayDetailScreen.getSectionForTimeAndDate(DateTime.now(), _selectedDate);
    final entry = await QuickAddService.instance.addMealToDay(
      date: _selectedDate,
      name: item.name,
      calories: item.calories,
      protein: item.protein,
      section: section,
    );
    if (!mounted) return;
    _confirmLogged('Logged ${item.name}, ${thousands(entry.calMid.round())} kcal', [entry]);
  }

  Future<void> _repeatYesterday(List<MealEntry> entries) async {
    KHaptics.commit();
    final added = await MealRepeatService.relog(_selectedDate, entries);
    if (!mounted) return;
    final kcal = added.fold<double>(0, (s, e) => s + e.calMid).round();
    _confirmLogged('Copied ${plural(added.length, 'item')} from yesterday, ${thousands(kcal)} kcal', added);
  }

  void _showAddMealOptionsSheet() {
    // Computed once per open: what you can log again in one tap.
    final quickAdds = QuickAddService.instance.customItems;
    final quickNames = {for (final q in quickAdds) q.name.trim().toLowerCase()};
    final recent = MealRepeatService.recentFoods(date: _selectedDate)
        .where((f) => !quickNames.contains(f.name.toLowerCase()))
        .toList();
    final yesterday = _selectedLog.isEmpty
        ? MealRepeatService.yesterday(_selectedDate)
        : const <MealEntry>[];
    final yesterdayKcal = yesterday.fold<double>(0, (s, e) => s + e.calMid).round();

    showKSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        void go(VoidCallback f) {
          Navigator.pop(ctx);
          f();
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: KSpacing.md),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const KSheetHeader('Log a meal'),
                if (quickAdds.isNotEmpty || recent.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xs, KSpacing.p, KSpacing.sm),
                    child: Text(
                      'Again, in one tap',
                      style: KText.caption.copyWith(color: KColor.textMuted, fontWeight: FontWeight.w600),
                    ),
                  ),
                  // A short row (your Quick Add items and a few recent
                  // foods), so it is built whole: each pill takes the height
                  // its words need, and long names wrap at any text size
                  // instead of being cut.
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final q in quickAdds)
                          _AgainPill(
                            title: q.name,
                            meta: '${thousands(q.calories.round())} kcal · ${q.protein.round()} g',
                            onTap: () => go(() => _logQuickAdd(q)),
                          ),
                        for (final f in recent)
                          _AgainPill(
                            title: f.name,
                            meta: '${thousands(f.kcal.round())} kcal · ${f.protein.round()} g',
                            onTap: () => go(() => _relogRecent(f)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: KSpacing.sm),
                ],
                const SizedBox(height: KSpacing.xs),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      LogMealTiles(
                        onSnap: () => go(_snapMeal),
                        onDescribe: () => go(_describeMeal),
                        onScan: () => go(_scanBarcode),
                      ),
                      if (yesterday.isNotEmpty) ...[
                        const SizedBox(height: KSpacing.sm),
                        KOptionRow(
                          icon: Icons.replay_rounded,
                          title: 'Repeat yesterday',
                          subtitle: '${plural(yesterday.length, 'item')}, ${thousands(yesterdayKcal)} kcal. Undo if you change your mind.',
                          onTap: () => go(() => _repeatYesterday(yesterday)),
                        ),
                      ],
                      const SizedBox(height: KSpacing.xs),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: KTextAction(
                          'Open the full day',
                          onTap: () => go(() => _openDay(_selectedDate)),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── Section memoisation ──────────────────────────────────────────────────
  //
  // The dashboard listens to both day logs and workout state. Instead of
  // rebuilding all nine sections (~650 widgets) on every tick, each section is
  // cached together with the inputs it reads; a section is rebuilt only when
  // one of those inputs changes. Explicit refreshes (returning from a pushed
  // screen, a sheet reporting an update) bump [_epoch], which invalidates
  // every section, so in-place log edits are always picked up.

  // ── Entrance ────────────────────────────────────────────────────────────
  //
  // One entrance, on first mount: every section rises 12 px and fades in,
  // 40 ms apart (capped at the sixth), on KMotion.standard with the strong
  // ease-out, so the page has settled ~480 ms in. The 720 ms ring sweep is
  // the one long motion. Picking a day pushes the day screen at once, so a
  // per-day replay could only ever play under that push; there is none.
  static const Duration _entranceStagger = Duration(milliseconds: 40);

  int _epoch = 0;
  int _logTick = 0;
  int _workoutTick = 0;
  final Map<int, (List<Object?>, Widget)> _sectionMemo = {};

  void _refresh() {
    if (!mounted) return;
    setState(() => _epoch++);
  }

  void _onTabChange() {
    if (AppShell.currentTab.value != 0) return;
    // A plain rebuild, not an epoch bump: only sections whose inputs changed
    // on another tab (profile, logs, the stored target) rebuild, so the tab's
    // fade-in no longer rebuilds ~650 widgets.
    if (mounted) setState(() {});
    _onBackOnScreen();
  }

  Widget _section(int slot, List<Object?> deps, Widget Function() build) {
    final prev = _sectionMemo[slot];
    if (prev != null && listEquals(prev.$1, deps)) return prev.$2;
    final widget = build();
    _sectionMemo[slot] = (deps, widget);
    return widget;
  }

  @override
  Widget build(BuildContext context) {
    _inBuild = true;
    _planMemo = null;
    _momentumMemo = null;
    _targetMemo = null;
    _targetMemoValid = false;
    try {
      return _buildBody(context);
    } finally {
      _inBuild = false;
    }
  }

  Widget _buildBody(BuildContext context) {
    // Logs changed since the last look: check today's moments once this
    // frame is out (they wait while another screen is on top).
    if (_momentsCheckedTick != _logTick) {
      _momentsCheckedTick = _logTick;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _checkTodayMoments();
      });
    }
    // Inside AppShell this includes the floating dock's height (extendBody).
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final scrollBottom =
        math.max(KSpacing.dockClearance, bottomInset + KSpacing.lg) + KSpacing.lg;



    // Inputs every section depends on: palette (colours are resolved into
    // widget fields), reduced motion (durations), explicit refreshes, the
    // calendar day (for "today"), and the selected day's log as stored:
    // a cloud sync swaps in the day's log object (stored target included)
    // and a save can freeze a target, neither ringing the log bell, so any
    // later rebuild (a profile save, a tab return, the app resuming) picks
    // them up.
    final selectedLog = _selectedLog;
    final common = [
      KColor.palette,
      KMotion.reduced(context),
      _epoch,
      dateKey(DateTime.now()),
      PersistenceService.lastDayLogsHydratedAt,
      selectedLog,
      selectedLog.targetCalories,
      selectedLog.targetProtein,
      selectedLog.gymDay?.targetCaloriesOverride,
      selectedLog.carryForwardAdjustment,
    ];
    final selectedKey = dateKey(_selectedDate);
    final hour = TimeOfDay.now().hour;

    // In screen order.
    final sections = <Widget>[
      _section(0, [...common, _logTick, selectedKey, _profile, hour < 12 ? 0 : hour < 17 ? 1 : 2],
          _buildHeader),
      _section(1, [
        ...common, _logTick, _focusedMonth, selectedKey, _calendarExpanded,
        _weekAnchor, _profile, _syncResult, _todayWashShown,
      ], _buildCalendar),
      _section(2, [...common, _logTick, _workoutTick, _bodyTick, selectedKey, _profile, _syncResult, _centreNote],
          _buildFuelHero),
      _section(12, [...common, _logTick, selectedKey, _profile, _syncResult, _carryTick],
          _buildCarryForwardCard),
      _section(13, [...common, _logTick, selectedKey], _buildMeals),
      _section(14, [...common, _logTick, _profile], _buildThisWeek),
      _section(3, [
        ...common, _logTick, _workoutTick, _bodyTick, selectedKey, _profile, _syncResult,
        _hcAvailable, _syncing, _weightHistory,
      ], _buildBento),
    ];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: [
          SafeArea(
            bottom: false,
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                // One orchestrated entrance on first mount. Keys keep each
                // section's element (and KReveal state) stable across rebuilds.
                for (var i = 0; i < sections.length; i++)
                  SliverToBoxAdapter(
                    key: ValueKey('dash-section-$i'),
                    child: KReveal(
                      index: i,
                      maxIndex: 5,
                      rise: 12,
                      duration: KMotion.standard,
                      stagger: _entranceStagger,
                      curve: KMotion.easeOut,
                      // The greeting is measured so the top bar knows when it
                      // has scrolled away.
                      child: i == 0 ? KeyedSubtree(key: _headerKey, child: sections[i]) : sections[i],
                    ),
                  ),
                SliverToBoxAdapter(child: SizedBox(height: scrollBottom)),
              ],
            ),
          ),
          Positioned(top: 0, left: 0, right: 0, child: _buildCompactBar(context)),
        ],
      ),
    );
  }

  /// The slim bar that stands in for the greeting once it has scrolled away:
  /// the day, its rings in miniature and what is left. Same numbers as the
  /// fuel card (the same getters). The content is built with the page; the
  /// scroll only moves its opacity and offset.
  Widget _buildCompactBar(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final reduced = KMotion.reduced(context);
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final d = _selectedDate;
    final day = '${weekdays[d.weekday - 1]} ${d.day} ${_kMonthShort[d.month - 1]}';
    // Integer maths on the printed numbers, as the fuel card does.
    final consumedCal = _consumedCalories;
    final tCal = _targetCalories.round();
    final tPro = _targetProtein.round();
    final hasCal = tCal > 0;
    final calOver = hasCal && consumedCal > tCal;
    final shown = hasCal ? (tCal - consumedCal).abs() : consumedCal;
    final unit = !hasCal ? 'kcal eaten' : (calOver ? 'kcal over' : 'kcal left');

    final content = Semantics(
      button: true,
      label: '$day, ${thousands(shown)} $unit. Back to top',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _scrollToTop,
        child: DecoratedBox(
          // Solid, so the page never reads through it, and a soft shade
          // under its edge: the content slides beneath a shelf.
          decoration: BoxDecoration(
            color: KColor.surface,
            border: Border(bottom: BorderSide(color: KColor.hairline, width: 0.5)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: KColor.isDark ? 0.55 : 0.07),
                blurRadius: 18,
                offset: const Offset(0, 6),
                spreadRadius: -6,
              ),
            ],
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(KSpacing.p, top, KSpacing.p, 0),
            // At least 48 tall; at large text sizes the bar grows and its
            // words wrap instead of fading out.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      day,
                      style: KText.h3.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                  // The fuel card's rings in miniature, already drawn.
                  KDabbaRings(
                    size: 22,
                    stroke: 3,
                    sweepIn: false,
                    rings: [
                      KRingSpec(hasCal ? consumedCal / tCal : 0.0, calOver ? KRingColors.over : KRingColors.calories),
                      KRingSpec(tPro > 0 ? _consumedProtein / tPro : 0.0, KRingColors.protein),
                    ],
                  ),
                  const SizedBox(width: KSpacing.sm),
                  KRollingNumber.int(
                    shown,
                    style: KText.numSmall.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: calOver ? KColor.ember : KColor.textPrimary,
                    ),
                  ),
                  Flexible(
                    child: Text(' $unit', style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return ValueListenableBuilder<double>(
      valueListenable: _compact,
      child: content,
      builder: (context, v, child) {
        // Hidden: nothing painted, nothing to tap, no semantics.
        if (v <= 0) return const SizedBox.shrink();
        final body = Opacity(opacity: v, child: IgnorePointer(ignoring: v < 0.5, child: child));
        // Reduced motion: the fade alone, no slide.
        if (reduced) return body;
        return Transform.translate(offset: Offset(0, -8 * (1 - v)), child: body);
      },
    );
  }

  // ── Header ──────────────────────────────────────────────────────────────────

  Widget _buildHeader() {
    final hour = TimeOfDay.now().hour;
    final greeting = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
    final first = _profile.name.trim().split(RegExp(r'\s+')).first;
    final isToday = dateKey(_selectedDate) == dateKey(DateTime.now());
    const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final dateLine = '${weekdays[_selectedDate.weekday - 1]}, ${_selectedDate.day} '
        '${_kMonthShort[_selectedDate.month - 1]}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xl, KSpacing.md, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The date and the streak share a line, so the greeting keeps
                // the full width.
                Row(
                  children: [
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: KMotion.of(context, KMotion.quick),
                        layoutBuilder: (current, previous) => Stack(
                          alignment: AlignmentDirectional.centerStart,
                          children: [...previous, ?current],
                        ),
                        child: Text(
                          isToday ? 'Today, $dateLine' : 'Looking back, $dateLine',
                          key: ValueKey(dateLine),
                          style: KText.caption.copyWith(fontSize: 13.5, color: KColor.textSecondary),
                        ),
                      ),
                    ),
                    const SizedBox(width: KSpacing.sm),
                    StreakChip(
                      streak: _momentum.streak,
                      // Opening a sheet is navigation: no haptic.
                      onTap: () => showStreakSheet(
                        context,
                        streak: _momentum.streak,
                        onLogMeal: AppShell.addMealAction.value,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Semantics(
                  header: true,
                  child: Text(
                    first.isEmpty ? greeting : '$greeting, $first',
                    style: KText.display.copyWith(fontSize: 28),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── This week ───────────────────────────────────────────────────────────────
  //
  // Three challenges sized from last week, and the next nutrition badge.

  Widget _buildThisWeek() {
    final m = _momentum;
    _maybeCelebrate(m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xl, KSpacing.p, 0),
      child: ThisWeekCard(
        momentum: m,
        nextBadge: _nextNutritionBadge,
        onOpenBadges: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const InsightsScreen()),
        ),
      ),
    );
  }

  // ── Calendar ─────────────────────────────────────────────────────────────────
  //
  // Collapsed: the week around the selected day (or today / the 1st of the
  // focused month). Expanded: the full swipeable month grid. Month navigation
  // works in both modes — the PageView stays mounted (Offstage) so its
  // controller and onPageChanged keep driving _focusedMonth.

  DateTime _stripAnchor() {
    if (_weekAnchor != null) return _weekAnchor!;
    final now = DateTime.now();
    bool inFocused(DateTime d) =>
        d.year == _focusedMonth.year && d.month == _focusedMonth.month;
    if (inFocused(_selectedDate)) return _selectedDate;
    if (inFocused(now)) return now;
    return DateTime(_focusedMonth.year, _focusedMonth.month, 1);
  }

  Widget _buildCalendar() {
    // Markers are resolved lazily for the days actually on screen (a week, or
    // one month page) instead of totalling every logged day in the store.
    final marks = _DayMarks(_weeklyPlan.avgDailyCalories);

    _syncWeekPager(_weekIndex(_weekStartOf(_stripAnchor())));

    // No card: the week sits on the page, set like a diary strip.
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.sm, KSpacing.md, KSpacing.sm, 0),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CalendarHeader(
              month: _focusedMonth,
              expanded: _calendarExpanded,
              onPrev: _prevMonth,
              onNext: _nextMonth,
              onToggle: _toggleCalendar,
            ),
            const SizedBox(height: KSpacing.xs),
            // One weekday row for both views, so it never moves.
            const _WeekdayRow(),
            const SizedBox(height: 6),
            // Expanding eases the height open; the month fades in at quick
            // and slides down from where the week strip was, so the picked
            // week stays put under the eye. Collapsing closes fast and the
            // strip fades back in.
            EaseSize(
              count: _calendarExpanded ? 1 : 0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Offstage(
                    offstage: !_calendarExpanded,
                    child: _CalendarUnfold(
                      open: _calendarExpanded,
                      lift: _CalendarGrid.rowHeight * _CalendarGrid.rowOf(_stripAnchor(), _focusedMonth),
                      child: SizedBox(
                        height: _CalendarGrid.rowHeight * 6,
                        child: PageView.builder(
                          controller: _calendarPageController,
                          onPageChanged: (index) {
                            if (!_calendarExpanded) return; // driven by _shiftWeek
                            kHapticSelect();
                            setState(() {
                              _focusedMonth = _monthFromIndex(index);
                              _weekAnchor = null;
                            });
                          },
                          itemBuilder: (context, index) {
                            // Collapsed: the pager only has to keep its
                            // position, so skip building ~40 hidden cells.
                            if (!_calendarExpanded) return const SizedBox.shrink();
                            final month = _monthFromIndex(index);
                            return _CalendarGrid(
                              focusedMonth: month,
                              selectedDate: _selectedDate,
                              marks:        marks,
                              holdTodayWash: _todayWashShown == false,
                              onSelect:     _selectDay,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  // Kept mounted like the month pager, so the controller
                  // never re-attaches on a stale week.
                  Offstage(
                    offstage: _calendarExpanded,
                    child: _CalendarUnfold(
                      open: !_calendarExpanded,
                      child: SizedBox(
                        height: 48,
                        child: PageView.builder(
                          controller: _weekPageController,
                          onPageChanged: (index) {
                            if (_calendarExpanded) return;
                            final delta = index - _weekIndex(_weekStartOf(_stripAnchor()));
                            if (delta != 0) _shiftWeek(delta * 7);
                          },
                          itemBuilder: (context, index) => _WeekStrip(
                            weekStart:    _weekFromIndex(index),
                            focusedMonth: _focusedMonth,
                            selectedDate: _selectedDate,
                            marks:        marks,
                            holdTodayWash: _todayWashShown == false,
                            onSelect:     _selectDay,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Weight permission request ──────────────────────────────────────────────────────

  // ── Workout State ─────────────────────────────────────────────────────────────

  /// [start]: open today's session (or resume the paused one) right away,
  /// instead of making you tap Start again on Train.
  void _goToTrainTab({bool start = false}) {
    AppShell.of(context)?.switchToTab(1);
    if (start) WorkoutScreen.startRequests.value++;
  }

  // ── Meals ───────────────────────────────────────────────────────────────────
  //
  // What was eaten, by meal: the line you typed, its kcal and protein. Tapping
  // anywhere opens the full day, where meals are edited.

  /// The day the meals card was last built for: a meal added to that same
  /// day fades its row in; a new day's rows just appear.
  String? _mealsShownFor;

  Widget _buildMeals() {
    final log = _selectedLog;
    final groups = [
      for (final s in MealSection.values)
        if (log.entriesFor(s).isNotEmpty) (s, log.entriesFor(s)),
    ];
    final day = dateKey(_selectedDate);
    final fadeNew = _mealsShownFor == day;
    _mealsShownFor = day;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xl, KSpacing.p, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: KSpacing.sm),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text('Meals', style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                ),
                KTextAction('Open day', onTap: () => _openDay(_selectedDate)),
              ],
            ),
          ),
          Pressable(
            // Nothing logged yet: the card is the way in, so it logs a meal.
            onTap: () {
              final log = AppShell.addMealAction.value;
              if (groups.isEmpty && log != null) {
                log();
              } else {
                _openDay(_selectedDate);
              }
            },
            scale: 0.98,
            borderRadius: KRadius.lg,
            semanticLabel: groups.isEmpty ? 'No meals logged. Log a meal' : 'Open the day to edit meals',
            child: KCard(
              padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
              // The card eases to its new height as meals come and go (the
              // rings above animate meanwhile), instead of jumping.
              child: EaseSize(
                count: groups.length,
                child: groups.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: KSpacing.lg),
                      child: Row(
                        children: [
                          // Kyno waits here, idly blinking, until the first meal.
                          KynoMark(alive: true, outlined: true, size: 28, color: KColor.textSecondary),
                          const SizedBox(width: KSpacing.md),
                          Expanded(
                            child: Text(
                              'Nothing logged yet. Your first meal sets the tone.',
                              style: KText.body.copyWith(color: KColor.textSecondary),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < groups.length; i++) ...[
                          if (i > 0) const KHairline(),
                          RowFadeIn(
                            key: ValueKey(groups[i].$1),
                            play: fadeNew,
                            child: _MealGroupRow(section: groups[i].$1, entries: groups[i].$2),
                          ),
                        ],
                      ],
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Bento ───────────────────────────────────────────────────────────────────
  //
  // The rest of the day at a glance: six tiles in two columns, each with one
  // number and one tap. The full cards (fasting timer, step sync, weight
  // chart, targets) open from their tile.

  Widget _buildBento() {
    final weights = _allWeights;
    final wc = weights.isNotEmpty ? _weightContext : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.lg, KSpacing.p, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _trainingTile(),
          const SizedBox(height: KSpacing.md),
          // Both tiles share the taller one's height, without an intrinsic
          // pass over them.
          KEqualHeightRow(
            gap: KSpacing.md,
            minHeight: _BentoTile.minHeight,
            children: [const _FastingTile(), _stepsTile()],
          ),
          const SizedBox(height: KSpacing.md),
          // Two weigh-ins draw a trend, which says all the tile did and more.
          if (weights.length >= 2)
            _WeightTrendCard(
              key: const ValueKey('weight-trend'),
              healthReadings: _weightHistory ?? const [],
              onLogWeight: _logWeight,
            )
          else
            _weightTile(wc),
        ],
      ),
    );
  }

  Widget _trainingTile() {
    final ws = WorkoutService.instance;
    final isToday = dateKey(_selectedDate) == dateKey(DateTime.now());
    final plan = ws.planFor(_selectedDate);
    final done = ws.sessionsForDate(_selectedDate);
    // The muscles it works, close up: one tile per distinct picture.
    final works = <MuscleTarget, String>{};
    for (final group in done.isNotEmpty
        ? [for (final e in done.first.entries) if (!e.isEmpty) e.exercise.muscleGroup]
        : [for (final x in plan.splitDay?.exercises ?? const []) x.muscleGroup]) {
      final target = muscleTargetFor(group);
      if (target != null) works.putIfAbsent(target, () => group);
    }
    String label;
    String value;
    String? sub;
    VoidCallback? onTap = () => _goToTrainTab();
    var check = false;
    if (done.isNotEmpty) {
      label = isToday ? 'Trained today' : 'Trained';
      value = done.first.splitDayName;
      sub = [
        plural(done.first.totalSets, 'set'),
        if (done.first.totalVolume > 0) kgText(done.first.totalVolume),
      ].join(', ');
      check = true;
    } else if (!isToday) {
      label = 'Training';
      value = plan.isTraining ? (plan.name ?? 'Workout') : 'Rest day';
      sub = plan.isTraining ? 'Not logged' : null;
    } else if (ws.draftSession != null) {
      label = 'In progress';
      value = ws.draftSession!.splitDayName;
      sub = 'Tap to resume';
      onTap = () => _goToTrainTab(start: true);
    } else if (!ws.isSetupDone && plan.source == DayPlanSource.split) {
      label = 'Training';
      value = 'Pick a split';
      sub = 'Takes a minute';
    } else if (plan.isTraining) {
      label = 'Up next';
      value = plan.name ?? 'Workout';
      sub = 'Tap to start';
      onTap = () => _goToTrainTab(start: true);
    } else {
      label = 'Rest day';
      value = 'Recover';
      sub = plan.source == DayPlanSource.manual ? 'You picked rest' : 'Part of the plan';
    }
    return _BentoTile(
      icon: KIcons.train,
      accent: KColor.ink,
      label: label,
      value: value,
      sub: sub,
      check: check,
      onTap: onTap,
      side: works.isEmpty
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [for (final m in works.values.take(3)) MuscleCrop(m, size: 48)],
            ),
    );
  }

  Widget _stepsTile() {
    final r = _syncResult;
    final connected = _hcAvailable && r != null && !r.hasError && _profile.healthSyncEnabled;
    if (_syncing) {
      return _BentoTile(
        icon: Icons.directions_walk_rounded,
        accent: KColor.textSecondary,
        label: 'Steps',
        value: 'Syncing',
        sub: 'Health Connect',
      );
    }
    if (!connected) {
      return _BentoTile(
        icon: Icons.directions_walk_rounded,
        accent: KColor.textSecondary,
        label: 'Steps',
        value: _hcAvailable ? 'Connect' : 'Not set up',
        sub: _hcAvailable ? 'For sharper targets' : 'Install Health Connect',
        onTap: _hcAvailable ? _doSync : _openStepsSheet,
      );
    }
    final avg = r.effectiveAverageSteps ?? r.averageDailySteps14d;
    return _BentoTile(
      icon: Icons.directions_walk_rounded,
      accent: KColor.textSecondary,
      label: 'Steps a day',
      value: avg != null ? thousands(avg) : 'No data',
      sub: r.activityTier.displayName,
      onTap: _openStepsSheet,
    );
  }

  void _openStepsSheet() {
    showKSheet<void>(
      context: context,
      builder: (ctx) => _BentoSheet(
        title: 'Activity sync',
        child: _ActivitySyncCard(
          available: _hcAvailable,
          syncing: _syncing,
          syncResult: _syncResult,
          profile: _profile,
          onConnect: () {
            Navigator.of(ctx).pop();
            _doSync();
          },
          onSync: () {
            Navigator.of(ctx).pop();
            _doSync();
          },
        ),
      ),
    );
  }

  Widget _weightTile(WeightContext? wc) {
    if (wc == null || wc.latestWeightKg == null) {
      return _BentoTile(
        icon: Icons.monitor_weight_outlined,
        accent: KColor.textSecondary,
        label: 'Weight',
        value: 'Log it',
        sub: 'See the trend',
        onTap: _logWeight,
      );
    }
    final d = wc.delta7dKg;
    String? sub;
    if (d != null) {
      sub = d.abs() < 0.1
          ? 'Steady this week'
          : '${d > 0 ? '+' : '-'}${d.abs().toStringAsFixed(1)} kg this week';
    }
    return _BentoTile(
      icon: Icons.monitor_weight_outlined,
      accent: KColor.textSecondary,
      label: 'Weight',
      value: wc.latestWeightKg!.toStringAsFixed(1),
      unit: 'kg',
      sub: sub ?? 'Tap to log',
      onTap: _logWeight,
    );
  }

  // ── Carry-forward card ─────────────────────────────────────────────────────
  //
  // The midnight "Balance out yesterday?" prompt fires before late meals for
  // yesterday are logged. This card stays on today's view and recomputes from
  // yesterday's log as it is now, so the balance can be applied, updated or
  // undone at any point today.

  int _carryTick = 0;
  bool _carryDismissed = false;
  String? _carryDismissedFor;

  /// What yesterday says today should shift by right now (0 below the
  /// user's threshold), and what is applied to today already.
  ({double suggested, double applied, double diff, double target, double consumed})? _carryState() {
    final profile = currentUserProfile;
    if (profile == null || !profile.carryForwardEnabled) return null;
    final today = DateTime.now();
    if (dateKey(_selectedDate) != dateKey(today)) return null;
    final yesterday = today.subtract(const Duration(days: 1));
    final yLog = logFor(yesterday);
    final consumed = yLog.totalCaloriesMid;
    final applied = logFor(today).carryForwardAdjustment ?? 0;
    if (consumed == 0 && applied == 0) return null;
    final target = NutritionTargetEngine().effectiveTargetForDate(
      yesterday,
      profile: profile.profileActiveOn(yesterday) ?? profile,
      health: _syncResult,
      log: yLog,
    ).calories;
    final diff = consumed - target;
    final suggested = diff.abs() < profile.carryForwardThreshold ? 0.0 : (-diff).clamp(-300.0, 300.0).toDouble();
    return (suggested: suggested, applied: applied, diff: diff, target: target, consumed: consumed);
  }

  Future<void> _applyCarry(double? amount) async {
    try {
      await _applyCarryInner(amount);
    } catch (e, st) {
      debugPrint('[CarryForward] apply failed: $e $st');
    }
  }

  Future<void> _applyCarryInner(double? amount) async {
    final today = DateTime.now();
    final todayLog = logFor(today);
    final st = _carryState();
    final apply = amount != null && amount != 0;
    todayLog.carryForwardAdjustment = apply ? amount : null;
    // The day's record decides what applies (a "Not now" from the midnight
    // prompt is stored as declined), so it is rewritten to match.
    if (st != null) {
      final record = CarryForwardRecord(
        date: dateKey(today),
        yesterdayDate: dateKey(today.subtract(const Duration(days: 1))),
        yesterdayTarget: st.target,
        yesterdayConsumed: st.consumed,
        difference: st.diff,
        adjustmentAmount: apply ? amount : st.suggested,
        accepted: apply,
      );
      todayLog.gymDay = (todayLog.gymDay ?? const GymDay.unpicked()).withCarryForwardRecord(record);
    }
    // Optimistic: the card shows the new state on this frame, with the
    // commit haptic. The save and today's target refresh follow, and the
    // rings move when the refreshed target lands.
    KHaptics.commit();
    if (mounted) setState(() => _carryTick++);
    await PersistenceService.saveDay(today);
    await NutritionTargetEngine.instance.refreshTargetForDate(today);
    if (!mounted) return;
    _refresh();
  }

  /// The card, or nothing. Kept in one place that eases its height and
  /// cross-fades its text, so applying, undoing or hiding it never jumps
  /// the page by its ~100 px.
  Widget _buildCarryForwardCard() {
    final card = _carryForwardCard();
    return EaseSize(
      count: card == null ? 0 : 1,
      child: AnimatedSwitcher(
        duration: KMotion.of(context, KMotion.quick),
        switchOutCurve: KMotion.accelerate,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [...previous, ?current],
        ),
        child: card ?? const SizedBox(key: ValueKey('carry-none'), width: double.infinity),
      ),
    );
  }

  Widget? _carryForwardCard() {
    final todayKey = dateKey(DateTime.now());
    if (_carryDismissed && _carryDismissedFor == todayKey) return null;
    final st = _carryState();
    if (st == null) return null;
    final suggested = st.suggested.round();
    final applied = st.applied.round();
    if (suggested == 0 && applied == 0) return null;

    String signed(int v) => '${v > 0 ? '+' : '-'}${thousands(v.abs())}';
    final over = st.diff > 0;
    final String line;
    final List<Widget> actions;
    if (applied == 0) {
      line = 'Yesterday ended ${thousands(st.diff.abs())} kcal ${over ? 'over' : 'under'}. '
          '${over ? 'Take' : 'Add'} ${thousands(suggested.abs())} kcal ${over ? 'off' : 'to'} today to even it out?';
      actions = [KTextAction('Adjust today', onTap: () => _applyCarry(st.suggested))];
    } else if (applied != suggested) {
      line = suggested == 0
          ? 'Yesterday is back near target, so today\'s ${signed(applied)} kcal is no longer needed.'
          : 'Yesterday changed since you adjusted. Today is ${signed(applied)} kcal, it should now be ${signed(suggested)}.';
      actions = [
        if (suggested != 0) KTextAction('Update to ${signed(suggested)}', onTap: () => _applyCarry(st.suggested)),
        KTextAction('Undo', onTap: () => _applyCarry(null)),
      ];
    } else {
      line = 'Today includes ${signed(applied)} kcal to balance yesterday.';
      actions = [KTextAction('Undo', onTap: () => _applyCarry(null))];
    }

    return Padding(
      key: ValueKey('carry $applied $suggested'),
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.sm, KSpacing.md),
        decoration: BoxDecoration(
          color: KColor.tint(KColor.ember, dark: 0.08, light: 0.06),
          borderRadius: KRadius.lg,
          border: Border.all(color: KColor.ember.withValues(alpha: KColor.isDark ? 0.28 : 0.22)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.cached_rounded, size: 18, color: KColor.ember),
            ),
            const SizedBox(width: KSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(line, style: KText.body.copyWith(fontSize: 14, height: 1.4)),
                  const SizedBox(height: 6),
                  Wrap(spacing: KSpacing.lg, runSpacing: 4, children: actions),
                ],
              ),
            ),
            if (applied == 0)
              IconButton(
                tooltip: 'Hide for today',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 18, color: KColor.textMuted),
                onPressed: () => setState(() {
                  _carryDismissed = true;
                  _carryDismissedFor = todayKey;
                  _carryTick++;
                }),
              ),
          ],
        ),
      ),
    );
  }

  // ── Fuel hero (today's progress) ─────────────────────────────────────────────

  /// The rings sweep up from empty once, when the dashboard first shows.
  /// Another day's rings arrive drawn: a picked day is covered by the day
  /// screen at once, and one adopted from it is reached by a Hero flight.
  bool _ringsShown = false;

  Widget _buildFuelHero() {
    final isToday = dateKey(_selectedDate) == dateKey(DateTime.now());
    final sweepIn = !_ringsShown;
    _ringsShown = true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.lg, KSpacing.p, 0),
      // The rings fly into the day screen. Only from the visible tab: the
      // shell keeps this tab mounted offstage while others show.
      child: ValueListenableBuilder<int>(
        valueListenable: AppShell.currentTab,
        builder: (context, tab, child) => HeroMode(enabled: tab == 0, child: child!),
        child: FuelLabel(
          // Keyed by day: a new day's rings mount drawn instead of easing
          // over from the last day's (offstage, under the day screen).
          key: ValueKey(dateKey(_selectedDate)),
          sweepIn: sweepIn,
          heroTag: FuelLabel.heroTagFor(_selectedDate),
          centreNote: isToday ? _centreNote : null,
          title: isToday
              ? 'Today\'s fuel'
              : 'Fuel on ${_kMonthShort[_selectedDate.month - 1]} ${_selectedDate.day}',
          // The numbers under the rings already say how much is eaten; the
          // rest of the day's detail (carbs, fat, fiber, food quality,
          // micronutrients, targets) waits one tap away instead of
          // stacking up the home screen.
          trailing: KTextAction('Details', onTap: _openDayDetailSheet),
          consumedCal: _consumedCalories,
          targetCal:   _targetCalories,
          consumedPro: _consumedProtein,
          targetPro:   _targetProtein,
        ),
      ),
    );
  }

  /// Everything past calories and protein for the selected day, in one sheet.
  void _openDayDetailSheet() {
    final isToday = dateKey(_selectedDate) == dateKey(DateTime.now());
    showKSheet<void>(
      context: context,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.86),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: KSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KSheetHeader(isToday
                    ? 'Today in detail'
                    : '${_kMonthShort[_selectedDate.month - 1]} ${_selectedDate.day} in detail'),
                const SizedBox(height: KSpacing.sm),
                _buildNutritionDetails(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, 0),
                  // The sheet describes the selected day, not today.
                  child: NutrientsSummaryCard(
                    now: _selectedDate,
                    onLogFood: (t) {
                      Navigator.of(ctx).pop();
                      _logFoodText(t);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xl, KSpacing.p, KSpacing.xs),
                  child: Text('Your targets', style: KText.h3),
                ),
                _buildTargets(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Nutrition details ─────────────────────────────────────────────────────────

  Widget _buildNutritionDetails() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, 0, KSpacing.p, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DailyNutritionQualityCard(
            log: _selectedLog,
            targetCal: _targetCalories,
            targetPro: _targetProtein,
          ),
          const SizedBox(height: KSpacing.md),
          AdditionalMacrosCard(
            log: _selectedLog,
            targetCal: _targetCalories,
            targetPro: _targetProtein,
            targetFiber: _targetFiber,
          ),
        ],
      ),
    );
  }

  // ── Targets ───────────────────────────────────────────────────────────────────

  Widget _buildTargets({bool inset = true}) {
    final plan = _weeklyPlan;
    final stepOffset = plan.effectiveStepsPerDay != null
        ? _stepOffsetLabel(plan.effectiveStepsPerDay!, _profile)
        : null;

    return Padding(
      padding: inset ? const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, 0) : EdgeInsets.zero,
      child: Column(
        children: [
          _TargetRow(
            label:    'Maintenance, ${plan.healthConnectActive ? 'from Health Connect' : 'from your profile'}',
            value:    '${thousands(plan.maintenanceCalories)} kcal a day',
            subtitle: stepOffset,
          ),
          const KHairline(),
          _TargetRow(
            label:    'Goal: ${_profile.goal}',
            value:    '${thousands(plan.avgDailyCalories)} kcal a day on average',
            subtitle: 'Train days ${thousands(plan.trainingDayCalories)}, rest days ${thousands(plan.restDayCalories)}',
            dot:      KColor.ember,
          ),
          const KHairline(),
          _TargetRow(
            label:    'Protein',
            value:    '${plan.avgDailyProtein.round()} g a day on average',
            subtitle: 'Train days ${plan.trainingDayProtein.round()} g, rest days ${plan.restDayProtein.round()} g',
            dot:      KColor.protein,
          ),
          const KHairline(),
        ],
      ),
    );
  }

  /// Produces a human-readable step-correction note using the dynamic engine formula.
  static String _stepOffsetLabel(int steps, UserProfile profile) {
    const baseline = 7000.0;
    const strideKm = 0.00075;
    const metFactor = 0.55;
    final kcalPerStep = profile.weight * strideKm * metFactor;
    final offset = ((steps - baseline) * kcalPerStep).clamp(-400.0, 400.0).round();

    if (offset == 0) {
      return 'Your step history matches the baseline.';
    } else if (offset > 0) {
      return 'Your steps add $offset kcal.';
    } else {
      return 'Your steps take off ${offset.abs()} kcal.';
    }
  }

  // ── Streak ────────────────────────────────────────────────────────────────────
  // ── Section title ─────────────────────────────────────────────────────────────

}

// Display totals (displayKcal / displayProtein) live in services/day_fuel.dart
// and are re-exported above.

// ─── Fuel label ───────────────────────────────────────────────────────────────
// The day as two concentric rings on a jewel card: calories outside, protein
// inside, and what's left of the day's calories in the middle. Under the rings,
// one line each for calories and protein. The title row and any footer sit on
// the page just outside the card. Shared by the dashboard and the day screen.

class FuelLabel extends StatefulWidget {
  const FuelLabel({
    super.key,
    required this.title,
    required this.consumedCal,
    required this.targetCal,
    required this.consumedPro,
    required this.targetPro,
    this.trailing,
    this.footer,
    this.heroTag,
    this.sweepIn = true,
    this.centreNote,
  });

  /// The Hero tag that carries a day's rings from the dashboard into the
  /// day screen.
  static String heroTagFor(DateTime day) => 'fuel-rings-${dateKey(day)}';

  final String title;
  final int consumedCal;
  final double targetCal;
  final int consumedPro;
  final double targetPro;

  /// Right of the title: a date, or an "Edit target" action.
  final Widget? trailing;

  /// Below the card (a day status line, an empty-day nudge).
  final Widget? footer;

  /// Wraps the rings in a Hero with this tag (see [heroTagFor]).
  final Object? heroTag;

  /// Sweep the rings up from empty on first show. Off where the rings
  /// arrive by Hero, already drawn.
  final bool sweepIn;

  /// Replaces the line under the centre number for a moment ("Targets
  /// met"); it morphs in and back.
  final String? centreNote;

  @override
  State<FuelLabel> createState() => _FuelLabelState();
}

class _FuelLabelState extends State<FuelLabel> {
  /// A tap on the rings asks about protein: the centre rolls to it and the
  /// calorie ring steps back, for a few seconds or until the next tap.
  bool _protein = false;
  Timer? _back;

  void _tapRings() {
    if (widget.targetPro.round() <= 0) return;
    KHaptics.select();
    _back?.cancel();
    setState(() => _protein = !_protein);
    if (_protein) {
      _back = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _protein = false);
      });
    }
  }

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FuelLabel(
      :title, :consumedCal, :targetCal, :consumedPro, :targetPro, :trailing, :footer, :sweepIn, :centreNote,
    ) = widget;
    // Integer maths on the printed numbers, so "eaten + left = target" always
    // holds on screen.
    final tCal = targetCal.round();
    final tPro = targetPro.round();
    final hasCal = tCal > 0;
    final hasPro = tPro > 0;
    final calOver = hasCal && consumedCal > tCal;
    final calLeft = hasCal ? (tCal - consumedCal).abs() : 0;
    final proHit = hasPro && consumedPro >= tPro;
    final proLeft = (tPro - consumedPro).abs();
    final calRatio = hasCal ? consumedCal / tCal : 0.0;
    final proRatio = hasPro ? consumedPro / tPro : 0.0;

    final summary = hasCal
        ? 'Calories ${thousands(consumedCal)} of ${thousands(tCal)} kcal, '
            '${calOver ? '${thousands(calLeft)} kcal over' : '${thousands(calLeft)} kcal left'}. '
            'Protein $consumedPro of $tPro grams, '
            '${proHit ? 'target hit' : '$proLeft grams left'}.'
        : 'Calories ${thousands(consumedCal)} kcal. Protein $consumedPro grams.';

    final centre = KText.numDisplay.copyWith(
      fontSize: 48,
      fontWeight: FontWeight.w600,
      letterSpacing: -2.0,
      height: 1.0,
    );
    final pro = _protein && hasPro;
    final centreColor = pro ? KColor.textPrimary : (calOver ? KColor.ember : KColor.textPrimary);
    final centreLabel = pro ? (proHit ? 'g protein, hit' : 'g protein left') : centreNote ?? (!hasCal ? 'kcal eaten' : (calOver ? 'kcal over' : 'kcal left'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: KSpacing.sm),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(title, style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
        KHeroSurface(
          tone: KTone.fuel,
          padding: const EdgeInsets.fromLTRB(KSpacing.xl, KSpacing.xl, KSpacing.xl, KSpacing.lg),
          child: Semantics(
            container: true,
            label: summary,
            child: ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Pressable(
                      onTap: _tapRings,
                      scale: 0.985,
                      borderRadius: KRadius.pill,
                      child: TweenAnimationBuilder<double>(
                      tween: Tween(end: pro ? 1 : 0),
                      duration: KMotion.of(context, KMotion.standard),
                      curve: KMotion.easeOut,
                      builder: (context, aside, _) => _maybeHero(context, KDabbaRings(
                      size: 220,
                      stroke: 16,
                      sweepIn: sweepIn,
                      rings: [
                        KRingSpec(calRatio, [
                          for (final c in calOver ? KRingColors.over : KRingColors.calories)
                            Color.lerp(c, KColor.track, 0.72 * aside)!,
                        ]),
                        KRingSpec(proRatio, KRingColors.protein),
                      ],
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Rolls like an odometer when a meal changes it;
                          // a plain rebuild with the same number stays still.
                          ConstrainedBox(
                            // Inside the inner ring.
                            constraints: const BoxConstraints(maxWidth: 150),
                            // Crossing the target turns the number ember
                            // over a quick tween, not on one frame.
                            child: TweenAnimationBuilder<Color?>(
                              tween: ColorTween(end: centreColor),
                              duration: KMotion.of(context, KMotion.quick),
                              curve: KMotion.easeOut,
                              builder: (context, color, _) => KRollingNumber.int(
                                pro ? (proHit ? consumedPro : proLeft) : (hasCal ? calLeft : consumedCal),
                                style: centre.copyWith(color: color),
                                alignment: Alignment.center,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          // "kcal left" to "kcal over" morphs only the
                          // letters that change.
                          KTextMorph(
                            centreLabel,
                            style: KText.caption.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: KHeroInk.secondary,
                            ),
                          ),
                        ],
                      ),
                    )),
                    ),
                    ),
                  ),
                  const SizedBox(height: KSpacing.xl),
                  // Side by side; at large text sizes the two lines stack so
                  // each number keeps its full size and width.
                  _legends(
                    context,
                    _RingLegend(
                      color: (calOver ? KRingColors.over : KRingColors.calories).first,
                      label: 'Calories',
                      value: thousands(consumedCal),
                      of: hasCal ? '/ ${thousands(tCal)} kcal' : 'kcal',
                    ),
                    _RingLegend(
                      color: KRingColors.protein.first,
                      label: proHit ? 'Protein, hit' : (hasPro ? 'Protein, $proLeft g left' : 'Protein'),
                      value: '$consumedPro',
                      of: hasPro ? '/ $tPro g' : 'g',
                    ),
                  ),
                  // Going over grows the card for this line instead of
                  // jumping; it fades in at quick.
                  EaseSize(
                    count: calOver ? 1 : 0,
                    child: !calOver
                        ? const SizedBox(width: double.infinity)
                        : RowFadeIn(
                            key: const ValueKey('over'),
                            play: true,
                            child: Padding(
                              padding: const EdgeInsets.only(top: KSpacing.md),
                              child: Text(
                                'No stress, tomorrow\'s a fresh page.',
                                style: KText.caption.copyWith(fontSize: 13, color: KHeroInk.secondary),
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (footer != null) ...[
          const SizedBox(height: KSpacing.md),
          footer,
        ],
      ],
    );
  }

  static Widget _legends(BuildContext context, Widget calories, Widget protein) {
    final big = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.5;
    if (big) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [calories, const SizedBox(height: KSpacing.md), protein],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: calories),
        const SizedBox(width: KSpacing.lg),
        Expanded(child: protein),
      ],
    );
  }

  Widget _maybeHero(BuildContext context, KDabbaRings rings) {
    final tag = widget.heroTag;
    if (tag == null) return rings;
    final nav = Navigator.maybeOf(context);
    return Hero(
      tag: tag,
      flightShuttleBuilder: KDabbaRings.heroShuttle,
      // The back swipe (edge drag or predictive back) starts a user gesture
      // on the navigator: the rings fly home under the thumb, not after.
      transitionOnUserGestures: true,
      createRectTween: (begin, end) => _RingsFlightTween(
        begin: begin,
        end: end,
        gesture: nav?.userGestureInProgress ?? false,
      ),
      child: rings,
    );
  }
}

/// The rings' flight: a straight line (not Material's arc), timed like the
/// page sliding under it. A Hero flight always runs on Curves.fastOutSlowIn;
/// this maps that back to the flight's linear progress and applies
/// KMotion.easeOut, the page transition's curve. While a finger drives the
/// back gesture the page follows it linearly, and so do the rings.
class _RingsFlightTween extends RectTween {
  _RingsFlightTween({super.begin, super.end, required this.gesture});

  /// Set when the flight starts during a back gesture. The route's curve
  /// then runs forward while the route goes back, so the mapping flips.
  final bool gesture;

  @override
  Rect? lerp(double t) {
    final progress = gesture ? 1 - _unFastOutSlowIn(1 - t) : _unFastOutSlowIn(t);
    return super.lerp(gesture ? progress : KMotion.easeOut.transform(progress));
  }

  /// Inverse of Curves.fastOutSlowIn (Cubic(0.4, 0, 0.2, 1)): bisect for
  /// the curve parameter whose y is [y], return its x.
  static double _unFastOutSlowIn(double y) {
    if (y <= 0) return 0;
    if (y >= 1) return 1;
    double bez(double a, double b, double m) =>
        3 * a * (1 - m) * (1 - m) * m + 3 * b * (1 - m) * m * m + m * m * m;
    var lo = 0.0, hi = 1.0;
    for (var i = 0; i < 24; i++) {
      final mid = (lo + hi) / 2;
      if (bez(0.0, 1.0, mid) < y) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return bez(0.4, 0.2, (lo + hi) / 2);
  }
}

class _RingLegend extends StatelessWidget {
  const _RingLegend({required this.color, required this.label, required this.value, required this.of});
  final Color color;
  final String label;
  final String value;
  final String of;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                ),
              ),
              const SizedBox(width: 8),
              // Wraps at large text sizes instead of cutting "122 g left".
              Flexible(
                child: Text(
                  label,
                  style: KText.caption.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600, color: KHeroInk.secondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Full size at any text scale: "/ 2,000 kcal" wraps under the
          // number rather than the pair shrinking to fit.
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              KRollingNumber(
                value,
                style: KText.numMedium.copyWith(fontSize: 22, fontWeight: FontWeight.w800, color: KHeroInk.primary),
                alignment: AlignmentDirectional.centerStart,
              ),
              Flexible(
                child: Text(' $of', style: KText.caption.copyWith(fontSize: 13, color: KHeroInk.muted)),
              ),
            ],
          ),
        ],
      );
}

// ─── Calendar sub-widgets ─────────────────────────────────────────────────────

const _kWeekdayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

// Calendar marker lookup, memoised for one build. Shared with the Profile
// consistency grid (see DayMarks in models/day_status.dart).
typedef _DayMark = DayMark;
typedef _DayMarks = DayMarks;

/// Plays when [open] turns true: fades its child in at quick and slides it
/// down [lift] px (the month grid starting where the week strip was) on
/// standard with the strong ease-out. Clipped, so rows above slide in from
/// under the weekday row. Under reduced motion the child just shows.
class _CalendarUnfold extends StatefulWidget {
  const _CalendarUnfold({required this.open, required this.child, this.lift = 0});
  final bool open;
  final double lift;
  final Widget child;

  @override
  State<_CalendarUnfold> createState() => _CalendarUnfoldState();
}

class _CalendarUnfoldState extends State<_CalendarUnfold> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this, value: 1);
  late final Animation<double> _fade = CurvedAnimation(
    parent: _ctrl,
    curve: Interval(0, KMotion.quick.inMicroseconds / KMotion.standard.inMicroseconds, curve: KMotion.easeOut),
  );
  late final Animation<double> _slide = CurvedAnimation(parent: _ctrl, curve: KMotion.easeOut);
  double _from = 0;

  @override
  void didUpdateWidget(covariant _CalendarUnfold old) {
    super.didUpdateWidget(old);
    if (!widget.open || old.open) return;
    final d = KMotion.of(context, KMotion.standard);
    if (d == Duration.zero) {
      _ctrl.value = 1;
      return;
    }
    _from = widget.lift;
    _ctrl
      ..duration = d
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: FadeTransition(
        opacity: _fade,
        child: AnimatedBuilder(
          animation: _slide,
          child: widget.child,
          builder: (context, child) => Transform.translate(
            offset: Offset(0, -_from * (1 - _slide.value)),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _CalendarHeader extends StatelessWidget {
  final DateTime month;
  final bool expanded;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onToggle;

  const _CalendarHeader({
    required this.month,
    required this.expanded,
    required this.onPrev,
    required this.onNext,
    required this.onToggle,
  });

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(width: KSpacing.sm),
        Expanded(
          // Letters that differ roll the way the calendar moved; the rest
          // stay put.
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: KTextMorph(
              '${_months[month.month - 1]} ${month.year}',
              order: month.year * 12 + month.month,
              style: KText.h3.copyWith(
                fontSize: 14,
                color: KColor.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        _CalendarIconButton(
          icon: KIcons.prev,
          label: expanded ? 'Previous month' : 'Previous week',
          onTap: onPrev,
        ),
        _CalendarIconButton(
          icon: KIcons.next,
          label: expanded ? 'Next month' : 'Next week',
          onTap: onNext,
        ),
        _CalendarIconButton(
          icon: expanded ? Icons.unfold_less : KIcons.calendar,
          label: expanded ? 'Collapse calendar' : 'Expand calendar',
          onTap: onToggle,
          highlighted: expanded,
        ),
      ],
    );
  }
}

class _CalendarIconButton extends StatelessWidget {
  const _CalendarIconButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      scale: 0.9,
      borderRadius: KRadius.pill,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: AnimatedContainer(
            duration: KMotion.of(context, KMotion.quick),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: highlighted ? KShade.convex(KColor.ink) : null,
              boxShadow: highlighted ? KShadow.lifted : null,
            ),
            child: Icon(
              icon,
              size: 20,
              color: highlighted ? KColor.onInk : KColor.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class _WeekdayRow extends StatelessWidget {
  const _WeekdayRow();

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Row(
        children: [
          for (final d in _kWeekdayLetters)
            Expanded(
              child: Center(
                child: Text(
                  d,
                  style: KText.label.copyWith(fontSize: 12, letterSpacing: 0),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WeekStrip extends StatelessWidget {
  final DateTime weekStart;
  final DateTime focusedMonth;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onSelect;
  final _DayMarks marks;

  /// Today's wash waits for the dashboard to be in view (see
  /// _checkTodayMoments), so its fade is seen.
  final bool holdTodayWash;

  const _WeekStrip({
    this.holdTodayWash = false,
    required this.weekStart,
    required this.focusedMonth,
    required this.selectedDate,
    required this.onSelect,
    required this.marks,
  });

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    return Row(
          children: List.generate(7, (i) {
            final date = DateTime(weekStart.year, weekStart.month, weekStart.day + i);
            final dk = dateKey(date);
            return Expanded(
              child: _DayCell(
                date:        date,
                isToday:     DateUtils.isSameDay(date, today),
                isSelected:  DateUtils.isSameDay(date, selectedDate),
                isCompleted: marks.of(dk) == _DayMark.completed && !(holdTodayWash && DateUtils.isSameDay(date, today)),
                isLogged:    marks.of(dk) == _DayMark.logged,
                hasGym:      dayLogStore[dk]?.gymDay?.didGym == true,
                dimmed:      date.month != focusedMonth.month,
                height:      44,
                onTap:       () => onSelect(date),
              ),
            );
          }),
    );
  }
}

class _CalendarGrid extends StatelessWidget {
  final DateTime focusedMonth;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onSelect;
  final _DayMarks marks;
  final bool holdTodayWash;

  const _CalendarGrid({
    this.holdTodayWash = false,
    required this.focusedMonth,
    required this.selectedDate,
    required this.onSelect,
    required this.marks,
  });

  /// A day cell (36) and its margin (2 each side).
  static const double rowHeight = 40;

  /// Which row of [month]'s grid [day] sits on (0 when it is not in it).
  static int rowOf(DateTime day, DateTime month) {
    if (day.year != month.year || day.month != month.month) return 0;
    final startOffset = (DateTime(month.year, month.month, 1).weekday - 1) % 7;
    return (startOffset + day.day - 1) ~/ 7;
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final firstDay = DateTime(focusedMonth.year, focusedMonth.month, 1);
    final startOffset = (firstDay.weekday - 1) % 7;
    final daysInMonth = DateTime(focusedMonth.year, focusedMonth.month + 1, 0).day;
    final totalCells = startOffset + daysInMonth;
    final rows = (totalCells / 7).ceil();

    // The weekday row sits above the pager, shared with the week strip.
    return Column(
      children: [
        for (int row = 0; row < rows; row++)
          Row(
            children: List.generate(7, (col) {
              final cellIndex = row * 7 + col;
              final dayNum = cellIndex - startOffset + 1;
              if (dayNum < 1 || dayNum > daysInMonth) {
                return const Expanded(child: SizedBox(height: 40));
              }
              final date = DateTime(focusedMonth.year, focusedMonth.month, dayNum);
              final dk   = dateKey(date);

              return Expanded(
                child: _DayCell(
                  date:        date,
                  isToday:     DateUtils.isSameDay(date, today),
                  isSelected:  DateUtils.isSameDay(date, selectedDate),
                  isCompleted: marks.of(dk) == _DayMark.completed && !(holdTodayWash && DateUtils.isSameDay(date, today)),
                  isLogged:    marks.of(dk) == _DayMark.logged,
                  hasGym:      dayLogStore[dk]?.gymDay?.didGym == true,
                  onTap:       () => onSelect(date),
                ),
              );
            }),
          ),
      ],
    );
  }
}

/// One calendar day. State is carried by fill/border AND by dots AND by the
/// spoken label, never by colour alone.
class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.isToday,
    required this.isSelected,
    required this.isCompleted,
    required this.isLogged,
    required this.hasGym,
    required this.onTap,
    this.dimmed = false,
    this.height = 36,
  });

  final DateTime date;
  final bool isToday;
  final bool isSelected;
  final bool isCompleted;
  final bool isLogged;
  final bool hasGym;
  final bool dimmed;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dark = KColor.isDark;
    final Color textColor;
    if (isSelected) {
      textColor = KColor.onInk;
    } else if (isToday || isCompleted) {
      textColor = KColor.textPrimary;
    } else if (dimmed) {
      textColor = KColor.textDisabled;
    } else {
      textColor = KColor.textSecondary;
    }

    final status = [
      if (isToday) 'today',
      if (isCompleted) 'target met' else if (isLogged) 'logged',
      if (hasGym) 'gym day',
    ];
    final label = '${_kMonthShort[date.month - 1]} ${date.day}'
        '${status.isEmpty ? '' : ', ${status.join(', ')}'}';

    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: KMotion.of(context, KMotion.quick),
          curve: KMotion.emphasizedCurve,
          height: height,
          margin: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            // Selected = a solid ink chip; today gets an ink outline.
            // Selected is convex and lifted off the strip, like the dock pill.
            gradient: isSelected ? KShade.convex(KColor.ink) : null,
            boxShadow: isSelected ? KShadow.lifted : null,
            color: isSelected ? null : Colors.transparent,
            borderRadius: KRadius.sm,
            border: isToday && !isSelected
                ? Border.all(color: KColor.ink.withValues(alpha: dark ? 0.7 : 0.8), width: 1.4)
                : Border.all(color: Colors.transparent, width: 1.4),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Target met keeps a brass wash (shape, not just the dot). Its
              // own layer, so a day that reaches its target fades it in.
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: isCompleted && !isSelected ? 1 : 0,
                  duration: KMotion.of(context, KMotion.standard),
                  curve: KMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: KColor.goal.withValues(alpha: dark ? 0.18 : 0.16),
                      borderRadius: KRadius.sm,
                    ),
                  ),
                ),
              ),
              Text(
                '${date.day}',
                style: KText.numSmall.copyWith(
                  fontSize: 14,
                  fontWeight: isToday || isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: textColor,
                ),
              ),
              Positioned(
                bottom: 3,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isCompleted)
                      _Dot(color: KColor.goal, ring: isSelected)
                    else if (isLogged)
                      _Dot(color: KColor.textMuted, ring: isSelected),
                    // A gym day is a short ink dash, told apart by shape
                    // (ember is for calories). On the ink chip it turns onInk.
                    if (hasGym) _Dot(color: isSelected ? KColor.onInk : KColor.ink, dash: true),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, this.ring = false, this.dash = false});
  final Color color;

  /// On the ink-filled selected day the dot keeps its colour and gets a thin
  /// onInk rim so it still reads against the ink.
  final bool ring;

  /// A short rounded dash instead of a dot (the gym-day mark).
  final bool dash;

  @override
  Widget build(BuildContext context) {
    if (dash) {
      return Container(
        width: 7,
        height: 2.5,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
      );
    }
    return Container(
      width: ring ? 6 : 4,
      height: ring ? 6 : 4,
      margin: const EdgeInsets.symmetric(horizontal: 1),
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: ring ? Border.all(color: KColor.onInk, width: 1) : null,
      ),
    );
  }
}

// ─── Shared small pieces ──────────────────────────────────────────────────────

/// Rounded icon tile tinted with a world's gradient.
class _IconTile extends StatelessWidget {
  const _IconTile({required this.icon, required this.colors});

  final IconData icon;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 30,
        child: KIcon(icon, size: KIcons.lg, color: colors.first),
      );
}

// ─── Target row ───────────────────────────────────────────────────────────────

class _TargetRow extends StatelessWidget {
  final String  label;
  final String  value;
  final String? subtitle;   // optional step-correction line
  final Color?  dot;

  const _TargetRow({
    required this.label,
    required this.value,
    this.subtitle,
    this.dot,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (dot != null) ...[
                KDot(color: dot, size: 7),
                const SizedBox(width: 7),
              ],
              Flexible(child: Text(label, style: KText.caption.copyWith(fontSize: 13))),
            ],
          ),
          const SizedBox(height: 3),
          Text(value, style: KText.numSmall.copyWith(fontSize: 17, fontWeight: FontWeight.w700)),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Text(
              subtitle!,
              style: KText.caption.copyWith(
                fontSize: 13,
                color: KColor.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Avatar badge ─────────────────────────────────────────────────────────────

// ─── Reusable primitives ──────────────────────────────────────────────────────

// ─── Activity Sync Card ───────────────────────────────────────────────────────

class _ActivitySyncCard extends StatelessWidget {
  final bool              available;
  final bool              syncing;
  final HealthSyncResult? syncResult;
  final UserProfile       profile;
  final VoidCallback      onConnect;
  final VoidCallback      onSync;

  const _ActivitySyncCard({
    required this.available,
    required this.syncing,
    required this.syncResult,
    required this.profile,
    required this.onConnect,
    required this.onSync,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, 0),
      child: AnimatedSwitcher(
        duration: KMotion.of(context, KMotion.standard),
        switchInCurve: KMotion.decelerate,
        switchOutCurve: KMotion.accelerate,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [...previous, ?current],
        ),
        child: syncing
            ? const KCardShimmer(key: ValueKey('sync-loading'), height: 110)
            : _stateKey() == 'error'
            ? KErrorCard(
                key: const ValueKey('sync-error'),
                title: "Couldn't sync your steps",
                message: "Health Connect didn't answer this time. Give it another go.",
                onRetry: onSync,
              )
            : KCard(
                key: ValueKey('sync-${_stateKey()}'),
                padding: const EdgeInsets.all(18),
                border: available
                    ? null
                    : Border.all(color: KColor.warning.withValues(alpha: 0.3)),
                child: _buildBody(),
              ),
      ),
    );
  }

  String _stateKey() {
    if (!available) return 'unavailable';
    if (syncResult?.hasError == true) return 'error';
    if (syncResult == null || !profile.healthSyncEnabled) return 'disconnected';
    return 'connected';
  }

  Widget _buildBody() {
    // ── HC not installed ──────────────────────────────────────────────────────
    if (!available) {
      return Row(
        children: [
          _IconTile(icon: Icons.warning_amber_rounded, colors: [KColor.warning, KColor.warning]),
          const SizedBox(width: KSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Health Connect unavailable', style: KText.h3),
                const SizedBox(height: 3),
                Text(
                  'Install Health Connect from the Play Store to sync your steps.',
                  style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // ── Error state ───────────────────────────────────────────────────────────
    if (syncResult?.hasError == true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SyncHeader(connected: false),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.warning_amber_rounded, size: 14, color: KColor.warning),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  syncResult!.error!,
                  style: KText.caption.copyWith(fontSize: 13, color: KColor.warning),
                ),
              ),
            ],
          ),
          const SizedBox(height: KSpacing.md),
          _ActionButton(label: 'Try again', icon: Icons.refresh_rounded, onTap: onSync),
        ],
      );
    }

    // ── Not yet connected ─────────────────────────────────────────────────────
    if (syncResult == null || !profile.healthSyncEnabled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _IconTile(icon: Icons.directions_walk_rounded, colors: [KColor.textSecondary]),
              const SizedBox(width: KSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Activity sync', style: KText.h3),
                    const SizedBox(height: 2),
                    Text(
                      'Your real steps make your maintenance calories sharper.',
                      style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _ActionButton(
              label: 'Connect Health Connect',
              filled: true,
              icon: Icons.favorite_rounded,
              onTap: onConnect),
        ],
      );
    }

    // ── Connected & synced ────────────────────────────────────────────────────
    final r = syncResult!;
    final syncTime = profile.lastHealthSyncAt != null
        ? '${profile.lastHealthSyncAt!.hour.toString().padLeft(2, '0')}:'
          '${profile.lastHealthSyncAt!.minute.toString().padLeft(2, '0')}'
        : '-';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: _SyncHeader(connected: true)),
            const SizedBox(width: KSpacing.sm),
            Text(
              'Last sync $syncTime',
              style: KText.caption.copyWith(
                fontSize: 12.5,
                color: KColor.textMuted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: KSpacing.md),

        // Step stats grid
        Row(
          children: [
            _StepStat(
              label:  'Last 14 full days',
              value:  r.averageDailySteps14d != null
                  ? '${thousands(r.averageDailySteps14d!)} steps'
                  : 'No data',
            ),
            const SizedBox(width: KSpacing.md),
            _StepStat(
              label:  'Last 30 full days',
              value:  r.averageDailySteps30d != null
                  ? '${thousands(r.averageDailySteps30d!)} steps'
                  : 'No data',
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Effective + tier
        Container(
          padding: const EdgeInsets.symmetric(horizontal: KSpacing.md, vertical: 10),
          decoration: BoxDecoration(
            gradient: KShade.raised(KShade.chip),
            borderRadius: KRadius.sm,
          ),
          child: Row(
            children: [
              KIcon(Icons.directions_walk_outlined, size: KIcons.lg, color: KColor.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.effectiveAverageSteps != null
                          ? '${thousands(r.effectiveAverageSteps!)} steps a day go into your targets'
                          : 'No step data available',
                      style: KText.numSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${r.activityTier.displayName}. '
                      'Calorie offset ${_signedStepOffset(r)} kcal',
                      style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: KSpacing.md),

        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.check_circle_rounded, size: 13, color: KColor.green),
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                'Maintenance is adjusted from Health Connect',
                style: KText.caption.copyWith(
                  fontSize: 13,
                  color: KColor.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: _ActionButton(label: 'Sync now', icon: Icons.sync_rounded, onTap: onSync),
        ),
      ],
    );
  }
}

class _SyncHeader extends StatelessWidget {
  final bool connected;
  const _SyncHeader({required this.connected});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          connected
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          size: 16,
          color: connected ? KColor.green : KColor.textDisabled,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'Health Connect',
            style: KText.h3.copyWith(
              fontSize: 14,
              color: connected ? KColor.textPrimary : KColor.textSecondary,
            ),
          ),
        ),
        if (connected) ...[
          const SizedBox(width: KSpacing.sm),
          const KGlowDot(size: 6),
        ],
      ],
    );
  }
}

class _StepStat extends StatelessWidget {
  final String label;
  final String value;
  const _StepStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: KSpacing.md, vertical: 10),
        decoration: BoxDecoration(
          gradient: KShade.raised(KShade.chip),
          borderRadius: KRadius.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
            const SizedBox(height: 3),
            Text(value, style: KText.numSmall),
          ],
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String       label;
  final VoidCallback onTap;
  final bool         filled;
  final IconData?    icon;
  const _ActionButton(
      {required this.label, required this.onTap, this.filled = false, this.icon});

  @override
  Widget build(BuildContext context) {
    final fg = filled ? KColor.onInk : KColor.textPrimary;
    return Semantics(
      button: true,
      child: Pressable(
        onTap: () {
          KHaptics.commit();
          onTap();
        },
        borderRadius: KRadius.pill,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.sm),
          decoration: BoxDecoration(
            gradient: filled ? KShade.convex(KColor.ink) : null,
            boxShadow: filled ? KShadow.lifted : null,
            borderRadius: KRadius.pill,
            border: filled
                ? null
                : Border.all(color: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.2)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  style: KText.bodyMedium.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Workout card ─────────────────────────────────────────────────────────────

// ─── Weight Summary Chip ─────────────────────────────────────────────────────
//
// Compact single-line pill above the full trend chart.
// Shows: current weight   ·   7d delta
// Only rendered when weightContext is non-null (controlled by caller).

// ─── Weight trend card ────────────────────────────────────────────────────────
// The smoothed trend as one calm line, the scale readings as small dots under
// it, and the number that matters: where the trend is and how fast it moves.

class _WeightTrendCard extends StatefulWidget {
  const _WeightTrendCard({
    super.key,
    required this.healthReadings,
    required this.onLogWeight,
  });

  /// Health Connect weigh-ins; manual ones come from [BodyMetricsService].
  final List<WeightReading> healthReadings;
  final VoidCallback onLogWeight;

  @override
  State<_WeightTrendCard> createState() => _WeightTrendCardState();
}

class _WeightTrendCardState extends State<_WeightTrendCard> with SingleTickerProviderStateMixin {
  int _days = 30;

  /// Draws the line on, once per range, when the card is reached.
  late final AnimationController _reveal = AnimationController(vsync: this, duration: KMotion.slow);

  void _draw() {
    if (KMotion.reduced(context)) {
      _reveal.value = 1;
    } else {
      _reveal.forward(from: 0);
    }
  }

  /// The weigh-in being inspected (tap or drag on the chart), or null. A
  /// notifier: scrubbing repaints the chart and rewrites the headline, and
  /// rebuilds nothing else.
  final ValueNotifier<int?> _selected = ValueNotifier<int?>(null);

  // The trend for the range on show, worked out when one of its inputs
  // changes (the range, the Health Connect readings, a weigh-in logged
  // here), not on every build. The same list then reaches the painter, so
  // it repaints for a new trend or a new selection only.
  WeightTrend? _trend;
  Object? _trendKey;

  WeightTrend get _currentTrend {
    final key = (_days, widget.healthReadings, BodyMetricsService.instance.changes.value);
    if (_trend == null || key != _trendKey) {
      _trend = BodyMetricsService.instance.trend(days: _days, external: widget.healthReadings);
      _trendKey = key;
      _selected.value = null;
    }
    return _trend!;
  }

  @override
  void dispose() {
    _selected.dispose();
    _reveal.dispose();
    super.dispose();
  }

  static String _day(DateTime d) => '${d.day} ${_kMonthShort[d.month - 1]}';

  /// [tick]: a tap or the start of a drag. A drag ticks once as it starts,
  /// never once per point it passes.
  void _pick(List<WeightPoint> pts, double dx, double width, {bool tick = false}) {
    if (pts.isEmpty || width <= 0) return;
    final t0 = pts.first.day.millisecondsSinceEpoch.toDouble();
    final span = math.max(1.0, pts.last.day.millisecondsSinceEpoch - t0);
    var best = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final x = (pts[i].day.millisecondsSinceEpoch - t0) / span * (width - _WeightLinePainter.gutter);
      final d = (x - dx).abs();
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    if (tick) KHaptics.select();
    _selected.value = best;
  }

  void _setRange(int days) {
    if (days == _days) return;
    setState(() => _days = days);
    _draw();
  }

  @override
  Widget build(BuildContext context) {
    final trend = _currentTrend;
    final pts = trend.points;
    final hasLine = pts.length >= 2;
    final muted = KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary);
    return _DrawWhenSeen(
      onSeen: _draw,
      child: KCard(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.lg, KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ValueListenableBuilder<int?>(
                  valueListenable: _selected,
                  builder: (context, s, _) => Text(s != null ? 'Weigh-in' : 'Weight trend', style: muted),
                ),
              ),
              _rangeToggle(_days, _setRange),
            ],
          ),
          const SizedBox(height: 2),
          ValueListenableBuilder<int?>(
            valueListenable: _selected,
            builder: (context, s, _) => _headline(trend, s),
          ),
          const SizedBox(height: KSpacing.md),
          // A line once the range holds two weigh-ins; until then a compact
          // strip. A new range cross-fades in place (fade only) and the card
          // eases to the new height.
          EaseSize(
            child: AnimatedSwitcher(
              duration: KMotion.of(context, KMotion.quick),
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                children: [...previous, ?current],
              ),
              child: KeyedSubtree(
                key: ValueKey('$_days ${hasLine ? 'line' : 'few'}'),
                child: hasLine ? _chart(pts) : _fewWeighIns(pts),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _headline(WeightTrend trend, int? selected) {
    final pts = trend.points;
    final sel = (selected != null && selected < pts.length) ? pts[selected] : null;
    final latest = trend.latest;
    final rate = trend.weeklyRateKg;
    String sub;
    if (sel != null) {
      sub = '${_day(sel.day)}${sel.manual ? ', logged in Kynetix' : ', Health Connect'}. Trend ${sel.trendKg.toStringAsFixed(1)} kg';
    } else if (rate == null) {
      sub = 'A few more weigh-ins to show a rate';
    } else if (rate.abs() < 0.05) {
      sub = 'Holding steady';
    } else {
      sub = '${rate > 0 ? 'Up' : 'Down'} ${rate.abs().toStringAsFixed(2)} kg a week';
    }
    final headline = sel?.scaleKg ?? latest?.trendKg;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: headline == null ? '-' : headline.toStringAsFixed(1),
                    style: KText.numDisplay.copyWith(fontSize: 34),
                  ),
                  TextSpan(text: ' kg', style: KText.caption.copyWith(fontSize: 14, color: KColor.textMuted)),
                ]),
              ),
              const SizedBox(height: 2),
              Text(sub, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted)),
            ],
          ),
        ),
        KTextAction('Log', onTap: widget.onLogWeight),
      ],
    );
  }

  Widget _chart(List<WeightPoint> pts) {
    final axis = KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 140,
          child: LayoutBuilder(
            builder: (context, box) => Semantics(
              label: 'Weight chart, ${pts.length} weigh-ins. '
                  'Tap a point to read it.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) {
                  // Tapping the point that is already open closes it.
                  final before = _selected.value;
                  _pick(pts, d.localPosition.dx, box.maxWidth, tick: true);
                  if (before != null && before == _selected.value) _selected.value = null;
                },
                onHorizontalDragStart: (d) => _pick(pts, d.localPosition.dx, box.maxWidth, tick: true),
                onHorizontalDragUpdate: (d) => _pick(pts, d.localPosition.dx, box.maxWidth),
                // Its own layer: a scrub repaints the chart and nothing else.
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: Size(box.maxWidth, box.maxHeight),
                    painter: _WeightLinePainter(
                      points: pts,
                      selected: _selected,
                      reveal: _reveal,
                      surface: KColor.card,
                      scale: KText.caption.copyWith(fontSize: 11, color: KColor.textMuted, fontFeatures: const [FontFeature.tabularFigures()]),
                      line: KColor.textPrimary,
                      dot: KColor.textMuted,
                      grid: KColor.divider,
                      // A selected weigh-in is ink like its label: ember
                      // means calories.
                      accent: KColor.textPrimary,
                      labelFill: KColor.ink,
                      labelInk: KColor.onInk,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_day(pts.first.day), style: axis),
            const SizedBox(width: KSpacing.sm),
            Expanded(
              child: ValueListenableBuilder<int?>(
                valueListenable: _selected,
                builder: (context, s, _) => Text(
                  s == null ? 'Tap the chart to read a day' : 'Tap again to close',
                  textAlign: TextAlign.center,
                  style: axis,
                ),
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            // Under the line's end, clear of the scale's gutter.
            Padding(
              padding: const EdgeInsets.only(right: _WeightLinePainter.gutter - 12),
              child: Text(_day(pts.last.day), style: axis),
            ),
          ],
        ),
      ],
    );
  }

  /// Fewer than two weigh-ins in the range: a compact strip instead of
  /// ~230 px of empty chart. A weigh-in sits as a dot on a dashed baseline,
  /// at its place in the range; a second one draws the line.
  Widget _fewWeighIns(List<WeightPoint> pts) {
    final start = DateTime.now().subtract(Duration(days: _days));
    final at = pts.isEmpty
        ? null
        : (pts.first.day.difference(start).inMinutes / (_days * 24 * 60)).clamp(0.0, 1.0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 40,
          child: ExcludeSemantics(
            child: CustomPaint(
              painter: _BaselinePainter(at: at, line: KColor.border, dot: KColor.textPrimary),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          pts.isEmpty
              ? 'No weigh-ins in the last $_days days. Two draw the line.'
              : 'Two weigh-ins draw the line.',
          style: KText.caption.copyWith(color: KColor.textMuted),
        ),
      ],
    );
  }
}

/// Calls [onSeen] once, when [child] scrolls into view on a showing page.
class _DrawWhenSeen extends StatefulWidget {
  const _DrawWhenSeen({required this.onSeen, required this.child});
  final VoidCallback onSeen;
  final Widget child;

  @override
  State<_DrawWhenSeen> createState() => _DrawWhenSeenState();
}

class _DrawWhenSeenState extends State<_DrawWhenSeen> {
  bool _told = false;

  @override
  Widget build(BuildContext context) => KWhenSeen(
        builder: (context, seen) {
          if (seen && !_told) {
            _told = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) widget.onSeen();
            });
          }
          return widget.child;
        },
      );
}

/// The weight card's range switch, for widget tests.
@visibleForTesting
Widget debugRangeToggle({required int value, required ValueChanged<int> onChanged}) =>
    _rangeToggle(value, onChanged);

/// 30 or 90 days: the app's one segmented control, with 48 dp segments.
Widget _rangeToggle(int value, ValueChanged<int> onChanged) => KSegmented<int>(
      segments: const [KSegment(30, '30 days'), KSegment(90, '90 days')],
      value: value,
      dense: true,
      height: 48,
      onChanged: onChanged,
    );

/// A dashed baseline and, when there is one, a weigh-in's dot on it.
class _BaselinePainter extends CustomPainter {
  _BaselinePainter({required this.at, required this.line, required this.dot});

  /// Where the weigh-in falls in the range, 0 to 1; null for none.
  final double? at;
  final Color line;
  final Color dot;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final dash = Paint()
      ..color = line
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (var x = 0.0; x < size.width; x += 8) {
      canvas.drawLine(Offset(x, y), Offset(math.min(x + 4, size.width), y), dash);
    }
    final a = at;
    if (a == null) return;
    const r = 4.5;
    canvas.drawCircle(Offset(r + a * (size.width - 2 * r), y), r, Paint()..color = dot);
  }

  @override
  bool shouldRepaint(_BaselinePainter old) => old.at != at || old.line != line || old.dot != dot;
}

class _WeightLinePainter extends CustomPainter {
  _WeightLinePainter({
    required this.points,
    required this.selected,
    required this.reveal,
    required this.surface,
    required this.scale,
    required this.line,
    required this.dot,
    required this.grid,
    required this.accent,
    required this.labelFill,
    required this.labelInk,
  }) : super(repaint: Listenable.merge([selected, reveal]));

  /// Kept clear on the right for the scale's numbers.
  static const gutter = 38.0;

  final List<WeightPoint> points;

  /// How much of the line is drawn, 0 to 1.
  final Animation<double> reveal;
  final Color surface;

  /// The scale numbers' style.
  final TextStyle scale;

  /// Repaints on its own when the selection moves, without a rebuild.
  final ValueListenable<int?> selected;
  final Color line;
  final Color dot;
  final Color grid;
  final Color accent;
  final Color labelFill;
  final Color labelInk;

  static const _padTop = 30.0; // room for the reading above a selected point
  static const _padBottom = 8.0;

  // Paints, geometry and the reading's label are made once per painter (a
  // scrub repaints the same painter), not on every frame.
  late final Paint _gridPaint = Paint()
    ..color = grid
    ..strokeWidth = 1;
  late final Paint _guidePaint = Paint()
    ..color = line.withValues(alpha: 0.25)
    ..strokeWidth = 1;
  late final Paint _dotPaint = Paint()..color = dot.withValues(alpha: 0.75);
  late final Paint _linePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.2
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..color = line;
  late final Paint _endPaint = Paint()..color = line;
  late final Paint _haloPaint = Paint()..color = accent.withValues(alpha: 0.22);
  late final Paint _markPaint = Paint()..color = accent;
  late final Paint _labelPaint = Paint()..color = labelFill;

  Size? _laidOut;
  late double _lo, _hi, _t0, _span;
  late List<Offset> _scale;
  late ui.PathMetric _metric;
  late Path _path;
  late Path _wash;
  TextPainter? _label;
  String? _labelText;

  Offset _at(Size size, DateTime d, double kg) => Offset(
        (d.millisecondsSinceEpoch - _t0) / _span * (size.width - gutter),
        _padTop + (1 - (kg - _lo) / (_hi - _lo)) * (size.height - _padTop - _padBottom),
      );

  void _layout(Size size) {
    if (_laidOut == size) return;
    _laidOut = size;
    var lo = double.infinity;
    var hi = -double.infinity;
    for (final p in points) {
      lo = math.min(lo, math.min(p.scaleKg, p.trendKg));
      hi = math.max(hi, math.max(p.scaleKg, p.trendKg));
    }
    if (hi - lo < 1) {
      final mid = (hi + lo) / 2;
      lo = mid - 0.5;
      hi = mid + 0.5;
    }
    _lo = lo;
    _hi = hi;
    _t0 = points.first.day.millisecondsSinceEpoch.toDouble();
    _span = math.max(1.0, points.last.day.millisecondsSinceEpoch - _t0);
    _scale = [for (final p in points) _at(size, p.day, p.scaleKg)];
    final line = [for (final p in points) _at(size, p.day, p.trendKg)];
    _path = kSmoothPath(line);
    _metric = _path.computeMetrics().first;
    _wash = Path.from(_path)
      ..lineTo(line.last.dx, size.height - _padBottom)
      ..lineTo(line.first.dx, size.height - _padBottom)
      ..close();
    _washPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [this.line.withValues(alpha: 0.13), this.line.withValues(alpha: 0)],
    ).createShader(Rect.fromLTRB(0, _padTop, size.width, size.height));
  }

  final Paint _washPaint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    _layout(size);
    // Three hairlines, each ending in its weight.
    for (var i = 0; i < 3; i++) {
      final y = _padTop + i * (size.height - _padTop - _padBottom) / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width - gutter + 6, y), _gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: (_hi - i * (_hi - _lo) / 2).toStringAsFixed(1), style: scale),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(size.width - tp.width, y - tp.height / 2));
    }
    final t = KMotion.emphasizedCurve.transform(reveal.value);
    final tip = _metric.getTangentForOffset(_metric.length * t)?.position ?? Offset.zero;

    final s = selected.value;
    final sel = s != null && s < points.length ? s : null;
    if (sel != null) {
      final x = _scale[sel].dx;
      canvas.drawLine(Offset(x, _padTop - 4), Offset(x, size.height), _guidePaint);
    }

    // The line draws from the first weigh-in; the dots it passes appear and
    // the faint wash follows its tip.
    if (t > 0) {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(0, 0, tip.dx, size.height));
      canvas.drawPath(_wash, _washPaint);
      canvas.restore();
      for (final o in _scale) {
        if (o.dx <= tip.dx + 0.5) canvas.drawCircle(o, 2.4, _dotPaint);
      }
      canvas.drawPath(t >= 1 ? _path : _metric.extractPath(0, _metric.length * t), _linePaint);
    }

    if (sel == null) {
      if (t > 0) {
        canvas.drawCircle(tip, 6.5, Paint()..color = surface);
        canvas.drawCircle(tip, 4.5, _endPaint);
      }
      return;
    }

    // The selected weigh-in: a ringed dot and its reading in a small label.
    final o = _scale[sel];
    canvas.drawCircle(o, 7, _haloPaint);
    canvas.drawCircle(o, 4.5, _markPaint);
    final text = '${points[sel].scaleKg.toStringAsFixed(1)} kg';
    if (text != _labelText) {
      _label?.dispose();
      _label = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: KText.displayFace,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: labelInk,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      _labelText = text;
    }
    final tp = _label!;
    const padX = 8.0;
    const padY = 4.0;
    final w = tp.width + padX * 2;
    final h = tp.height + padY * 2;
    final left = (o.dx - w / 2).clamp(0.0, math.max(0.0, size.width - w)).toDouble();
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(left, 0, w, h), const Radius.circular(8)), _labelPaint);
    tp.paint(canvas, Offset(left + padX, padY));
  }

  @override
  bool shouldRepaint(_WeightLinePainter old) =>
      !identical(old.points, points) ||
      old.selected != selected ||
      old.reveal != reveal ||
      old.surface != surface ||
      old.scale != scale ||
      old.line != line ||
      old.dot != dot ||
      old.grid != grid ||
      old.accent != accent ||
      old.labelFill != labelFill ||
      old.labelInk != labelInk;
}

/// Eases to its child's height: KMotion.standard on the strong ease-out
/// when it grows, KMotion.instant when it shrinks (give [count], the number
/// of rows, so it knows which). Under reduced motion the size simply
/// changes: AnimatedSize given a zero duration re-marks its own layout mid
/// layout and asserts. A GlobalKey carries the child's state across either
/// way. Shared with the day screen.
class EaseSize extends StatefulWidget {
  const EaseSize({super.key, required this.child, this.count});
  final Widget child;

  /// Rows inside; fewer than last time means a removal, which closes fast.
  final int? count;

  @override
  State<EaseSize> createState() => _EaseSizeState();
}

class _EaseSizeState extends State<EaseSize> {
  final GlobalKey _keep = GlobalKey();
  Duration _role = KMotion.standard;

  @override
  void didUpdateWidget(covariant EaseSize old) {
    super.didUpdateWidget(old);
    final was = old.count, now = widget.count;
    if (was != null && now != null && now != was) {
      _role = now < was ? KMotion.instant : KMotion.standard;
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(key: _keep, child: widget.child);
    final d = KMotion.of(context, _role);
    if (d == Duration.zero) return child;
    return AnimatedSize(
      duration: d,
      curve: KMotion.easeOut,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

/// A row that fades in (KMotion.quick, no travel) when it joins a list that
/// was already on screen. Rows there from the start, or all new because the
/// day changed, just appear ([play] false). Removed rows leave at once.
/// Shared with the day screen.
class RowFadeIn extends StatefulWidget {
  const RowFadeIn({super.key, required this.play, required this.child});
  final bool play;
  final Widget child;

  @override
  State<RowFadeIn> createState() => _RowFadeInState();
}

class _RowFadeInState extends State<RowFadeIn> with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;
  Animation<double>? _opacity;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final d = KMotion.of(context, KMotion.quick);
    if (!widget.play || d == Duration.zero) return;
    final ctrl = _ctrl = AnimationController(vsync: this, duration: d)..forward();
    _opacity = CurvedAnimation(parent: ctrl, curve: KMotion.easeOut);
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final o = _opacity;
    // The shape is fixed at mount, so the child is never remounted.
    return o == null ? widget.child : FadeTransition(opacity: o, child: widget.child);
  }
}

// ─── Shared nutrition sections (also used by DayDetailScreen) ─────────────────
// Editorial sections, not cards: a heading, the number, a few plain lines,
// then a hairline.

/// Notes on the day so far, in Kynetix's voice. Never praises a day that has
/// barely started, and never contradicts the fuel label above it.
List<String> nutritionQualityNotes(DayLog log, {
  required double targetCal,
  required double targetPro,
  double targetFib = 30,
}) {
  if (log.isEmpty) return const [];
  final cal = displayKcal(log);
  final pro = displayProtein(log);
  final fib = log.totalFiberMid;
  final calPct = targetCal > 0 ? cal / targetCal * 100 : 0.0;
  final proPct = targetPro > 0 ? pro / targetPro * 100 : 0.0;
  final fibPct = targetFib > 0 ? fib / targetFib * 100 : 0.0;
  final early = calPct < 50;
  final score = log.dailyNutritionScore;
  final notes = <String>[];

  if (calPct > 105) {
    notes.add('You\'re ${thousands(cal - targetCal)} kcal over. No stress, tomorrow\'s a fresh page.');
  } else if (calPct >= 90) {
    notes.add('Calories are right where they should be.');
  }

  if (proPct >= 90) {
    notes.add('Protein\'s covered.');
  } else if (!early && proPct < 70) {
    notes.add('Protein is behind. Dal, paneer, curd or a scoop of whey will close it.');
  }

  if (!early && fibPct < 60) {
    notes.add('Fiber is light. Fruit, sabzi or oats help.');
  } else if (fibPct >= 90) {
    notes.add('Fiber\'s on point.');
  }

  if (score != null) {
    if (score < 60) {
      notes.add('Make the next meal more whole food: dal, sabzi, curd.');
    } else if (score >= 80 && !early) {
      notes.add('What you\'ve eaten is mostly whole food. Keep it that way.');
    }
  }

  if (notes.isEmpty && early) {
    notes.add('Not much logged yet. Scores settle as you log more.');
  }
  return notes;
}

class DailyNutritionQualityCard extends StatelessWidget {
  final DayLog log;
  final double targetCal;
  final double targetPro;

  const DailyNutritionQualityCard({
    super.key,
    required this.log,
    required this.targetCal,
    required this.targetPro,
  });

  @override
  Widget build(BuildContext context) {
    if (log.isEmpty) return const SizedBox.shrink();

    final score = log.dailyNutritionScore;
    final notes = nutritionQualityNotes(log, targetCal: targetCal, targetPro: targetPro);
    final (Color scoreColor, String verdict) = score == null
        ? (KColor.textSecondary, 'Not scored yet')
        : score >= 80
            ? (KColor.ink, 'Good')
            : score >= 60
                ? (KColor.textSecondary, 'Fair')
                : (KColor.ember, 'Room to round out');

    return Padding(
      padding: const EdgeInsets.only(top: KSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text('Food quality', style: KText.h3.copyWith(fontSize: 16)),
                ),
              ),
              if (score != null) ...[
                Text(
                  verdict,
                  style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary),
                ),
                const SizedBox(width: KSpacing.sm),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: '$score',
                      style: KText.numMedium.copyWith(fontSize: 22, color: scoreColor),
                    ),
                    TextSpan(
                      text: '/100',
                      style: KText.numSmall.copyWith(fontSize: 13, color: KColor.textMuted, fontWeight: FontWeight.w500),
                    ),
                  ]),
                  semanticsLabel: '$score out of 100',
                ),
              ],
            ],
          ),
          if (score != null) ...[
            const SizedBox(height: KSpacing.sm),
            KBar(
              progress: score / 100,
              height: 3,
              colors: [scoreColor, scoreColor],
            ),
          ],
          const SizedBox(height: KSpacing.md),
          ...notes.map((note) => Padding(
                padding: const EdgeInsets.only(bottom: 6.0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7, right: KSpacing.sm),
                      child: KDot(size: 4),
                    ),
                    Expanded(
                      child: Text(note, style: KText.body.copyWith(fontSize: 14.5, color: KColor.textSecondary, height: 1.45)),
                    ),
                  ],
                ),
              )),
          const SizedBox(height: KSpacing.md),
          const KHairline(),
        ],
      ),
    );
  }
}

class AdditionalMacrosCard extends StatefulWidget {
  final DayLog log;
  final double targetCal;
  final double targetPro;
  final double targetFiber;

  const AdditionalMacrosCard({
    super.key,
    required this.log,
    required this.targetCal,
    required this.targetPro,
    required this.targetFiber,
  });

  @override
  State<AdditionalMacrosCard> createState() => _AdditionalMacrosCardState();
}

class _AdditionalMacrosCardState extends State<AdditionalMacrosCard> {
  bool _expanded = false;

  void _toggle() {
    KHaptics.select();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.log.isEmpty) return const SizedBox.shrink();

    // Standardized Targets
    final targetFiber = widget.targetFiber;
    final split = NutritionTargetEngine.instance.macroSplit(widget.targetCal, widget.targetPro);
    final targetFat = split.fat;
    final targetCarbs = split.carbs;

    // Consumed Midpoints
    final consumedFiber = widget.log.totalFiberMid;
    final consumedCarbs = widget.log.totalCarbsMid;
    final consumedFat = widget.log.totalFatMid;

    final consumedSugar = widget.log.totalSugarMid;
    final consumedSatFat = widget.log.totalSaturatedFatMid;
    final consumedSodium = widget.log.totalSodiumMid;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _expanded,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Carbs, fat and fiber', style: KText.h3.copyWith(fontSize: 16)),
                  ),
                  if (!_expanded)
                    Padding(
                      padding: const EdgeInsets.only(right: KSpacing.sm),
                      child: Text(
                        '${amount(consumedCarbs.roundToDouble())} g carbs',
                        style: KText.caption.copyWith(fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: KMotion.of(context, KMotion.standard),
                    curve: KMotion.emphasizedCurve,
                    child: KIcon(Icons.expand_more, size: KIcons.md),
                  ),
                ],
              ),
            ),
          ),
        ),
        EaseSize(
          count: _expanded ? 1 : 0,
          child: !_expanded
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(bottom: KSpacing.lg),
                  child: Column(
                    children: [
                      _buildMacroRow(
                        label: 'Fiber',
                        consumed: consumedFiber,
                        target: targetFiber,
                        unit: 'g',
                        colors: [KColor.fiber],
                      ),
                      const SizedBox(height: KSpacing.md),
                      _buildMacroRow(
                        label: 'Carbs',
                        consumed: consumedCarbs,
                        target: targetCarbs,
                        unit: 'g',
                        colors: [KColor.carbs],
                      ),
                      const SizedBox(height: KSpacing.md),
                      _buildMacroRow(
                        label: 'Fat',
                        consumed: consumedFat,
                        target: targetFat,
                        unit: 'g',
                        colors: [KColor.fat],
                      ),
                      if (consumedSugar > 0) ...[
                        const SizedBox(height: KSpacing.md),
                        _buildOptionalMacroRow('Sugar', consumedSugar, 'g'),
                      ],
                      if (consumedSatFat > 0) ...[
                        const SizedBox(height: KSpacing.md),
                        _buildOptionalMacroRow('Saturated fat', consumedSatFat, 'g'),
                      ],
                      if (consumedSodium > 0) ...[
                        const SizedBox(height: KSpacing.md),
                        _buildOptionalMacroRow('Sodium', consumedSodium, 'mg'),
                      ],
                    ],
                  ),
                ),
        ),
        const KHairline(),
      ],
    );
  }

  Widget _buildMacroRow({
    required String label,
    required double consumed,
    required double target,
    required String unit,
    required List<Color> colors,
  }) {
    final progressRatio = target > 0 ? (consumed / target).clamp(0.0, 1.0) : 0.0;
    final isOver        = target > 0 && consumed > target;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                label,
                style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            Flexible(
              flex: 2,
              child: Text(
                '${amount(consumed)} / ${target.round()} $unit${isOver ? ', a little over' : ''}',
                textAlign: TextAlign.end,
                style: KText.caption.copyWith(
                  fontSize: 13,
                  color: isOver ? KColor.ember : KColor.textSecondary,
                  fontWeight: isOver ? FontWeight.w600 : FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        KBar(
          progress: progressRatio,
          height: 4,
          duration: KMotion.standard,
          colors: isOver ? [KColor.ember, KColor.ember] : colors,
        ),
      ],
    );
  }

  Widget _buildOptionalMacroRow(String label, double consumed, String unit) {
    return Row(
      children: [
        Expanded(
          child: Text(label, style: KText.caption.copyWith(fontSize: 13)),
        ),
        Text(
          '${amount(consumed)} $unit',
          style: KText.numSmall.copyWith(fontSize: 14),
        ),
      ],
    );
  }
}

/// The engine's own step adjustment for the signed-in user (same number the
/// targets use), e.g. "+84".
String _signedStepOffset(HealthSyncResult r) {
  final profile = ProfileService.instance.currentUserProfile;
  final kcal = profile == null
      ? r.stepCalorieOffsetAt65kg
      : NutritionTargetEngine.instance.stepCorrectionKcal(profile, r);
  return '${kcal >= 0 ? '+' : ''}$kcal';
}

/// A food you can log again in one tap, from the + sheet.
class _AgainPill extends StatelessWidget {
  const _AgainPill({required this.title, required this.meta, required this.onTap});
  final String title;
  final String meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: KSpacing.sm),
      child: Pressable(
        onTap: onTap,
        borderRadius: KRadius.md,
        scale: 0.96,
        semanticLabel: 'Log $title again',
        child: Container(
          constraints: const BoxConstraints(maxWidth: 200, minWidth: 120),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: KColor.tint(KColor.ember, dark: 0.07, light: 0.05),
            borderRadius: KRadius.md,
            border: Border.all(color: KColor.ember.withValues(alpha: 0.22)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(meta, style: KText.caption.copyWith(color: KColor.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ),
        ),
      ),
    );
  }
}


// ─── Bento tiles ──────────────────────────────────────────────────────────────
// One fact per tile: what it is (top), the number (bottom), one line of
// context. Colour sits only in the small icon.

class _BentoTile extends StatelessWidget {
  const _BentoTile({
    required this.icon,
    required this.accent,
    required this.label,
    required this.value,
    this.unit,
    this.sub,
    this.check = false,
    this.corner,
    this.side,
    this.onTap,
  });

  final IconData icon;
  final Color accent;
  final String label;
  final String value;
  final String? unit;
  final String? sub;
  final bool check;

  /// A small live picture in the top corner, in place of the chevron.
  final Widget? corner;

  /// A picture beside the words, for a full-width tile. Decoration: the
  /// words carry it all, and it gives way at large text.
  final Widget? side;
  final VoidCallback? onTap;

  static const double minHeight = 132;

  @override
  Widget build(BuildContext context) {
    final spoken = '$label. $value${unit == null ? '' : ' $unit'}.${sub == null ? '' : ' $sub.'}';
    final valueStyle = KText.numMedium.copyWith(fontSize: 26, fontWeight: FontWeight.w600, letterSpacing: -0.9);
    final picture = MediaQuery.textScalerOf(context).scale(26) / 26 > 1.35 ? null : side;
    // spaceBetween rather than a Spacer: the row measures each tile at its
    // natural height first, then stretches the shorter one.
    final words = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              // The icon sits in a small recessed well, so a tile reads by
              // shape and shade before its colour.
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  gradient: KShade.sunken(KColor.card),
                  shape: BoxShape.circle,
                  border: Border.all(color: KColor.hairline),
                ),
                child: Icon(icon, size: 14, color: accent),
              ),
              const SizedBox(width: 8),
              // Labels, values and context wrap at large text sizes; the row
              // grows both tiles to the taller one.
              Expanded(
                child: Text(
                  label,
                  style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary),
                ),
              ),
              if (corner != null)
                corner!
              else if (picture == null)
                if (check)
                  Icon(Icons.check_circle_rounded, size: 16, color: KColor.green)
                else if (onTap != null)
                  Icon(Icons.chevron_right_rounded, size: 18, color: KColor.textMuted),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: KSpacing.md),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  // Numbers roll when they change; words just change (and
                  // wrap, like "Pick a split" at a large text size).
                  if (KRollingNumber.isRollable(value))
                    KRollingNumber(value, style: valueStyle, alignment: AlignmentDirectional.centerStart)
                  else
                    Flexible(child: Text(value, style: valueStyle)),
                  if (unit != null)
                    Flexible(
                      child: Text(
                        ' $unit',
                        style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted),
                      ),
                    ),
                ],
              ),
              if (sub != null) ...[
                const SizedBox(height: 3),
                Text(
                  sub!,
                  style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted),
                ),
              ],
            ],
          ),
        ],
    );
    final body = Container(
      constraints: BoxConstraints(minHeight: side == null ? minHeight : 116),
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, 14, KSpacing.md, KSpacing.lg),
      decoration: KShade.surface(KRadius.lg),
      child: picture == null
          ? words
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: words),
                  const SizedBox(width: KSpacing.sm),
                  Center(child: picture),
                  Center(
                    child: check
                        ? Icon(Icons.check_circle_rounded, size: 18, color: KColor.green)
                        : Icon(Icons.chevron_right_rounded, size: 20, color: KColor.textMuted),
                  ),
                ],
              ),
            ),
    );
    if (onTap == null) {
      return Semantics(label: spoken, child: ExcludeSemantics(child: body));
    }
    // A tile opens its card: navigation, so no haptic.
    return Pressable(
      onTap: onTap,
      scale: 0.97,
      borderRadius: KRadius.lg,
      semanticLabel: spoken,
      child: body,
    );
  }
}

/// The fasting tile follows the fast live and opens the full timer card.
class _FastingTile extends StatefulWidget {
  const _FastingTile();

  @override
  State<_FastingTile> createState() => _FastingTileState();
}

class _FastingTileState extends State<_FastingTile> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    FastingService.instance.state.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    FastingService.instance.state.removeListener(_sync);
    _ticker?.cancel();
    super.dispose();
  }

  void _sync() {
    final running = FastingService.instance.state.value.active != null;
    if (running && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running) {
      _ticker?.cancel();
      _ticker = null;
    }
    if (mounted) setState(() {});
  }

  static String _hm(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m';
  }

  void _open() => showKSheet<void>(
        context: context,
        builder: (_) => const _BentoSheet(title: 'Fasting', child: FastingCard()),
      );

  @override
  Widget build(BuildContext context) {
    final st = FastingService.instance.state.value;
    final a = st.active;
    if (a == null) {
      final planned = st.scheduled;
      return _BentoTile(
        icon: Icons.timer_outlined,
        accent: KColor.ink,
        label: 'Fasting',
        value: planned != null ? 'Planned' : 'Start',
        sub: planned != null ? planned.preset.label : '16:8, a vrat or a roza',
        onTap: _open,
      );
    }
    final status = FastStatus(a, DateTime.now());
    return _BentoTile(
      icon: Icons.timer_outlined,
      accent: KColor.ink,
      label: a.preset.label,
      value: status.goalReached ? 'Done' : _hm(status.remaining),
      unit: status.goalReached ? null : 'left',
      sub: '${_hm(status.elapsed)} in',
      corner: FastDial(start: a.startedAt, end: a.plannedEnd, now: DateTime.now(), size: 52, stroke: 6),
      onTap: _open,
    );
  }
}

/// A sheet that hosts a full card opened from a tile.
class _BentoSheet extends StatelessWidget {
  const _BentoSheet({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, KSpacing.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Center(child: KDragHandle()),
            const SizedBox(height: KSpacing.md),
            Text(title, style: KText.h2),
            const SizedBox(height: KSpacing.lg),
            child,
          ],
        ),
      ),
    );
  }
}


/// One meal on the dashboard: its name and totals, then what was in it.
class _MealGroupRow extends StatelessWidget {
  const _MealGroupRow({required this.section, required this.entries});
  final MealSection section;
  final List<MealEntry> entries;

  @override
  Widget build(BuildContext context) {
    final kcal = entries.fold<int>(0, (s, e) => s + e.calMid.round());
    final pro = entries.fold<int>(0, (s, e) => s + e.result.protein.mid.round());
    final what = entries
        .map((e) => (e.finalSavedInput.trim().isNotEmpty ? e.finalSavedInput : e.rawInput).trim())
        .where((t) => t.isNotEmpty)
        .join(', ');
    // The total rolls to its new value when a meal joins the group.
    final totals = [
      Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          KRollingNumber.int(kcal, style: KText.numSmall.copyWith(fontSize: 15)),
          Text(' kcal', style: KText.caption.copyWith(color: KColor.textMuted)),
        ],
      ),
      const SizedBox(height: 3),
      Text(
        '$pro g protein',
        style: KText.caption.copyWith(fontSize: 12, color: KColor.protein),
      ),
    ];
    // At large text sizes the totals sit under the foods instead of beside
    // them, so neither column is squeezed.
    final big = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.5;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Where in the day this meal sat, drawn on the day's arc.
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: KMealMark(section, size: 20),
          ),
          const SizedBox(width: KSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(section.displayName, style: KText.h3),
                const SizedBox(height: 2),
                // Everything that was eaten, in full.
                Text(
                  what,
                  style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted),
                ),
                if (big) ...[const SizedBox(height: KSpacing.sm), ...totals],
              ],
            ),
          ),
          if (!big) ...[
            const SizedBox(width: KSpacing.md),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: totals),
          ],
        ],
      ),
    );
  }
}

