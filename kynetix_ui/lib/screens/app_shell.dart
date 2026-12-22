import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'birthday_screen.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_theme.dart';
import '../ui/k_toast.dart';
import '../models/workout_session.dart';
import '../models/workout_split.dart';
import '../services/workout_service.dart';
import 'dashboard_screen.dart';
import 'workout_screen.dart';
import 'workout_session_screen.dart';
import 'ai_coach_screen.dart';
import 'profile_tab.dart';
import '../widgets/k_avatar.dart';
import '../services/analytics_service.dart';
import '../config/distribution.dart';
import '../widgets/update_sheet.dart';
import '../services/play_update_service.dart';
import 'auth_gate.dart' show introRevealed;

// ─── AppShell ─────────────────────────────────────────────────────────────────

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static AppShellState? of(BuildContext context) =>
      context.findAncestorStateOfType<AppShellState>();

  /// The Nutrition tab's primary action ("Add meal"), registered by the
  /// dashboard. The dock shows it as a round ink button beside the pill, so it
  /// never floats over content.
  static final addMealAction = ValueNotifier<VoidCallback?>(null);

  /// The open tab: 0 Nutrition, 1 Train, 2 Kyno, 3 Profile. Tabs listen to
  /// refresh when they come back into view.
  static final currentTab = ValueNotifier<int>(0);

  /// Fired when an already-active tab is re-tapped by the user.
  /// Carries the re-selected tab index (0: Nutrition, 1: Train, 2: Kyno, 3: Profile).
  static final tabReselected = ValueNotifier<int>(-1);

  /// Scrolls [controller] to top (with haptic feedback) when already scrolled
  /// past offset 0, collapsing instantly when reduced motion is active.
  static void scrollControllerToTop(
    BuildContext context,
    ScrollController controller,
  ) {
    if (!controller.hasClients ||
        controller.positions.length != 1 ||
        controller.offset <= 0) {
      return;
    }
    KHaptics.select();
    // Programmatic scroll is an occasional surface: within 300 ms, eased
    // out so it answers at once and lands softly.
    final d = KMotion.of(context, KMotion.standard);
    if (d == Duration.zero) {
      controller.jumpTo(0);
    } else {
      controller.animateTo(0, duration: d, curve: KMotion.easeOut);
    }
  }

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> {
  int _tab = 0;
  static const _channel = MethodChannel('com.kynetix.app/widget');
  static AppShellState? _handlerOwner;

  @override
  void initState() {
    super.initState();
    _handlerOwner = this;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onAction') {
        _handleWidgetAction(call.arguments as String?);
      }
    });
    _checkPendingAction();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppShell.currentTab.value = _tab;
      _checkAndShowResumeDialog();
    });
    _celebrateAfterIntro();
    _promptUpdateAfterIntro();
    // Back from the background: a Play download may have finished meanwhile.
    _lifecycle = AppLifecycleListener(onResume: () {
      if (!kSideload) PlayUpdateService.instance.run(onReady: _offerRestart, minGap: const Duration(minutes: 30));
    });
  }

  AppLifecycleListener? _lifecycle;

  /// A Play update has downloaded: restarting installs it.
  void _offerRestart() {
    if (!mounted) return;
    showKToast(
      context,
      'The new version of Kynetix is ready.',
      actionLabel: 'Restart',
      onAction: PlayUpdateService.instance.restart,
      duration: const Duration(seconds: 12),
    );
  }

  /// Birthday party (once a year), after the intro has lifted so it isn't
  /// hidden behind the logo animation.
  void _celebrateAfterIntro() {
    void go() {
      if (!introRevealed.value) return;
      introRevealed.removeListener(go);
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (mounted) BirthdayService.maybeCelebrate(context).ignore();
      });
    }

    introRevealed.addListener(go);
    go();
  }

  /// Once the intro has lifted and the app has settled, look for a newer
  /// version: website builds ask version.json (at most every 12 h), Play
  /// builds ask Google Play (only when Play installed the app).
  void _promptUpdateAfterIntro() {
    void go() {
      if (!introRevealed.value) return;
      introRevealed.removeListener(go);
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        if (kSideload) {
          maybePromptUpdate(context);
        } else {
          PlayUpdateService.instance.run(onReady: _offerRestart);
        }
      });
    }

    introRevealed.addListener(go);
    go();
  }

  void _expandDock() {
    _dockRule.reset();
    _compact.value = false;
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _coverAnim?.removeStatusListener(_onCovered);
    _compact.dispose();
    // The handler captures this state. A replacement shell can mount before
    // this one is disposed, so only clear it if no newer shell took over.
    if (identical(_handlerOwner, this)) {
      _channel.setMethodCallHandler(null);
      _handlerOwner = null;
    }
    super.dispose();
  }

  void _checkAndShowResumeDialog() async {
    final service = WorkoutService.instance;
    if (service.draftSession == null) return;

    final draft = service.draftSession!;
    final startedAt = service.draftStartedAt ?? draft.date;
    final duration = DateTime.now().difference(startedAt);
    final totalSets = draft.totalSets;
    final totalVolume = draft.totalWorkingVolume;

    final performed = draft.entries
        .where((e) => !e.isSkipped && e.sets.isNotEmpty)
        .map((e) => e.exercise.name)
        .toList();
    final skipped = draft.entries
        .where((e) => e.isSkipped)
        .map((e) => e.exercise.name)
        .toList();
    final added = draft.entries
        .where((e) => e.isTemporaryAddition)
        .map((e) => e.exercise.name)
        .toList();

    final prefs = await SharedPreferences.getInstance();
    final recoveryJson = prefs.getString(WorkoutService.instance.recoveryPrefKey);
    String lastActiveName = 'None';
    if (recoveryJson != null) {
      try {
        final data = jsonDecode(recoveryJson) as Map<String, dynamic>;
        final lastIdx = data['selectedIndex'] as int? ?? 0;
        if (lastIdx >= 0 && lastIdx < draft.entries.length) {
          lastActiveName = draft.entries[lastIdx].exercise.name;
        }
      } catch (_) {}
    }

    if (!mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: KColor.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: KRadius.xl,
            side: BorderSide(
              color: KColor.isDark
                  ? KColor.fg.withValues(alpha: 0.08)
                  : KColor.border,
            ),
          ),
          titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
          contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
          actionsPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          title: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: KColor.ink.withValues(
                    alpha: KColor.isDark ? 0.10 : 0.07,
                  ),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.fitness_center_rounded,
                  color: KColor.ink,
                  size: 16,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text('You left a workout open', style: KText.h2)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '"${draft.splitDayName}" is right where you left it.',
                  style: KText.bodyMedium,
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                  // A recessed tray in the dialog, shaded under its lip.
                  decoration: BoxDecoration(
                    gradient: KShade.sunken(KShade.well),
                    borderRadius: KRadius.md,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildRecoveryStatRow(
                        'Started',
                        '${duration.inHours}h ${duration.inMinutes % 60}m ago (${startedAt.hour.toString().padLeft(2, '0')}:${startedAt.minute.toString().padLeft(2, '0')})',
                      ),
                      _buildRecoveryStatRow('Total sets', '$totalSets logged'),
                      _buildRecoveryStatRow(
                        'Total volume',
                        '${totalVolume.toStringAsFixed(0)} kg',
                      ),
                      _buildRecoveryStatRow('Last active', lastActiveName),
                    ],
                  ),
                ),
                if (performed.isNotEmpty)
                  _buildRecoveryListRow('Performed', performed.join(', ')),
                if (skipped.isNotEmpty)
                  _buildRecoveryListRow('Skipped', skipped.join(', ')),
                if (added.isNotEmpty)
                  _buildRecoveryListRow('Added', added.join(', ')),

                const SizedBox(height: 16),
                Text(
                  'Pick up where you left off, or wrap it up.',
                  style: KText.caption.copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actionsOverflowButtonSpacing: 8,
          actions: [
            KButton(
              label: 'Resume workout',
              icon: Icons.play_arrow_rounded,
              width: double.infinity,
              onTap: () {
                Navigator.pop(ctx);
                switchToTab(1);
                Future.delayed(const Duration(milliseconds: 100), () {
                  _resumeWorkoutDirectly(draft);
                });
              },
            ),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _finishWorkoutDirectly(draft, WorkoutStatus.completed);
                },
                style: _secondaryStyle(),
                icon: Icon(Icons.check_rounded, size: 18, color: KColor.green),
                label: const Text('Finish workout'),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _finishWorkoutDirectly(draft, WorkoutStatus.partial);
                },
                style: _secondaryStyle(),
                icon: Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: KColor.warning,
                ),
                label: const Text('Save as partial'),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: () async {
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (confirmCtx) {
                      return AlertDialog(
                        backgroundColor: KColor.surface,
                        surfaceTintColor: Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: KRadius.xl,
                          side: BorderSide(
                            color: KColor.isDark
                                ? KColor.fg.withValues(alpha: 0.08)
                                : KColor.border,
                          ),
                        ),
                        title: Text('Discard this workout?', style: KText.h2),
                        content: Text(
                          'This deletes the draft and every set in it. This can\'t be undone.',
                          style: KText.body.copyWith(
                            color: KColor.textSecondary,
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(confirmCtx, false),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(64, 48),
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(
                                fontFamily: KText.family,
                                color: KColor.textSecondary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(confirmCtx, true),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(64, 48),
                            ),
                            child: Text(
                              'Discard',
                              style: TextStyle(
                                fontFamily: KText.family,
                                color: KColor.danger,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );

                  if (confirm == true) {
                    if (ctx.mounted) Navigator.pop(ctx);
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.remove(WorkoutService.instance.recoveryPrefKey);
                    await service.clearDraftSession();
                  }
                },
                style: TextButton.styleFrom(
                  foregroundColor: KColor.danger,
                  minimumSize: const Size.fromHeight(48),
                  textStyle: TextStyle(
                    fontFamily: KText.family,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: const Icon(Icons.delete_forever_rounded, size: 18),
                label: const Text('Discard workout'),
              ),
            ),
          ],
        );
      },
    );
  }

  ButtonStyle _secondaryStyle() => OutlinedButton.styleFrom(
    foregroundColor: KColor.textPrimary,
    minimumSize: const Size.fromHeight(52),
    side: BorderSide(
      color: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.2),
    ),
    shape: const StadiumBorder(),
    textStyle: TextStyle(
      fontFamily: KText.family,
      fontSize: 15,
      fontWeight: FontWeight.w600,
    ),
  );

  Widget _buildRecoveryStatRow(String label, String val) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: KText.caption.copyWith(
              color: KColor.textMuted,
              fontSize: 13,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              val,
              textAlign: TextAlign.right,
              style: KText.numSmall.copyWith(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecoveryListRow(String label, String items) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: KText.caption.copyWith(
              color: KColor.textMuted,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            items,
            style: KText.caption.copyWith(
              color: KColor.textSecondary,
              fontSize: 13,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Future<void> _resumeWorkoutDirectly(WorkoutSession draft) async {
    final service = WorkoutService.instance;
    final splitDay = service.split.days.firstWhere(
      (d) => d.name == draft.splitDayName,
      orElse: () => SplitDay(
        name: draft.splitDayName,
        weekday: draft.splitDayWeekday ?? 0,
        exercises: draft.entries.map((e) => e.exercise).toList(),
      ),
    );

    final prev = service.lastSessionFor(splitDay.name);

    // Runs after a short delay from the resume dialog: the shell may be gone
    // (e.g. signed out) by then.
    if (!mounted) return;
    // A session closes with an X, so it rises like the other full-screen
    // layers instead of pushing in sideways.
    await Navigator.of(context).push(
      kRiseRoute<void>(
        builder: (_) => WorkoutSessionScreen(
          splitDay: splitDay,
          date: draft.date,
          previousSession: prev,
          wasManuallySelected: draft.wasManuallySelected,
          draftSession: draft,
        ),
        fullscreenDialog: true,
      ),
    );
  }

  Future<void> _finishWorkoutDirectly(
    WorkoutSession draft,
    WorkoutStatus status,
  ) async {
    final service = WorkoutService.instance;
    final entries = draft.entries;

    final session = WorkoutSession(
      id: WorkoutService.finishedIdFor(draft.id),
      date: draft.date,
      splitDayName: draft.splitDayName,
      splitDayWeekday: draft.splitDayWeekday,
      wasManuallySelected: draft.wasManuallySelected,
      entries: entries,
      notes: draft.notes,
      durationMinutes: DateTime.now()
          .difference(service.draftStartedAt ?? draft.date)
          .inMinutes,
      status: status,
      plannedExercises: service.split
          .dayFor(draft.splitDayWeekday ?? 0)
          ?.exercises,
    );

    await service.saveSession(session);
    AnalyticsService.instance.track('workout_finished', {'sets': session.totalSets, 'duration_min': session.durationMinutes, 'from_draft': true});

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(WorkoutService.instance.recoveryPrefKey);
    await service.clearDraftSession();

    if (mounted) {
      showKToast(
        context,
        status == WorkoutStatus.partial
            ? 'Saved as partial. Every set still counts.'
            : 'Workout saved. Solid session.',
        kind: KToastKind.success,
      );
    }
  }

  Future<void> _checkPendingAction() async {
    try {
      final action = await _channel.invokeMethod<String>('getPendingAction');
      _handleWidgetAction(action);
    } catch (e) {
      debugPrint('[AppShell] Error checking pending action: $e');
    }
  }

  /// Home-screen widget taps: open Nutrition, or open it with the
  /// "Log a meal" sheet up.
  void _handleWidgetAction(String? action) {
    if (action != 'open_nutrition' && action != 'log_meal') return;
    switchToTab(0);
    if (action != 'log_meal') return;
    // On a cold start the dashboard registers its action after it mounts.
    final ready = AppShell.addMealAction.value;
    if (ready != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => AppShell.addMealAction.value?.call());
      return;
    }
    void once() {
      final cb = AppShell.addMealAction.value;
      if (cb == null) return;
      AppShell.addMealAction.removeListener(once);
      WidgetsBinding.instance.addPostFrameCallback((_) => cb());
    }
    AppShell.addMealAction.addListener(once);
  }

  void switchToTab(int index) {
    if (!mounted) return;
    if (index == _tab) {
      _expandDock();
      AppShell.tabReselected.value = -1;
      AppShell.tabReselected.value = index;
      return;
    }
    KHaptics.select();
    _expandDock();
    setState(() => _tab = index);
    AppShell.currentTab.value = index;
    AnalyticsService.instance.track('screen_view', {'tab': const ['nutrition', 'train', 'kyno', 'profile'][index.clamp(0, 3)]});
  }

  // ── The island follows the scroll ─────────────────────────────────────────
  // Scrolling down a tab shrinks the dock to the open tab; scrolling up, or
  // reaching the top, grows it back. Only vertical scrolls of the page itself
  // count (not horizontal strips or nested lists). The thresholds are
  // distances travelled since the scroll last changed direction (16 px down
  // to shrink, 12 px up to grow), never per-update deltas, so a 144 Hz phone
  // (smaller steps per frame) behaves exactly like a 60 Hz one. Reduced
  // motion keeps the full dock: nothing changes size under the content.

  // A notifier, not State: a threshold crossing rebuilds only the dock, never
  // the shell, the aurora or the tabs. ValueNotifier ignores same-value sets,
  // so scroll updates that don't cross a threshold cost nothing.
  final _compact = ValueNotifier<bool>(false);
  final _dockRule = DockScrollRule();

  // Another screen on top (a pushed page or sheet) owns the scroll; its
  // movement, or the dashboard settling underneath it, must not shrink the
  // dock. Coming back always shows the full dock.
  Animation<double>? _coverAnim;

  void _onCovered(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _expandDock();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final anim = ModalRoute.of(context)?.secondaryAnimation;
    if (!identical(anim, _coverAnim)) {
      _coverAnim?.removeStatusListener(_onCovered);
      _coverAnim = anim?..addStatusListener(_onCovered);
    }
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical || n is! ScrollUpdateNotification) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (KMotion.reduced(context)) {
      _compact.value = false;
      return false;
    }
    _compact.value = _dockRule.next(
      compact: _compact.value,
      delta: n.scrollDelta ?? 0,
      pixels: n.metrics.pixels,
    );
    return false;
  }

  // Kyno is the real coach (model + the app's brief), with the on-device
  // reader as its offline fallback.
  static final _pages = [
    const DashboardScreen(),
    const WorkoutScreen(),
    AiCoachScreen.tab(),
    const ProfileTab(),
  ];

  static const _tones = [KTone.fuel, KTone.train, KTone.kyno, KTone.neutral];

  @override
  Widget build(BuildContext context) {
    return KAurora(
      tone: _tones[_tab],
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Content scrolls beneath the floating glass dock; Scaffold adds the
        // dock height to the body's MediaQuery bottom padding.
        extendBody: true,
        body: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: _FadeThroughTabs(
            index: _tab,
            // Each tab keeps its own world, whichever one is showing.
            children: [
              for (var i = 0; i < _pages.length; i++) KToneScope(tone: _tones[i], child: _pages[i]),
            ],
          ),
        ),
        // Own layer: the dock's morph and press feedback never repaint the
        // tab content scrolling beneath it.
        bottomNavigationBar: RepaintBoundary(
          child: ValueListenableBuilder<VoidCallback?>(
            valueListenable: AppShell.addMealAction,
            builder: (context, addMeal, _) => ValueListenableBuilder<bool>(
              valueListenable: _compact,
              builder: (context, compact, _) => _KDock(
                currentIndex: _tab,
                onTap: switchToTab,
                compact: compact,
                onExpand: _expandDock,
                action: _tab == 0 ? addMeal : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// When the dock shrinks to the open tab. Thresholds are distances scrolled
/// since the last change of direction, never one update's delta: per-frame
/// deltas shrink as the refresh rate rises (a 6 px-per-update rule needed
/// ~860 px/s at 144 Hz but ~360 px/s at 60 Hz).
@visibleForTesting
class DockScrollRule {
  /// Scrolled this far toward the end of the page in one direction: shrink.
  static const double shrinkAfter = 16;

  /// Scrolled this far back toward the top in one direction: grow.
  static const double growAfter = 12;

  /// Near the top of the page the dock is always full.
  static const double topZone = 80;

  // Signed distance since the last change of direction (positive = down).
  double _run = 0;

  /// Forget the current run (the dock was expanded another way).
  void reset() => _run = 0;

  /// The dock's state after one scroll update of [delta] px that left the
  /// page at [pixels]; [compact] is the state before it.
  bool next({required bool compact, required double delta, required double pixels}) {
    if (delta == 0) return compact;
    _run = (delta > 0) == (_run > 0) ? _run + delta : delta;
    if (pixels < topZone) return false;
    if (_run >= shrinkAfter) return true;
    if (_run <= -growAfter) return false;
    return compact;
  }
}

// ─── _FadeThroughTabs ─────────────────────────────────────────────────────────
// IndexedStack semantics (every tab keeps its state) with a short cross-fade
// between tabs (KMotion.tab, opacity only, no delay): switching tabs happens
// all day, so it barely animates. The old tab is gone in the first ~45%.
// Inactive tabs are offstage with tickers muted, so their animations don't
// run in the background.
//
// Cost: the transitions are FadeTransitions driven straight by the
// controller, so a frame only updates an opacity over each tab's cached
// RepaintBoundary. Nothing rebuilds per frame; the tree only rebuilds when
// a switch starts and when it ends.

/// The shell's tab stack on its own, for widget tests.
@visibleForTesting
Widget debugShellTabs({required int index, required List<Widget> children}) =>
    _FadeThroughTabs(index: index, children: children);

class _FadeThroughTabs extends StatefulWidget {
  const _FadeThroughTabs({required this.index, required this.children});
  final int index;
  final List<Widget> children;

  @override
  State<_FadeThroughTabs> createState() => _FadeThroughTabsState();
}

class _FadeThroughTabsState extends State<_FadeThroughTabs>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: KMotion.tab,
    value: 1,
  )..addStatusListener(_onStatus);

  // The incoming tab: fades in at once. No scale, no delay.
  late final Animation<double> _inOpacity = _ctrl.drive(CurveTween(curve: KMotion.easeOut));

  // The outgoing tab: gone in the first ~45%, so the two never read as a
  // double exposure. Starts from whatever opacity it had (a switch can
  // interrupt a switch).
  static const _outFade = Interval(0, 0.45, curve: KMotion.easeOut);
  Animation<double> _outOpacity = kAlwaysDismissedAnimation;

  int _prev = -1;

  void _onStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed && _prev != -1 && mounted) {
      setState(() => _prev = -1);
    }
  }

  @override
  void didUpdateWidget(covariant _FadeThroughTabs old) {
    super.didUpdateWidget(old);
    if (old.index == widget.index) return;
    if (KMotion.reduced(context)) {
      _prev = -1;
      _ctrl.value = 1;
      return;
    }
    final from = _inOpacity.value;
    _prev = old.index;
    _outOpacity = _ctrl.drive(
      Tween(begin: from, end: 0.0).chain(CurveTween(curve: _outFade)),
    );
    _ctrl.duration = KMotion.tab;
    _ctrl.forward(from: 0);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          _layer(i, widget.children[i]),
      ],
    );
  }

  Widget _layer(int i, Widget child) {
    final active = i == widget.index;
    final leaving = i == _prev;
    // The same widget shape for every role, so a tab's state is never
    // remounted when it changes role.
    return Offstage(
      offstage: !(active || leaving),
      child: TickerMode(
        enabled: active,
        child: IgnorePointer(
          ignoring: !active,
          child: ExcludeSemantics(
            excluding: !active,
            child: FadeTransition(
              opacity: active
                  ? _inOpacity
                  : (leaving ? _outOpacity : kAlwaysDismissedAnimation),
              // Each tab paints into its own layer, so the fade only
              // re-composites it, and repaints inside one tab never dirty
              // the shell.
              child: RepaintBoundary(child: child),
            ),
          ),
        ),
      ),
    );
  }
}

// ─── _KDock ───────────────────────────────────────────────────────────────────
// A floating island at the bottom, after the iOS 26 tab bar: one capsule with
// the four places. The open tab is a solid ink pill with its name; the others
// are icons. Scrolling down shrinks the island to just the open tab, so the
// content gets the screen; scrolling up (or a tap) grows it back. The round
// "+" beside it is the Nutrition tab's action and slides away elsewhere.
//
// Smoothness: the whole bar is one layout computed every frame from three
// eased values (which tab, how shrunk, whether "+" is there) and the
// capsule's actual width. Nothing animates on its own clock, so the pill,
// the icons, the label and the capsule edge can never drift apart. Fades are
// folded into colour alpha (no Opacity layers), and the width is measured
// once outside the animation, not re-laid out by a LayoutBuilder per frame.

/// The dock on its own, for widget tests (text scale, layout, semantics).
@visibleForTesting
Widget debugShellDock({
  required int currentIndex,
  ValueChanged<int>? onTap,
  bool compact = false,
  VoidCallback? action,
}) =>
    _KDock(
      currentIndex: currentIndex,
      onTap: onTap ?? (_) {},
      compact: compact,
      onExpand: () {},
      action: action,
    );

class _KDock extends StatefulWidget {
  const _KDock({
    required this.currentIndex,
    required this.onTap,
    required this.compact,
    required this.onExpand,
    this.action,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;

  /// Shrunk to the open tab while the content scrolls down.
  final bool compact;
  final VoidCallback onExpand;

  /// Optional primary action shown as a round button right of the island.
  final VoidCallback? action;

  @override
  State<_KDock> createState() => _KDockState();

  static const _items = [
    _NavItemData(icon: KIcons.plate, label: 'Nutrition'),
    _NavItemData(icon: KIcons.train, label: 'Train'),
    _NavItemData(icon: KIcons.kyno, label: 'Kyno', kind: _NavKind.kyno),
    _NavItemData(icon: Icons.person_rounded, label: 'Profile', kind: _NavKind.avatar),
  ];

  static const _height = 64.0;
  static const _inset = 6.0;
  static const _iconSlot = 54.0;
  static const _actionGap = 10.0;
  static const _compactWidth = _iconSlot + _inset * 2 + 6;

  /// Icon and name sit this far inside the open tab's pill when there is
  /// room; on a tight island the padding gives way before the name does.
  static const _labelPad = 6.0;

  /// Space between a tab's icon and its name.
  static const _labelGap = 8.0;

  /// Icon slots never get narrower than the 48dp tap floor to make room
  /// for a long name (unless the screen already made them narrower).
  static const _minSlot = 48.0;

  /// The name on the open tab's pill. The tab item and the layout's
  /// measurement both read it, so they always agree.
  static TextStyle labelStyle(Color color) => TextStyle(
        fontFamily: KText.family,
        color: color,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      );

  static double _glyphWidth(_NavItemData item) => item.kind == _NavKind.avatar ? 32 : 22;

  /// How much of tab [i]'s name shows when it is [f] open. The tab being
  /// left lets go of its name early, the tab being opened unrolls its name
  /// over the last stretch, so mid-slide the pill only carries an icon and
  /// two half names never share it.
  static double _reveal(double f, bool arriving) {
    final t = arriving ? (f - 0.45) / 0.55 : (f - 0.7) / 0.3;
    final c = t.clamp(0.0, 1.0);
    return c * c * (3 - 2 * c);
  }

  /// Icon slot width and the narrowest an icon slot may get for a long name,
  /// for an island whose inside is [inner] wide.
  static (double, double) _slots(double inner, int n) {
    // Inactive icon slots leave the open tab's pill at least 100dp on
    // compact (360dp) screens.
    final slot = ((inner - 100.0) / (n - 1)).clamp(42.0, _iconSlot);
    return (slot, math.min(slot, _minSlot));
  }

  /// One frame of the bar for the eased values [sel] (fractional tab),
  /// [shrink] (0 full, 1 compact) and [act] (0 no "+", 1 "+" shown), with
  /// each tab's measured name in [labels].
  Widget _frame(double maxW, double sel, double shrink, double act, List<Size> labels) {
    final n = _items.length;
    final actionGap = maxW < 320 ? 8.0 : _actionGap;
    final full = maxW - act * (_height + actionGap);
    final capW = full + (_compactWidth - full) * shrink;
    final capLeft = (full - capW) / 2 * shrink;
    final inner = capW - _inset * 2;
    final open = sel.round().clamp(0, n - 1);

    // How "open" each tab is right now: 1 for the tab the pill sits on,
    // shared between two neighbours while it slides.
    final f = [for (var i = 0; i < n; i++) (1 - (i - sel).abs()).clamp(0.0, 1.0)];

    // Whether each name fits on its pill, judged at rest with the "+" the
    // bar is heading to (not mid-slide, so a name never flickers): the pill
    // may grow until the other icons reach their tap floor, and the name's
    // line must fit the pill's height.
    final restInner = maxW - (action == null ? 0 : _height + actionGap) - _inset * 2;
    final (_, restMin) = _slots(restInner, n);
    final need = <double>[];
    final fits = <bool>[];
    for (var i = 0; i < n; i++) {
      final glyph = _glyphWidth(_items[i]);
      final content = glyph + _labelGap + labels[i].width;
      final ok = content <= restInner - restMin * (n - 1) + 0.5 &&
          labels[i].height <= _height - _inset * 2;
      fits.add(ok);
      need.add((ok ? content : glyph) + _labelPad * 2);
    }

    // The open pill takes what its name needs, never less than the usual
    // share; the icon slots split the rest equally.
    final (baseSlot, minSlot) = _slots(inner, n);
    final baseSel = inner - baseSlot * (n - 1);
    final maxSel = inner - minSlot * (n - 1);
    var selFull = 0.0;
    for (var i = 0; i < n; i++) {
      selFull += need[i].clamp(baseSel, maxSel) * f[i];
    }
    final slotW = (inner - selFull) / (n - 1);

    final widths = <double>[];
    for (var i = 0; i < n; i++) {
      final expanded = slotW + (selFull - slotW) * f[i];
      final compactW = i == open ? inner : 0.0;
      widths.add(expanded + (compactW - expanded) * shrink);
    }
    final lefts = <double>[];
    var x = _inset;
    for (final w in widths) {
      lefts.add(x);
      x += w;
    }
    // The pill follows the open tab's slot, gliding between neighbours.
    var pillL = 0.0;
    var pillW = 0.0;
    for (var i = 0; i < n; i++) {
      pillL += lefts[i] * f[i];
      pillW += widths[i] * f[i];
    }

    final dark = KColor.isDark;
    final iconsFade = (1 - shrink).clamp(0.0, 1.0);
    final a = act.clamp(0.0, 1.0);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: capLeft,
          top: 0,
          bottom: 0,
          width: capW,
          child: GestureDetector(
            // A tap anywhere on the shrunk island grows it back.
            onTap: shrink > 0.5 ? onExpand : null,
            behavior: HitTestBehavior.opaque,
            child: CustomPaint(
              // Carbon: the island's machined top rim, as on cards.
              foregroundPainter: dark ? KRimPainter(radius: KRadius.pill, alpha: 0.06) : null,
              child: DecoratedBox(
              // The island floats above the page: lit along its top,
              // settling into a long soft shadow.
              decoration: BoxDecoration(
                borderRadius: KRadius.pill,
                gradient: KShade.raised(dark ? KColor.cardHigh : KColor.card),
                border: Border.all(color: KColor.border),
                boxShadow: KShadow.float,
              ),
              child: ClipRRect(
                borderRadius: KRadius.pill,
                child: Stack(
                  children: [
                    Positioned(
                      key: const ValueKey('dock-pill'),
                      left: pillL,
                      top: _inset,
                      bottom: _inset,
                      width: pillW,
                      child: DecoratedBox(
                        // The open tab: a convex ink pill pressed onto the
                        // island, with a tight shade under it.
                        decoration: BoxDecoration(
                          borderRadius: KRadius.pill,
                          gradient: KShade.convex(KColor.ink),
                          boxShadow: KShadow.lifted,
                        ),
                      ),
                    ),
                    for (var i = 0; i < n; i++)
                      if (widths[i] > 0.5)
                        Positioned(
                          // Keyed: as the island shrinks, tabs drop out of
                          // this list, and without keys the survivors would
                          // be matched by position and their avatar or
                          // Kyno's mark remounted.
                          key: ValueKey('dock-item-$i'),
                          left: lefts[i],
                          top: _inset,
                          bottom: _inset,
                          width: widths[i],
                          child: IgnorePointer(
                            ignoring: shrink > 0.5,
                            child: _NavItem(
                              data: _items[i],
                              selected: i == currentIndex,
                              openness: f[i],
                              // The open tab stays; the others fade with
                              // the shrink, through their colour alpha.
                              fade: i == open ? 1 : iconsFade,
                              labelReveal: fits[i] ? _reveal(f[i], i == currentIndex) * (1 - shrink) : 0,
                              // A name too long for the pill at this text
                              // size shows on a long press instead.
                              nameOnLongPress: !fits[i],
                              onTap: () => onTap(i),
                            ),
                          ),
                        ),
                  ],
                ),
              ),
              ),
            ),
          ),
        ),
        // The "+" slides in from the right edge with the same easing.
        if (act > 0.01)
          Positioned(
            right: -(1 - act) * (_height + 20),
            top: 0,
            bottom: 0,
            width: _height,
            child: _DockAction(onTap: action, fade: a),
          ),
      ],
    );
  }
}

