import 'dart:async';

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import '../config/app_theme.dart';
import '../ui/k_rolling.dart';
import '../ui/k_toast.dart';
import '../data/exercise_classification.dart';
import '../models/exercise_definition.dart';
import '../models/workout_split.dart';
import '../services/exercise_library_service.dart';
import '../services/workout_service.dart';
import '../widgets/exercise_media_widget.dart';
import '../widgets/exercise_picker_sheet.dart';

// ─── Training Onboarding Questionnaire Enums ────────────────────────────────

enum TrainingExperience {
  beginner(
    'Beginner',
    'New to lifting, or coming back after a break.',
    Icons.signal_cellular_alt_1_bar_rounded,
  ),
  intermediate(
    'Intermediate',
    'Lifting steadily for 1-3 years.',
    Icons.signal_cellular_alt_2_bar_rounded,
  ),
  advanced(
    'Advanced',
    '3+ years in. Chasing the small gains now.',
    Icons.signal_cellular_alt_rounded,
  );

  final String label;
  final String description;
  final IconData icon;
  const TrainingExperience(this.label, this.description, this.icon);
}

enum TrainingGoal {
  buildMuscle(
    'Build muscle',
    'More volume, moderate to high reps. Size first.',
    KIcons.upper,
  ),
  buildStrength(
    'Build strength',
    'Heavy compound lifts, lower reps.',
    KIcons.train,
  ),
  loseFat(
    'Lose fat',
    'Keep the muscle, burn more, train denser.',
    KIcons.calories,
  ),
  generalFitness(
    'General fitness',
    'Move well, stay strong, keep your joints happy.',
    KIcons.cardio,
  );

  final String label;
  final String description;
  final IconData icon;
  const TrainingGoal(this.label, this.description, this.icon);
}

// ─── WorkoutSetupScreen ───────────────────────────────────────────────────────

class WorkoutSetupScreen extends StatefulWidget {
  final bool editMode;

  const WorkoutSetupScreen({super.key, this.editMode = false});

  @override
  State<WorkoutSetupScreen> createState() => _WorkoutSetupScreenState();
}

class _WorkoutSetupScreenState extends State<WorkoutSetupScreen> {
  // Steps:
  //   0: Experience Level Selection
  //   1: Training Days Selection
  //   2: Training Goal Selection
  //   3: Split Recommendation Page
  //   4: Customize Day Names & Exercises (was step 1 in legacy code)
  int _step = 0;
  int _activeCustomizingWeekday = 1;

  TrainingExperience _experience = TrainingExperience.intermediate;
  int _daysPerWeek = 4;
  TrainingGoal _goal = TrainingGoal.buildMuscle;

  final Map<int, bool> _selectedDays = {
    1: true,
    2: true,
    3: true,
    4: true,
    5: true,
    6: true,
    7: false,
  };

  final Map<int, TextEditingController> _nameControllers = {};
  final Map<int, List<Exercise>> _dayExercises = {};

  static const _defaultNames = {
    1: 'Chest + Triceps',
    2: 'Back + Biceps',
    3: 'Shoulders',
    4: 'Legs',
    5: 'Push',
    6: 'Pull',
    7: 'Rest Day',
  };

  static const _shortDays = {
    1: 'Mon',
    2: 'Tue',
    3: 'Wed',
    4: 'Thu',
    5: 'Fri',
    6: 'Sat',
    7: 'Sun',
  };

  @override
  void initState() {
    super.initState();
    if (widget.editMode) {
      _step =
          4; // Skip directly to customization step when editing existing split
    }
    _initDefaultFields();
  }