// The pill rides one spring (stiffness 380, damping ratio 0.8, ~320 ms to
// settle) that keeps its velocity when retargeted, like KSegmented's thumb:
// a second tap mid-glide carries on instead of restarting from rest.
class _KDockState extends State<_KDock> with SingleTickerProviderStateMixin {
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 380, ratio: 0.8);
  static const Tolerance _rest = Tolerance(distance: 0.002, velocity: 0.05);

  // Which tab the pill is on, in tab units (fractional mid-glide).
  late final AnimationController _sel;

  @override
  void initState() {
    super.initState();
    _sel = AnimationController.unbounded(vsync: this, value: widget.currentIndex.toDouble());
  }

  @override
  void didUpdateWidget(covariant _KDock old) {
    super.didUpdateWidget(old);
    if (old.currentIndex == widget.currentIndex) return;
    final target = widget.currentIndex.toDouble();
    if (KMotion.reduced(context)) {
      _sel.value = target;
      return;
    }
    // Stops once it is within 0.2% of a tab and slower than 0.05 tabs/s
    // (well under a pixel): no frames are spent creeping the last hair.
    _sel.animateWith(SpringSimulation(_spring, _sel.value, target, _sel.velocity, tolerance: _rest));
  }

  @override
  void dispose() {
    _sel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final bottom = MediaQuery.paddingOf(context).bottom;
    // Content dissolves into the page colour before it reaches the island,
    // so nothing reads through the gaps around the floating chrome.
    final screenW = MediaQuery.sizeOf(context).width;
    final hPad = screenW < 370 ? 12.0 : 20.0;
    // Each tab's name measured once per build at the user's text size (and
    // bold text setting, as Text applies it), never clamped. The layout
    // widens the open pill to fit it, and drops the name to the icon alone
    // only when even that can't fit: nothing is ever cut off.
    final scaler = MediaQuery.textScalerOf(context);
    final base = DefaultTextStyle.of(context).style.merge(_KDock.labelStyle(KColor.textPrimary));
    final style = MediaQuery.boldTextOf(context) ? base.merge(const TextStyle(fontWeight: FontWeight.bold)) : base;
    final labels = <Size>[];
    for (final item in _KDock._items) {
      final tp = TextPainter(
        text: TextSpan(text: item.label, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      labels.add(tp.size);
      tp.dispose();
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KColor.bg.withValues(alpha: 0), KColor.bg.withValues(alpha: 0.85), KColor.bg],
          stops: const [0, 0.45, 1],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(hPad, 16, hPad, bottom + 12),
        child: SizedBox(
          height: _KDock._height,
          child: LayoutBuilder(
            builder: (context, box) => AnimatedBuilder(
              animation: _sel,
              // Shrinking gets out of the content's way at the standard
              // pace; growing back answers a scroll up or a tap faster.
              builder: (context, _) => TweenAnimationBuilder<double>(
                tween: Tween(end: w.compact ? 1 : 0),
                duration: KMotion.of(context, w.compact ? KMotion.standard : KMotion.tab),
                curve: KMotion.easeOut,
                builder: (context, shrink, _) => TweenAnimationBuilder<double>(
                  tween: Tween(end: w.action == null ? 0 : 1),
                  duration: KMotion.of(context, KMotion.standard),
                  curve: KMotion.easeOut,
                  // The spring may pass its target by a hair; the layout
                  // never reads past the first or last tab.
                  builder: (context, act, _) => w._frame(
                    box.maxWidth,
                    _sel.value.clamp(0.0, _KDock._items.length - 1.0),
                    shrink,
                    act,
                    labels,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

}

/// Round ember button beside the island (Nutrition: "Log a meal").
class _DockAction extends StatelessWidget {
  const _DockAction({required this.onTap, required this.fade});
  final VoidCallback? onTap;

  /// 0 gone, 1 fully shown; folded into the fill and glyph alpha.
  final double fade;

  @override
  Widget build(BuildContext context) {
    final tap = onTap;
    return Pressable(
      onTap: tap == null
          ? null
          : () {
              KHaptics.select();
              tap();
            },
      semanticLabel: 'Log a meal',
      scale: 0.92,
      child: DecoratedBox(
        // Convex, floating at the island's height. The fade is folded into
        // the colours so the shadow leaves with the button.
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: KShade.convex(KColor.ember.withValues(alpha: KColor.ember.a * fade)),
          boxShadow: [
            for (final s in KShadow.float) s.copyWith(color: s.color.withValues(alpha: s.color.a * fade)),
          ],
        ),
        child: SizedBox.square(
          dimension: 64,
          child: Icon(
            KIcons.add,
            color: KColor.onAccent.withValues(alpha: KColor.onAccent.a * fade),
            size: 28,
          ),
        ),
      ),
    );
  }
}

enum _NavKind { icon, kyno, avatar }

class _NavItemData {
  final IconData icon;
  final String label;
  final _NavKind kind;
  const _NavItemData({required this.icon, required this.label, this.kind = _NavKind.icon});
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.data,
    required this.selected,
    required this.openness,
    required this.fade,
    required this.labelReveal,
    required this.onTap,
    this.nameOnLongPress = false,
  });

  final _NavItemData data;
  final bool selected;

  /// 0 an icon in the bar, 1 sitting on the ink pill; in between while the
  /// pill slides.
  final double openness;

  /// Overall visibility (0 hidden, 1 shown), folded into colour alpha.
  final double fade;

  /// How much of the label shows (0 none, 1 all).
  final double labelReveal;
  final VoidCallback onTap;

  /// The name doesn't fit the pill at the user's text size, so a long press
  /// shows it in a tooltip, the way platform tab bars do at large sizes.
  final bool nameOnLongPress;

  @override
  Widget build(BuildContext context) {
    final base = Color.lerp(KColor.textSecondary, KColor.onInk, openness)!;
    final color = base.withValues(alpha: base.a * fade);
    final Widget glyph = switch (data.kind) {
      // On screen all day: Kyno hops when its tab opens, and otherwise rests.
      _NavKind.kyno => KynoMark(size: 22, outlined: true, alive: true, idle: false, selected: selected, color: color),
      // A photo can't take a colour, so the avatar alone keeps an Opacity
      // (32 px, and only while the island shrinks). It wears today's rings;
      // const, so the dock's per-frame rebuilds skip it entirely.
      _NavKind.avatar => Opacity(
          opacity: fade,
          child: const KFuelAvatar(size: 32),
        ),
      _NavKind.icon => Icon(data.icon, color: color, size: 22),
    };
    Widget item = Pressable(
      scale: 0.92,
      duration: KMotion.tap,
      onTap: onTap,
      // Mid-slide only: at rest the layout gives the name all the room it
      // needs (or leaves it out), so nothing is ever clipped.
      child: ClipRect(
        child: OverflowBox(
          maxWidth: double.infinity,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                glyph,
                // The name unrolls from the icon as the tab opens: its
                // width and alpha follow the same eased value.
                if (labelReveal > 0.01)
                  ClipRect(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: labelReveal,
                      child: Padding(
                        padding: const EdgeInsets.only(left: _KDock._labelGap),
                        child: Text(
                          data.label,
                          maxLines: 1,
                          softWrap: false,
                          style: _KDock.labelStyle(color.withValues(alpha: color.a * labelReveal)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (nameOnLongPress) {
      item = Tooltip(
        message: data.label,
        triggerMode: TooltipTriggerMode.longPress,
        // The dock's haptics go through KHaptics only.
        enableFeedback: false,
        excludeFromSemantics: true,
        child: item,
      );
    }
    return Semantics(
      button: true,
      selected: selected,
      label: data.label,
      // excludeSemantics drops the Pressable's own tap action, so expose it
      // here: TalkBack and Switch Access must be able to open the tab.
      onTap: onTap,
      excludeSemantics: true,
      child: item,
    );
  }
}