  void _initDefaultFields() {
    final existing = WorkoutService.instance.split;
    for (int wd = 1; wd <= 7; wd++) {
      final existingDay = existing.dayFor(wd);
      final name = existingDay?.name ?? _defaultNames[wd] ?? 'Day $wd';
      _nameControllers[wd] = TextEditingController(text: name);
      _dayExercises[wd] = List.of(
        existingDay?.exercises ??
            exerciseLibraryByDay[_defaultNames[wd] ?? ''] ??
            const [],
      );
      if (widget.editMode) {
        _selectedDays[wd] = existingDay != null && !existingDay.isRestDay;
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _nameControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  int get _trainingDayCount => _selectedDays.values.where((v) => v).length;

  // ── Recommendation Engine ──────────────────────────────────────────────────

  WorkoutSplit _generateRecommendedSplit() {
    final days = List.generate(7, (i) {
      final wd = i + 1;
      return SplitDay(weekday: wd, name: 'Rest Day', exercises: const []);
    });

    final allEx = deduplicatedLibrary;
    Exercise? findEx(String id) => allEx.where((e) => e.id == id).firstOrNull;

    if (_daysPerWeek == 3) {
      final fullBodyEx = [
        findEx('bench_press'),
        findEx('seated_cable_row'),
        findEx('db_shoulder_press'),
        findEx('leg_press'),
        findEx('bb_curl'),
      ].whereType<Exercise>().toList();
      days[0] = SplitDay(
        weekday: 1,
        name: 'Full Body A',
        exercises: fullBodyEx,
      );
      days[2] = SplitDay(
        weekday: 3,
        name: 'Full Body B',
        exercises: fullBodyEx,
      );
      days[4] = SplitDay(
        weekday: 5,
        name: 'Full Body C',
        exercises: fullBodyEx,
      );
    } else if (_daysPerWeek == 4) {
      final upperEx = [
        findEx('bench_press'),
        findEx('lat_pulldown'),
        findEx('db_shoulder_press'),
        findEx('seated_cable_row'),
        findEx('tri_pushdown'),
        findEx('bb_curl'),
      ].whereType<Exercise>().toList();
      final lowerEx = [
        findEx('leg_press'),
        findEx('rdl'),
        findEx('leg_curl'),
        findEx('calf_raise'),
      ].whereType<Exercise>().toList();
      days[0] = SplitDay(weekday: 1, name: 'Upper Day A', exercises: upperEx);
      days[1] = SplitDay(weekday: 2, name: 'Lower Day A', exercises: lowerEx);
      days[3] = SplitDay(weekday: 4, name: 'Upper Day B', exercises: upperEx);
      days[4] = SplitDay(weekday: 5, name: 'Lower Day B', exercises: lowerEx);
    } else if (_daysPerWeek == 5) {
      days[0] = SplitDay(
        weekday: 1,
        name: 'Push',
        exercises: exerciseLibraryByDay['Push']!,
      );
      days[1] = SplitDay(
        weekday: 2,
        name: 'Pull',
        exercises: exerciseLibraryByDay['Pull']!,
      );
      days[2] = SplitDay(
        weekday: 3,
        name: 'Legs',
        exercises: exerciseLibraryByDay['Legs']!,
      );
      final upperEx = [
        findEx('bench_press'),
        findEx('lat_pulldown'),
        findEx('db_shoulder_press'),
        findEx('seated_cable_row'),
      ].whereType<Exercise>().toList();
      final lowerEx = [
        findEx('leg_press'),
        findEx('rdl'),
        findEx('leg_curl'),
      ].whereType<Exercise>().toList();
      days[4] = SplitDay(weekday: 5, name: 'Upper', exercises: upperEx);
      days[5] = SplitDay(weekday: 6, name: 'Lower', exercises: lowerEx);
    } else {
      days[0] = SplitDay(
        weekday: 1,
        name: 'Chest + Triceps',
        exercises: exerciseLibraryByDay['Chest + Triceps']!,
      );
      days[1] = SplitDay(
        weekday: 2,
        name: 'Back + Biceps',
        exercises: exerciseLibraryByDay['Back + Biceps']!,
      );
      days[2] = SplitDay(
        weekday: 3,
        name: 'Shoulders',
        exercises: exerciseLibraryByDay['Shoulders']!,
      );
      days[3] = SplitDay(
        weekday: 4,
        name: 'Legs',
        exercises: exerciseLibraryByDay['Legs']!,
      );
      days[4] = SplitDay(
        weekday: 5,
        name: 'Push',
        exercises: exerciseLibraryByDay['Push']!,
      );
      days[5] = SplitDay(
        weekday: 6,
        name: 'Pull',
        exercises: exerciseLibraryByDay['Pull']!,
      );
    }

    return WorkoutSplit(
      id: 'recommended_${DateTime.now().millisecondsSinceEpoch}',
      name: '$_daysPerWeek-Day Recommended Split',
      days: days,
    );
  }

  void _applyRecommendation(WorkoutSplit split) {
    setState(() {
      for (int wd = 1; wd <= 7; wd++) {
        final d = split.dayFor(wd);
        if (d != null && !d.isRestDay) {
          _selectedDays[wd] = true;
          _nameControllers[wd]!.text = d.name;
          _dayExercises[wd] = List.from(d.exercises);
        } else {
          _selectedDays[wd] = false;
          _nameControllers[wd]!.text = 'Rest Day';
          _dayExercises[wd] = [];
        }
      }
      _goToCustomize();
    });
  }

  // ── Navigation Logic ───────────────────────────────────────────────────────
  // Steps move on a shared X axis: forward slides in from the trailing side,
  // back plays the same transition in reverse ([_goingBack]).

  bool _goingBack = false;

  void _goBack() {
    if (_step > 0) {
      setState(() {
        _goingBack = true;
        _step--;
      });
    }
  }

  void _goForward() {
    if (_step < 4) {
      setState(() {
        _goingBack = false;
        _step++;
      });
    }
  }

  /// Jumps forward to the customize step (a recommendation was taken, or
  /// the user chose to set the days up themselves).
  void _goToCustomize() {
    _goingBack = false;
    _step = 4;
  }

  bool _finishing = false;

  Future<void> _finish() async {
    if (_finishing) return;
    final days = <SplitDay>[];
    for (int wd = 1; wd <= 7; wd++) {
      final isTraining = _selectedDays[wd] == true;
      final name = _nameControllers[wd]!.text.trim().isEmpty
          ? (_defaultNames[wd] ?? 'Day $wd')
          : _nameControllers[wd]!.text.trim();
      days.add(
        SplitDay(
          weekday: wd,
          name: isTraining ? name : 'Rest Day',
          exercises: isTraining ? (_dayExercises[wd] ?? []) : [],
        ),
      );
    }

    var newSplit = WorkoutSplit(
      id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: 'My Split',
      days: days,
    );
    // Saved untouched: still the Developer's Choice, keep its name.
    if (isUnchangedDevelopersChoice(newSplit)) newSplit = developersChoiceSplit;
    // Captured before the await: the result toast lands on the screen below.
    final toaster = KToaster.of(context);
    setState(() => _finishing = true);
    try {
      await WorkoutService.instance.saveSplit(newSplit);
    } catch (_) {
      if (!mounted) return;
      setState(() => _finishing = false);
      KHaptics.reject();
      toaster.show("Couldn't save your split. Try again in a moment.", kind: KToastKind.error);
      return;
    }
    if (!mounted) return;
    KHaptics.success();
    Navigator.of(context).pop(true);
    toaster.show(
      widget.editMode ? 'Split saved.' : "Split saved. Chalo, let's train.",
      kind: KToastKind.success,
    );
  }

  /// Removes [ex] from [weekday] at once and offers Undo, which puts it back
  /// where it was (unless it has been added back meanwhile).
  void _removeExercise(int weekday, Exercise ex) {
    final list = _dayExercises[weekday]!;
    final index = list.indexOf(ex);
    if (index < 0) return;
    setState(() => list.removeAt(index));
    showKToast(
      context,
      'Removed ${ex.name}',
      actionLabel: 'Undo',
      onAction: () {
        if (!mounted) return;
        final now = _dayExercises[weekday]!;
        if (now.any((e) => e.id == ex.id)) return;
        KHaptics.commit();
        setState(() => now.insert(index.clamp(0, now.length), ex));
      },
    );
  }

  void _reorderExercise(int weekday, int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) {
        newIndex--;
      }
      final item = _dayExercises[weekday]!.removeAt(oldIndex);
      _dayExercises[weekday]!.insert(newIndex, item);
    });
  }

  Future<void> _addExercise(int weekday) async {
    final current = _dayExercises[weekday] ?? [];
    final excludeIds = current.map((c) => c.id).toSet();

    final picked = await showExercisePickerSheet(
      context,
      excludeIds: excludeIds,
    );

    if (picked != null && mounted) {
      setState(() => _dayExercises[weekday] = [...current, picked]);
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // System back on a later step goes to the step before, not out of setup.
    return PopScope(
      canPop: _step == 0 || widget.editMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goBack();
      },
      child: _buildPage(context),
    );
  }

  // Moment declaration: setup step change
  //   trigger: Continue, a recommendation pick, Back or system back
  //   change:  shared X axis; forward slides in from the trailing side,
  //            back plays the same transition reversed
  //   duration role: page (300 ms)
  //   haptic:  none here (the choice that moved it already ticked)
  //   reduced motion: the new step appears at once
  Widget _buildPage(BuildContext context) {
    return KPage(
      tone: KTone.train,
      intensity: 0.8,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: _step > 0 && !widget.editMode
            ? IconButton(
                icon: Icon(
                  Icons.arrow_back_rounded,
                  color: KColor.textPrimary,
                ),
                tooltip: 'Back',
                onPressed: _goBack,
              )
            : IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  color: KColor.textPrimary,
                ),
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
              ),
        title: Text(
          widget.editMode ? 'Edit training split' : 'Set up training',
          style: KText.h2.copyWith(fontSize: 17),
        ),
        bottom: widget.editMode
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(14),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KSpacing.xxl,
                    0,
                    KSpacing.xxl,
                    10,
                  ),
                  child: Semantics(
                    label: 'Step ${_step + 1} of 5',
                    child: KBar(
                      progress: (_step + 1) / 5,
                      colors: KGradient.primary,
                      height: 4,
                      duration: KMotion.emphasized,
                    ),
                  ),
                ),
              ),
      ),
      body: PageTransitionSwitcher(
        duration: KMotion.of(context, KMotion.page),
        reverse: _goingBack,
        layoutBuilder: (entries) => Stack(
          fit: StackFit.expand,
          children: entries,
        ),
        transitionBuilder: (child, primary, secondary) => SharedAxisTransition(
          animation: primary,
          secondaryAnimation: secondary,
          transitionType: SharedAxisTransitionType.horizontal,
          // The page's own ground shows through; no painted fill.
          fillColor: Colors.transparent,
          child: child,
        ),
        child: KeyedSubtree(
          key: ValueKey('step_$_step'),
          child: _buildCurrentStep(),
        ),
      ),
    );
  }

  Widget _buildCurrentStep() {
    return switch (_step) {
      0 => _buildExperienceStep(),
      1 => _buildDaysStep(),
      2 => _buildGoalStep(),
      3 => _buildRecommendationStep(),
      4 => _buildCustomizeStep(),
      _ => const SizedBox(),
    };
  }

  /// Shared layout for the questionnaire steps: title, subtitle, a body that
  /// takes the remaining height, and a bottom CTA that respects the safe area.
  Widget _stepScaffold({
    required String title,
    required String subtitle,
    required Widget body,
    required Widget footer,
  }) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          KSpacing.xxl,
          KSpacing.lg,
          KSpacing.xxl,
          KSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: KText.h1.copyWith(fontSize: 26)),
            const SizedBox(height: KSpacing.sm),
            Text(
              subtitle,
              style: KText.body.copyWith(color: KColor.textSecondary),
            ),
            const SizedBox(height: KSpacing.xxl),
            Expanded(child: body),
            const SizedBox(height: KSpacing.md),
            footer,
          ],
        ),
      ),
    );
  }

  Widget _continueButton({String label = 'Continue'}) => SizedBox(
    width: double.infinity,
    child: KButton(
      label: label,
      icon: Icons.arrow_forward_rounded,
      onTap: _goForward,
    ),
  );

  // ── Step 0: Experience ────────────────────────────────────────────────────

  Widget _buildExperienceStep() {
    return _stepScaffold(
      title: 'Experience level',
      subtitle:
          'Helps us size your weight jumps and weekly volume.',
      body: ListView(
        children: [
          for (final exp in TrainingExperience.values)
            _ChoiceCard(
              icon: exp.icon,
              label: exp.label,
              description: exp.description,
              selected: _experience == exp,
              onTap: () => setState(() => _experience = exp),
            ),
        ],
      ),
      footer: _continueButton(),
    );
  }

  // ── Step 1: Days ──────────────────────────────────────────────────────────

  Widget _buildDaysStep() {
    return _stepScaffold(
      title: 'How many days?',
      subtitle:
          'Pick what you can actually stick to. Consistency beats ambition.',
      body: GridView.count(
        crossAxisCount: 2,
        mainAxisSpacing: KSpacing.md,
        crossAxisSpacing: KSpacing.md,
        childAspectRatio: 1.05,
        children: [
          for (final days in [3, 4, 5, 6])
            _DaysTile(
              days: days,
              selected: _daysPerWeek == days,
              onTap: () => setState(() => _daysPerWeek = days),
            ),
        ],
      ),
      footer: _continueButton(),
    );
  }

  // ── Step 2: Goal ──────────────────────────────────────────────────────────

  Widget _buildGoalStep() {
    return _stepScaffold(
      title: 'Primary focus',
      subtitle:
          'Shapes your exercise picks and rep ranges.',
      body: ListView(
        children: [
          for (final goal in TrainingGoal.values)
            _ChoiceCard(
              icon: goal.icon,
              label: goal.label,
              description: goal.description,
              selected: _goal == goal,
              onTap: () => setState(() => _goal = goal),
            ),
        ],
      ),
      footer: _continueButton(label: 'See my recommended split'),
    );
  }

  // ── Step 3: Recommendation ────────────────────────────────────────────────

  Widget _buildRecommendationStep() {
    final split = _generateRecommendedSplit();
    final splitDays = split.days.where((d) => !d.isRestDay).toList();

    return _stepScaffold(
      title: 'Recommended split',
      subtitle:
          'Built from your answers, with enough volume and enough rest. You can tweak any day.',
      body: ListView.builder(
        itemCount: splitDays.length,
        itemBuilder: (context, i) {
          final d = splitDays[i];
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              gradient: KShade.raised(KColor.card),
              borderRadius: KRadius.md,
              border: Border.all(color: _hairline),
              boxShadow: KShadow.card,
            ),
            child: Row(
              children: [
                _WeekdayBadge(label: _shortDays[d.weekday]!),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.name,
                        style: KText.bodyMedium.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${d.exercises.length} exercises planned',
                        style: KText.caption.copyWith(
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KButton(
            label: 'Use this split',
            onTap: () => _applyRecommendation(split),
          ),
          const SizedBox(height: 10),
          KButton(
            label: 'Use Kynetix Pick',
            outlined: true,
            onTap: () => _applyRecommendation(developersChoiceSplit),
          ),
          const SizedBox(height: 10),
          KButton(
            label: 'Set up days myself',
            outlined: true,
            onTap: () => setState(_goToCustomize),
          ),
        ],
      ),
    );
  }

  // ── Step 4: Customize Days & Exercises ────────────────────────────────────

  Widget _buildCustomizeStep() {
    final activeWd = _activeCustomizingWeekday;

    return Column(
      children: [
        // Pinned weekday tabs
        Padding(
          padding: const EdgeInsets.fromLTRB(
            KSpacing.p,
            KSpacing.lg,
            KSpacing.p,
            KSpacing.md,
          ),
          child: _buildWeekdayTabs(),
        ),

        // Active tab configuration area
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              KSpacing.p,
              0,
              KSpacing.p,
              KSpacing.xl,
            ),
            child: Column(
              children: [
                AnimatedSize(
                  duration: KMotion.of(context, KMotion.standard),
                  curve: KMotion.easeOut,
                  alignment: Alignment.topCenter,
                  child: _buildActiveDayCard(activeWd),
                ),
              ],
            ),
          ),
        ),

        // Sticky anchored button area
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: KColor.divider),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KSpacing.p,
                KSpacing.md,
                KSpacing.p,
                KSpacing.lg,
              ),
              child: SizedBox(
                width: double.infinity,
                child: KButton(
                  label: 'Save split',
                  loading: _finishing,
                  onTap: _trainingDayCount == 0 ? null : _finish,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWeekdayTabs() {
    return _WeekdayTabs(
      active: _activeCustomizingWeekday,
      labels: _shortDays,
      isTraining: (wd) => _selectedDays[wd] == true,
      onSelect: (wd) => setState(() => _activeCustomizingWeekday = wd),
    );
  }

  Widget _buildActiveDayCard(int weekday) {
    final isTraining = _selectedDays[weekday] == true;
    final exercises = _dayExercises[weekday] ?? [];

    // Moment declaration: day card switch
    //   trigger: another day picked, or the day turned training / rest
    //   change:  a fade through (the old card is gone by halfway, then the
    //            new one fades in) while the AnimatedSize around it eases
    //            to the new height; the two cards never show at once
    //   duration role: standard
    //   haptic:  none here (the pick already ticked)
    //   reduced motion: the new card appears at once
    return AnimatedSwitcher(
      duration: KMotion.of(context, KMotion.standard),
      // Run backwards for the leaving card, so easeOut reads as a quick,
      // accelerating exit over the first half.
      switchInCurve: const Interval(0.5, 1.0, curve: KMotion.easeOut),
      switchOutCurve: const Interval(0.5, 1.0, curve: KMotion.easeOut),
      // Only the new card sizes the box; the old one fades out on top of it,
      // clipped, instead of holding the height open.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [
          for (final p in previous) Positioned(top: 0, left: 0, right: 0, child: p),
          ?current,
        ],
      ),
      transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
      child: Container(
        key: ValueKey('${weekday}_$isTraining'),
        padding: const EdgeInsets.all(KSpacing.xl),
        decoration: BoxDecoration(
          borderRadius: KRadius.xl,
          gradient: KShade.raised(KColor.card),
          border: Border.all(color: _hairline),
          boxShadow: KShadow.card,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isTraining
                            ? 'Training day'
                            : 'Rest day',
                        style: KText.h2.copyWith(fontSize: 17),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _defaultNames[weekday]!,
                        style: KText.caption.copyWith(fontSize: 13),
                      ),
                    ],
                  ),
                ),
                // Ink switch from the app theme.
                Switch(
                  value: isTraining,
                  onChanged: (val) {
                    KHaptics.select();
                    setState(() {
                      _selectedDays[weekday] = val;
                      if (val && _dayExercises[weekday]!.isEmpty) {
                        _dayExercises[weekday] = List.of(
                          exerciseLibraryByDay[_defaultNames[weekday] ?? ''] ??
                              const [],
                        );
                      }
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: KSpacing.md),
            Divider(color: KColor.divider, height: 1),
            const SizedBox(height: KSpacing.lg),
            if (isTraining) ...[
              Text('Split day name', style: _fieldLabel),
              const SizedBox(height: KSpacing.sm),
              TextField(
                controller: _nameControllers[weekday],
                style: KText.bodyMedium.copyWith(fontWeight: FontWeight.w700),
                cursorColor: KColor.ink,
                decoration: _fieldDecoration(hint: 'e.g. Chest + Triceps'),
              ),
              const SizedBox(height: KSpacing.xl),
              Row(
                children: [
                  Expanded(child: Text('Exercises', style: _fieldLabel)),
                  const SizedBox(width: KSpacing.sm),
                  // The count appears with a fade and a small settle; after
                  // that its digits roll in place as exercises come and go.
                  AnimatedSwitcher(
                    duration: KMotion.of(context, KMotion.quick),
                    reverseDuration: KMotion.of(context, KMotion.instant),
                    switchInCurve: KMotion.easeOut,
                    switchOutCurve: KMotion.easeOut,
                    transitionBuilder: _fadeScaleIn,
                    child: exercises.isEmpty
                        ? const SizedBox.shrink(key: ValueKey('count_none'))
                        : Semantics(
                            key: const ValueKey('count'),
                            label: plural(exercises.length, 'exercise'),
                            excludeSemantics: true,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                KRollingNumber(
                                  '${exercises.length}',
                                  style: KText.numSmall.copyWith(
                                    color: KColor.textSecondary,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  exercises.length == 1 ? ' exercise' : ' exercises',
                                  style: KText.numSmall.copyWith(
                                    color: KColor.textSecondary,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              AnimatedSize(
                duration: KMotion.of(context, KMotion.standard),
                curve: KMotion.emphasizedCurve,
                alignment: Alignment.topCenter,
                child: AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.standard),
                  child: exercises.isEmpty
                      ? _buildEmptyExercises()
                      : _buildExerciseList(weekday, exercises),
                ),
              ),
              const SizedBox(height: KSpacing.sm),
              _AddExerciseButton(
                onTap: () {
                  KHaptics.select();
                  _addExercise(weekday);
                },
              ),
            ] else ...[
              // Rest-day recovery placeholder
              Center(
                child: Column(
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: KColor.ink.withValues(
                          alpha: KColor.isDark ? 0.07 : 0.05,
                        ),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: KColor.ink.withValues(alpha: 0.18),
                          width: 1.5,
                        ),
                      ),
                      child: Center(
                        child: Icon(
                          Icons.spa_rounded,
                          color: KColor.textSecondary,
                          size: 34,
                        ),
                      ),
                    ),
                    const SizedBox(height: KSpacing.xl),
                    Text('Rest and recovery', style: KText.h2),
                    const SizedBox(height: KSpacing.sm),
                    Text(
                      'Rest is where the growth happens. Sleep well, eat well, drink water, maybe some light mobility.',
                      style: KText.body.copyWith(
                        color: KColor.textSecondary,
                        fontSize: 14,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyExercises() {
    // The "Add exercise" action sits directly below, so the empty state
    // points to it instead of repeating it.
    return Container(
      key: const ValueKey('empty'),
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: KRadius.md,
        color: KColor.fg.withValues(alpha: KColor.isDark ? 0.025 : 0.02),
        border: Border.all(color: _hairline),
      ),
      child: const KEmptyState(
        type: KEmptyStateType.workout,
        title: 'Nothing planned yet',
        message: 'Tap "Add exercise" below to build this day.',
      ),
    );
  }

  Widget _buildExerciseList(int weekday, List<Exercise> exercises) {
    return Column(
      key: const ValueKey('list'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: KSpacing.sm),
          child: Row(
            children: [
              Icon(
                Icons.drag_indicator_rounded,
                color: KColor.textMuted,
                size: 14,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Drag the handle to reorder exercises',
                  style: KText.caption.copyWith(
                    color: KColor.textMuted,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderStart: (_) => KHaptics.select(),
          onReorder: (oldIdx, newIdx) {
            KHaptics.commit();
            _reorderExercise(weekday, oldIdx, newIdx);
          },
          proxyDecorator: _liftProxy,
          itemCount: exercises.length,
          itemBuilder: (_, index) {
            final ex = exercises[index];
            final subtitle = ex.notes?.trim().isNotEmpty == true
                ? '${ex.muscleGroup} • ${ex.repRangeLabel} • ${ex.notes!.trim()}'
                : '${ex.muscleGroup} • ${ex.repRangeLabel}';
            return Container(
              key: ValueKey('${weekday}_${ex.id}'),
              margin: const EdgeInsets.only(bottom: KSpacing.sm),
              padding: const EdgeInsets.fromLTRB(
                KSpacing.md,
                6,
                KSpacing.xs,
                6,
              ),
              decoration: BoxDecoration(
                color: KColor.isDark ? KColor.surface : KColor.bg,
                borderRadius: KRadius.md,
                border: Border.all(color: _hairline),
              ),
              child: Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: KColor.fg.withValues(
                        alpha: KColor.isDark ? 0.07 : 0.06,
                      ),
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                    ),
                    child: Text(
                      '${index + 1}',
                      style: KText.numSmall.copyWith(
                        color: KColor.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: KSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ex.name,
                          style: KText.bodyMedium.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: KText.caption.copyWith(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove ${ex.name}',
                    onPressed: () {
                      KHaptics.commit();
                      _removeExercise(weekday, ex);
                    },
                    // A quiet control on every row: ember is for attention.
                    icon: Icon(
                      Icons.remove_circle_outline_rounded,
                      color: KColor.textSecondary,
                      size: 18,
                    ),
                  ),
                  ReorderableDragStartListener(
                    index: index,
                    child: Semantics(
                      label: 'Reorder ${ex.name}',
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Icon(
                          Icons.drag_handle_rounded,
                          color: KColor.textMuted,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  /// Lifted look while dragging: slight scale and a soft drop shadow
  /// (deep on Carbon, warm and light on Paper) with a faint train halo.
  Widget _liftProxy(Widget child, int index, Animation<double> animation) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = KMotion.emphasizedCurve.transform(animation.value);
        return Transform.scale(
          scale: 1 + 0.03 * t,
          child: Material(
            type: MaterialType.transparency,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: KRadius.md,
                boxShadow: [
                  BoxShadow(
                    color: KColor.palette.shadow.withValues(
                      alpha: (KColor.isDark ? 0.6 : 0.16) * t,
                    ),
                    blurRadius: 24 * t,
                    offset: Offset(0, 12 * t),
                    spreadRadius: -4,
                  ),
                ],
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Hairline for cards and rows: a light seam on Carbon, the warm border on
/// Paper. A getter so it follows the active theme.
Color get _hairline =>
    KColor.isDark ? KColor.fg.withValues(alpha: 0.07) : KColor.border;

/// Sentence-case field / section label.
TextStyle get _fieldLabel => KText.caption.copyWith(
      color: KColor.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );

InputDecoration _fieldDecoration({String? label, String? hint}) {
  return InputDecoration(
    labelText: label,
    hintText: hint,
    labelStyle: KText.body.copyWith(color: KColor.textSecondary),
    hintStyle: KText.body.copyWith(color: KColor.textMuted),
    filled: true,
    fillColor: KColor.isDark
        ? KColor.fg.withValues(alpha: 0.05)
        : KColor.cardHigh.withValues(alpha: 0.6),
    contentPadding: const EdgeInsets.symmetric(
      horizontal: 14,
      vertical: KSpacing.md,
    ),
    border: const OutlineInputBorder(
      borderRadius: KRadius.sm,
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: KRadius.sm,
      borderSide: BorderSide(color: _hairline),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: KRadius.sm,
      borderSide: BorderSide(color: KColor.ink, width: 1.5),
    ),
  );
}

// ─── Private setup widgets ───────────────────────────────────────────────────

class _ChoiceCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String description;
  final bool selected;
  final VoidCallback onTap;

  const _ChoiceCard({
    required this.icon,
    required this.label,
    required this.description,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    void pick() {
      if (!selected) KHaptics.select();
      onTap();
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.md),
      child: Semantics(
        container: true,
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        label: '$label. $description',
        // excludeSemantics drops the Pressable's own tap, so re-expose it.
        onTap: pick,
        excludeSemantics: true,
        child: Pressable(
          scale: 0.98,
          borderRadius: KRadius.lg,
          onTap: pick,
          child: AnimatedContainer(
            duration: KMotion.of(context, KMotion.standard),
            curve: KMotion.emphasizedCurve,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              borderRadius: KRadius.lg,
              // Selected = ink outline + a whisper of ink tint; no glow.
              gradient: KShade.raised(selected
                  ? Color.alphaBlend(
                      KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.035),
                      KColor.card,
                    )
                  : KColor.card),
              border: Border.all(
                color: selected ? KColor.ink : _hairline,
                width: selected ? 1.5 : 1.0,
              ),
              boxShadow: KShadow.card,
            ),
            child: Row(
              children: [
                KIcon(
                  icon,
                  size: KIcons.lg,
                  color: selected ? KColor.textPrimary : KColor.textSecondary,
                ),
                const SizedBox(width: KSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: KText.h3.copyWith(fontSize: 16)),
                      const SizedBox(height: KSpacing.xs),
                      Text(description, style: KText.caption.copyWith(fontSize: 13)),
                    ],
                  ),
                ),
                const SizedBox(width: KSpacing.sm),
                // A routine pick: fade and settle from 85%, no overshoot.
                AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.quick),
                  switchInCurve: KMotion.easeOut,
                  switchOutCurve: KMotion.easeOut,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.center,
                    children: [...previous, ?current],
                  ),
                  transitionBuilder: _fadeScaleIn,
                  child: selected
                      ? Icon(
                          Icons.check_circle_rounded,
                          key: ValueKey('on'),
                          color: KColor.ink,
                          size: 22,
                        )
                      : Icon(
                          Icons.radio_button_unchecked_rounded,
                          key: ValueKey('off'),
                          color: KColor.textDisabled,
                          size: 22,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DaysTile extends StatelessWidget {
  final int days;
  final bool selected;
  final VoidCallback onTap;

  const _DaysTile({
    required this.days,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    void pick() {
      if (!selected) KHaptics.select();
      onTap();
    }

    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: '$days days per week',
      // excludeSemantics drops the Pressable's own tap, so re-expose it.
      onTap: pick,
      excludeSemantics: true,
      child: Pressable(
        borderRadius: KRadius.xl,
        onTap: pick,
        child: AnimatedContainer(
          duration: KMotion.of(context, KMotion.standard),
          curve: KMotion.emphasizedCurve,
          decoration: BoxDecoration(
            borderRadius: KRadius.xl,
            gradient: KShade.raised(selected
                ? Color.alphaBlend(
                    KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.035),
                    KColor.card,
                  )
                : KColor.card),
            border: Border.all(
              color: selected ? KColor.ink : _hairline,
              width: selected ? 1.5 : 1.0,
            ),
            boxShadow: KShadow.card,
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedDefaultTextStyle(
                  duration: KMotion.of(context, KMotion.standard),
                  style: KText.numDisplay.copyWith(
                    fontSize: 42,
                    color: selected ? KColor.textPrimary : KColor.textSecondary,
                  ),
                  child: Text('$days'),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected) ...[
                      Icon(
                        Icons.check_rounded,
                        color: KColor.ink,
                        size: 14,
                      ),
                      const SizedBox(width: KSpacing.xs),
                    ],
                    Flexible(
                      child: Text(
                        'days a week',
                        style: KText.caption.copyWith(fontSize: 13),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WeekdayBadge extends StatelessWidget {
  final String label;
  const _WeekdayBadge({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 46),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: KColor.ink.withValues(alpha: KColor.isDark ? 0.08 : 0.06),
        borderRadius: KRadius.pill,
        border: Border.all(
          color: KColor.ink.withValues(alpha: KColor.isDark ? 0.24 : 0.20),
        ),
      ),
      child: Text(
        label,
        style: KText.label.copyWith(
          color: KColor.textPrimary,
          fontSize: 12,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// Icon and count swaps: a quick fade with a small settle from 85%, never a
/// pop from nothing. Leaving plays it back, faster.
Widget _fadeScaleIn(Widget child, Animation<double> anim) => FadeTransition(
      opacity: anim,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.85, end: 1.0).animate(anim),
        child: child,
      ),
    );

// ─── _WeekdayTabs ─────────────────────────────────────────────────────────────
// Seven days in a sunken track with one ink thumb that slides to the chosen
// day on a critically damped spring (the same feel as KSegmented). A new pick
// mid-slide retargets from wherever the thumb is, keeping its velocity, so it
// never jumps. Each day's label and dot turn onInk exactly as the thumb
// passes under them.
//
// Moment declaration: day change
//   trigger: tapping a day other than the open one
//   change:  the thumb slides; labels follow it
//   duration role: spring, ~350 ms to settle
//   haptic:  KHaptics.select, once, on the tap that changes the day
//   reduced motion: the thumb jumps; colours still swap
//
// Selection is never colour alone: every day speaks its selected state, and
// training versus rest is a dot versus a dash.

class _WeekdayTabs extends StatefulWidget {
  const _WeekdayTabs({
    required this.active,
    required this.labels,
    required this.isTraining,
    required this.onSelect,
  });

  /// The open day, 1 (Mon) to 7 (Sun).
  final int active;
  final Map<int, String> labels;
  final bool Function(int weekday) isTraining;
  final ValueChanged<int> onSelect;

  @override
  State<_WeekdayTabs> createState() => _WeekdayTabsState();
}

class _WeekdayTabsState extends State<_WeekdayTabs>
    with SingleTickerProviderStateMixin {
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 380, ratio: 1);

  // Thumb position in day-index units (0 = Monday).
  late final AnimationController _thumb = AnimationController.unbounded(
    vsync: this,
    value: (widget.active - 1).toDouble(),
  );

  @override
  void didUpdateWidget(covariant _WeekdayTabs old) {
    super.didUpdateWidget(old);
    if (old.active == widget.active) return;
    final target = (widget.active - 1).toDouble();
    if (KMotion.reduced(context)) {
      _thumb.value = target;
      return;
    }
    _thumb.animateWith(
      SpringSimulation(_spring, _thumb.value, target, _thumb.velocity),
    );
  }

  @override
  void dispose() {
    _thumb.dispose();
    super.dispose();
  }

  void _select(int wd) {
    if (wd == widget.active) return;
    KHaptics.select();
    widget.onSelect(wd);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(KSpacing.xs),
      decoration: BoxDecoration(
        gradient: KShade.sunken(KShade.field),
        borderRadius: KRadius.md,
        border: Border.all(color: _hairline),
      ),
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, box) {
            final segW = box.maxWidth / 7;
            return AnimatedBuilder(
              animation: _thumb,
              builder: (context, _) {
                final pos = _thumb.value;
                return Stack(
                  children: [
                    PositionedDirectional(
                      start: pos * segW,
                      width: segW,
                      top: 0,
                      bottom: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: KShade.convex(KColor.ink),
                          borderRadius: KRadius.sm,
                          boxShadow: KShadow.lifted,
                        ),
                      ),
                    ),
                    // Every day as tall as the tallest label, so the thumb
                    // fits whichever one it lands on.
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < 7; i++)
                            SizedBox(
                              width: segW,
                              child: _day(
                                context,
                                i + 1,
                                (1 - (pos - i).abs()).clamp(0.0, 1.0),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _day(BuildContext context, int wd, double cover) {
    final selected = wd == widget.active;
    final training = widget.isTraining(wd);
    final label = widget.labels[wd]!;
    final rest = training ? KColor.textPrimary : KColor.textMuted;
    final fg = Color.lerp(rest, KColor.onInk, cover)!;
    final dot = training
        ? Color.lerp(KColor.ink, KColor.onInk, cover)!
        : Color.lerp(KColor.textDisabled, KColor.onInk.withValues(alpha: 0.5), cover)!;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: '$label, ${training ? 'training day' : 'rest day'}',
      // excludeSemantics drops the Pressable's own tap, so re-expose it.
      onTap: () => _select(wd),
      excludeSemantics: true,
      child: Pressable(
        onTap: () => _select(wd),
        scale: 0.96,
        borderRadius: KRadius.sm,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: KSpacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: KText.label.copyWith(
                    fontSize: 12,
                    letterSpacing: 0,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                const SizedBox(height: 3),
                // Training indicator: filled dot = training, dash = rest.
                Container(
                  width: training ? 5 : 8,
                  height: training ? 5 : 2,
                  decoration: BoxDecoration(
                    color: dot,
                    borderRadius: KRadius.pill,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AddExerciseButton extends StatelessWidget {
  final VoidCallback onTap;
  const _AddExerciseButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Pressable(
      borderRadius: KRadius.md,
      semanticLabel: 'Add exercise',
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(
          vertical: KSpacing.md,
          horizontal: KSpacing.md,
        ),
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: KRadius.md,
          border: Border.all(
            color: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.2),
            width: 1.2,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_circle_outline_rounded,
              color: KColor.textPrimary,
              size: 18,
            ),
            const SizedBox(width: KSpacing.sm),
            Flexible(
              child: Text(
                'Add exercise',
                textAlign: TextAlign.center,
                style: KText.bodyMedium.copyWith(
                  color: KColor.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Returns the exercise to use: the new one, or the one that already has the
/// name. [name] fills the field.
Future<Exercise?> showCreateCustomExerciseSheet(BuildContext context, {String name = ''}) {
  return showKSheet<Exercise>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _CreateCustomExerciseSheet(name: name),
  );
}

/// "You already have this one", before a second copy is made: its demo, how
/// often it was logged, and one tap to use it.
class _AlreadyThere extends StatelessWidget {
  const _AlreadyThere({required this.exercise, required this.same, required this.onUse});
  final Exercise exercise;
  final bool same;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) {
    final n = WorkoutService.instance.workoutsWith(exercise.id);
    final def = ExerciseLibraryService.instance.getById(exercise.id) ?? ExerciseDefinition.fromExercise(exercise);
    final what = same ? 'This one exists.' : 'Did you mean this one?';
    final facts = n == 0 ? what : '$what ${plural(n, 'workout')} logged.';
    return Padding(
      padding: const EdgeInsets.only(top: KSpacing.md),
      child: Pressable(
        onTap: onUse,
        borderRadius: KRadius.md,
        scale: 0.985,
        semanticLabel: 'Use ${exercise.name}. $facts',
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(borderRadius: KRadius.md, border: Border.all(color: _hairline)),
          child: Row(
            children: [
              ExerciseMediaWidget(
                definition: def,
                height: 48,
                width: 48,
                borderRadius: KRadius.sm,
                showMuscleMapFallback: false,
                interactiveZoom: false,
                preferAnimation: false,
                showAttribution: false,
                fit: BoxFit.cover,
              ),
              const SizedBox(width: KSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(exercise.name, style: KText.bodyMedium.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(facts, style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary)),
                  ],
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Text('Use it', style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w700)),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateCustomExerciseSheet extends StatefulWidget {
  const _CreateCustomExerciseSheet({required this.name});
  final String name;

  @override
  State<_CreateCustomExerciseSheet> createState() =>
      _CreateCustomExerciseSheetState();
}

class _CreateCustomExerciseSheetState
    extends State<_CreateCustomExerciseSheet> {
  late final _nameCtrl = TextEditingController(text: widget.name);
  final _repMinCtrl = TextEditingController();
  final _repMaxCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  String _muscleGroup = 'Other';
  // Follows the name ("Pull-ups" reads as bodyweight) until the user picks.
  ExerciseType _type = ExerciseType.isolation;
  bool _typePicked = false;
  bool _saving = false;

  /// The exercise this name already belongs to, or is one slip away from.
  Exercise? _known;
  bool _knownIsSame = false;
  Timer? _lookUp;

  @override
  void initState() {
    super.initState();
    _nameCtrl.addListener(_suggestType);
    _nameCtrl.addListener(_lookUpSoon);
    if (widget.name.isNotEmpty) {
      _suggestType();
      _findKnown();
    }
  }

  void _lookUpSoon() {
    _lookUp?.cancel();
    _lookUp = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(_findKnown);
    });
  }

  void _findKnown() {
    final svc = WorkoutService.instance;
    final name = _nameCtrl.text.trim();
    final same = name.length < 3 ? null : svc.sameNamed(name, _muscleGroup);
    _knownIsSame = same != null;
    _known = same ?? (name.length < 5 ? null : svc.closeTo(name, _muscleGroup));
  }

  void _useKnown(Exercise e) {
    KHaptics.commit();
    Navigator.of(context).pop(e);
  }

  void _suggestType() {
    if (_typePicked) return;
    final suggested = ExerciseClassifier.classify(
      name: _nameCtrl.text,
      muscle: _muscleGroup,
    ).type;
    if (suggested != _type) setState(() => _type = suggested);
  }

  static const _muscleGroups = [
    'Chest',
    'Back',
    'Lats',
    'Shoulders',
    'Rear Delts',
    'Traps',
    'Biceps',
    'Forearms',
    'Triceps',
    'Quads',
    'Hamstrings',
    'Glutes',
    'Calves',
    'Core',
    'Other',
  ];

  @override
  void dispose() {
    _lookUp?.cancel();
    _nameCtrl.dispose();
    _repMinCtrl.dispose();
    _repMaxCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final repMin = int.tryParse(_repMinCtrl.text.trim());
    final repMax = int.tryParse(_repMaxCtrl.text.trim());
    if (name.isEmpty) {
      KHaptics.reject();
      showKToast(context, 'Give the exercise a name first.', kind: KToastKind.error);
      return;
    }
    if ((repMin != null || repMax != null) &&
        (repMin == null || repMax == null || repMin <= 0 || repMax < repMin)) {
      KHaptics.reject();
      showKToast(context, 'Check the rep range. Use both numbers, low to high.', kind: KToastKind.error);
      return;
    }

    setState(() => _saving = true);
    final ex = Exercise(
      id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      muscleGroup: _muscleGroup,
      type: _type,
      defaultRepMin: repMin,
      defaultRepMax: repMax,
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      executionMode: _type == ExerciseType.bodyweight &&
              ExerciseClassifier.classify(name: name, muscle: _muscleGroup).isWeighted
          ? ExerciseExecutionMode.weightedBodyweight
          : ExerciseExecutionMode.weightReps,
    );
    // The name may already be another one's: that is the exercise to use.
    final use = await WorkoutService.instance.addCustomExercise(ex);
    if (mounted) {
      if (use.id != ex.id) {
        showKToast(context, 'You already have ${use.name}, so its history carries on.');
      }
      Navigator.of(context).pop(use);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const KSheetHeader(
              'Custom exercise',
              subtitle:
                  'Saved to your library. Shows up in setup, logging and history.',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                KSpacing.p,
                KSpacing.lg,
                KSpacing.p,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _nameCtrl,
                    autofocus: true,
                    style: KText.body,
                    cursorColor: KColor.ink,
                    textCapitalization: TextCapitalization.words,
                    decoration: _fieldDecoration(
                      label: 'Exercise name (e.g. Preacher curl)',
                    ),
                  ),
                  KEaseSize(
                    alignment: Alignment.topCenter,
                    child: _known == null
                        ? const SizedBox(width: double.infinity)
                        : _AlreadyThere(exercise: _known!, same: _knownIsSame, onUse: () => _useKnown(_known!)),
                  ),
                  const SizedBox(height: KSpacing.xl),
                  Text('Default rep range (optional)', style: _fieldLabel),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _repMinCtrl,
                          keyboardType: TextInputType.number,
                          style: KText.numSmall.copyWith(fontSize: 14),
                          cursorColor: KColor.ink,
                          decoration: _fieldDecoration(label: 'Min reps'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _repMaxCtrl,
                          keyboardType: TextInputType.number,
                          style: KText.numSmall.copyWith(fontSize: 14),
                          cursorColor: KColor.ink,
                          decoration: _fieldDecoration(label: 'Max reps'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: KSpacing.xl),
                  TextField(
                    controller: _notesCtrl,
                    style: KText.body,
                    cursorColor: KColor.ink,
                    textCapitalization: TextCapitalization.sentences,
                    maxLines: 2,
                    decoration: _fieldDecoration(
                      label: 'Notes or cue (optional)',
                      hint: 'Example: chest-supported, use 10 to 15 reps',
                    ),
                  ),
                  const SizedBox(height: KSpacing.xl),
                  Text('Muscle group', style: _fieldLabel),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: KSpacing.sm,
                    runSpacing: 0,
                    children: _muscleGroups.map((g) {
                      final selected = _muscleGroup == g;
                      return Semantics(
                        button: true,
                        selected: selected,
                        label: g,
                        excludeSemantics: true,
                        // 48dp hit area around a 40dp ink-selectable chip.
                        child: Pressable(
                          onTap: () {
                            if (!selected) KHaptics.select();
                            setState(() {
                              _muscleGroup = g;
                              _findKnown();
                            });
                            _suggestType();
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: AnimatedContainer(
                              duration: KMotion.of(context, KMotion.quick),
                              constraints: const BoxConstraints(minHeight: 40),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: selected
                                    ? null
                                    : KColor.fg.withValues(
                                        alpha: KColor.isDark ? 0.05 : 0.04,
                                      ),
                                gradient: selected ? KShade.convex(KColor.ink) : null,
                                boxShadow: selected ? KShadow.lifted : null,
                                borderRadius: KRadius.pill,
                                border: Border.all(
                                  color: selected ? KColor.ink : _hairline,
                                ),
                              ),
                              // As wide as its word: `alignment` on the
                              // container stretched every chip to a full row.
                              child: Align(
                                widthFactor: 1,
                                heightFactor: 1,
                                child: Text(
                                  g,
                                  style: KText.caption.copyWith(
                                    fontSize: 13,
                                    color: selected
                                        ? KColor.onInk
                                        : KColor.textSecondary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: KSpacing.xl),
                  Text('Exercise type', style: _fieldLabel),
                  const SizedBox(height: 10),
                  for (final opt in _typeOptions)
                    Semantics(
                      button: true,
                      selected: _type == opt.type,
                      label: '${opt.label}. ${opt.hint}',
                      excludeSemantics: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (_type != opt.type) KHaptics.select();
                          setState(() {
                            _type = opt.type;
                            _typePicked = true;
                          });
                        },
                        child: AnimatedContainer(
                          duration: KMotion.of(context, KMotion.quick),
                          margin: const EdgeInsets.only(bottom: KSpacing.sm),
                          constraints: const BoxConstraints(minHeight: 56),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: _type == opt.type
                                ? Color.alphaBlend(
                                    KColor.fg.withValues(
                                      alpha: KColor.isDark ? 0.06 : 0.035,
                                    ),
                                    KColor.card,
                                  )
                                : KColor.fg.withValues(
                                    alpha: KColor.isDark ? 0.03 : 0.02,
                                  ),
                            borderRadius: KRadius.sm,
                            border: Border.all(
                              color: _type == opt.type
                                  ? KColor.ink
                                  : _hairline,
                              width: _type == opt.type ? 1.5 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      opt.label,
                                      style: KText.bodyMedium.copyWith(
                                        color: _type == opt.type
                                            ? KColor.textPrimary
                                            : KColor.textSecondary,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      opt.hint,
                                      style: KText.caption.copyWith(
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_type == opt.type)
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: KColor.ink,
                                  size: 18,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: KSpacing.xxl),
                  SizedBox(
                    width: double.infinity,
                    child: KButton(
                      label: 'Save exercise',
                      loading: _saving,
                      onTap: _saving ? null : _save,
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
}

class _TypeOption {
  final ExerciseType type;
  final String hint;

  const _TypeOption({
    required this.type,
    required this.hint,
  });

  String get label => ExerciseClassifier.typeLabel(type);
}

const _typeOptions = [
  _TypeOption(
    type: ExerciseType.barbellCompound,
    hint: '+2.5 kg jumps when rep range is earned',
  ),
  _TypeOption(
    type: ExerciseType.dumbbell,
    hint: '+2 kg jumps (nearest DB increment)',
  ),
  _TypeOption(
    type: ExerciseType.cableMachine,
    hint: '+5 kg stack increments',
  ),
  _TypeOption(
    type: ExerciseType.isolation,
    hint: 'Beat reps twice before adding weight',
  ),
  _TypeOption(
    type: ExerciseType.bodyweight,
    hint: 'Rep-first progression, then add load',
  ),
];
