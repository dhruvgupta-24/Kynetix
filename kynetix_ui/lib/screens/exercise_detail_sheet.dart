import 'package:flutter/material.dart';
import '../models/exercise_definition.dart';
import '../models/workout_session.dart' show SetEntry;
import '../models/workout_split.dart';
import '../services/workout_service.dart';
import '../services/profile_service.dart';
import '../services/strength_standards_service.dart';
import '../widgets/strength_standard_card.dart';
import '../config/app_theme.dart';
import '../ui/k_rolling.dart';
import '../ui/k_toast.dart';
import '../widgets/exercise_media_widget.dart';
import '../widgets/exercise_picker_sheet.dart';
import '../widgets/exercise_tidy_sheet.dart';

/// Shows the detailed anatomical information, step-by-step cues, equipment info,
/// and personal historical PR stats for an exercise.
Future<Exercise?> showExerciseDetailSheet(
  BuildContext context, {
  required ExerciseDefinition definition,
  bool showAddButton = true,
}) {
  return showKSheet<Exercise>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => ExerciseDetailSheet(
      definition: definition,
      showAddButton: showAddButton,
    ),
  );
}

class ExerciseDetailSheet extends StatefulWidget {
  final ExerciseDefinition definition;
  final bool showAddButton;

  const ExerciseDetailSheet({
    super.key,
    required this.definition,
    this.showAddButton = true,
  });

  @override
  State<ExerciseDetailSheet> createState() => _ExerciseDetailSheetState();

  /// How many times any sheet has worked out its bests (tests read it to
  /// prove a live workout's draft saves don't rescan history).
  @visibleForTesting
  static int debugBestsComputes = 0;
}

/// The bests panel's numbers, worked out once per change of saved history.
class _Bests {
  const _Bests({
    required this.ready,
    required this.hasLogs,
    required this.maxWeight,
    required this.maxReps,
    required this.bestE1rm,
    required this.lastTopSet,
    required this.strength,
  });

  final bool ready;
  final bool hasLogs;
  final double maxWeight;
  final int maxReps;
  final double bestE1rm;
  final SetEntry? lastTopSet;
  final StrengthStandardResult? strength;
}

class _ExerciseDetailSheetState extends State<ExerciseDetailSheet> {
  final _svc = WorkoutService.instance;

  /// The history the bests were worked out from (see [_signature]).
  Object? _source;
  late _Bests _bests = _computeBests();

  @override
  void initState() {
    super.initState();
    // Moves the bests panel from its loader to real numbers when history
    // hydrates, without reopening the sheet.
    _svc.addListener(_onWorkoutsChanged);
  }

  @override
  void didUpdateWidget(covariant ExerciseDetailSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.definition.id != widget.definition.id) {
      _bests = _computeBests();
    }
  }

  @override
  void dispose() {
    _svc.removeListener(_onWorkoutsChanged);
    super.dispose();
  }

  /// Whether history has loaded, and which session objects it holds (a save
  /// or an edit swaps one in). A live workout's draft save notifies on every
  /// logged set but changes neither, so it no longer rescans the history and
  /// rebuilds the sheet underneath the session.
  Object _signature() => (_svc.isReady, Object.hashAll(_svc.sessions));

  void _onWorkoutsChanged() {
    if (!mounted || _signature() == _source) return;
    setState(() => _bests = _computeBests());
  }

  _Bests _computeBests() {
    ExerciseDetailSheet.debugBestsComputes++;
    _source = _signature();
    final definition = widget.definition;
    // Recent sessions for "last time"; bests over the whole history (the
    // default history window is only the last 10 sessions).
    final history = _svc.historyFor(definition.id);
    final all = _svc.exerciseBests(definition.id);
    final maxWeight = all.maxWeight;
    final maxReps = all.maxReps;
    final bestE1rm = all.bestE1rm;
    final hasLogs = all.hasLogs;

    final lastSession = history.isNotEmpty ? history.first : null;

    final userProfile = ProfileService.instance.currentUserProfile;
    final strengthStandard = (hasLogs && bestE1rm > 0 && userProfile != null && userProfile.weight > 0)
        ? StrengthStandardsService.evaluate(
            exerciseName: definition.name,
            exerciseId: definition.id,
            bestE1rmKg: bestE1rm,
            bodyweightKg: userProfile.weight,
            gender: userProfile.gender,
            age: userProfile.age,
          )
        : null;

    return _Bests(
      ready: _svc.isReady,
      hasLogs: hasLogs,
      maxWeight: maxWeight,
      maxReps: maxReps,
      bestE1rm: bestE1rm,
      lastTopSet: lastSession?.entry.topWorkingSet,
      strength: strengthStandard,
    );
  }

  @override
  Widget build(BuildContext context) {
    final definition = widget.definition;
    final showAddButton = widget.showAddButton;
    final b = _bests;
    final ready = b.ready;
    final hasLogs = b.hasLogs;
    final maxWeight = b.maxWeight;
    final maxReps = b.maxReps;
    final bestE1rm = b.bestE1rm;
    final lastTopSet = b.lastTopSet;
    final strengthStandard = b.strength;

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
      decoration: BoxDecoration(
        color: KColor.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(
          top: BorderSide(
            color: KColor.isDark
                ? KColor.fg.withValues(alpha: 0.08)
                : KColor.border,
          ),
        ),
      ),
      child: Column(
        children: [
          // ── Sheet chrome: handle, title, close
          Stack(
            children: [
              // The close glyph sits on the handle row (above the title's
              // first line), so the title keeps the full sheet width.
              KSheetHeader(definition.name, subtitle: _subtitle),
              Positioned(
                top: 0,
                right: KSpacing.sm,
                child: IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    backgroundColor: KColor.fg.withValues(
                      alpha: KColor.isDark ? 0.06 : 0.05,
                    ),
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    color: KColor.textSecondary,
                    size: 20,
                  ),
                ),
              ),
            ],
          ),

          // ── Tags
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KSpacing.p,
              KSpacing.md,
              KSpacing.p,
              14,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: KSpacing.sm,
                runSpacing: 6,
                children: [
                  // Plain labelled facts, not tinted pills. Only the target
                  // muscle is drawn in ink.
                  // The demo below shows the muscle; here it is a word.
                  _Fact(text: definition.category),
                  _Fact(icon: KIcons.train, text: definition.equipment),
                  _Fact(
                    icon: KIcons.target,
                    text: definition.targetMuscle,
                    color: KColor.ink,
                  ),
                ],
              ),
            ),
          ),

          Divider(height: 1, color: KColor.divider),

          // ── Scrollable content
          Expanded(
            // Short, bounded content: a non-lazy column keeps every section
            // (and its semantics) mounted, so cues are always reachable.
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                KSpacing.p,
                KSpacing.lg,
                KSpacing.p,
                KSpacing.xxl,
              ),
              physics: const BouncingScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 0. Visual demonstration & media. The card draws its own
                  // border at the sheet's object radius; an outer clip at a
                  // different radius used to cut through that border.
                  ExerciseMediaWidget(
                    definition: definition,
                    height: 190,
                    borderRadius: KRadius.lg,
                  ),
                  const SizedBox(height: KSpacing.xl),

                  // 1. Muscle anatomy
                  const _SectionHeader(
                    'Muscles worked',
                    Icons.accessibility_new_rounded,
                  ),
                  const SizedBox(height: 10),
                  _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _LabeledRow(
                          label: 'Main muscle:',
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: KChip(
                              definition.targetMuscle,
                              color: KColor.ink,
                            ),
                          ),
                        ),
                        if (definition.secondaryMuscles.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _LabeledRow(
                            label: 'Also works:',
                            child: Text(
                              definition.secondaryMuscles.join(', '),
                              style: KText.body.copyWith(
                                color: KColor.textPrimary,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        _LabeledRow(
                          label: 'Type:',
                          child: Text(
                            definition.classification.label,
                            style: KText.bodyMedium.copyWith(
                              color: KColor.textPrimary,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: KSpacing.xl),

                  // 2. Personal historical performance & PRs
                  const _SectionHeader(
                    'Your bests',
                    Icons.emoji_events_rounded,
                  ),
                  const SizedBox(height: 10),
                  _Panel(
                    child: AnimatedSwitcher(
                      duration: KMotion.of(context, KMotion.standard),
                      child: !ready
                          ? Padding(
                              key: const ValueKey('loading'),
                              padding: const EdgeInsets.symmetric(
                                vertical: KSpacing.xs,
                              ),
                              child: Semantics(
                                container: true,
                                liveRegion: true,
                                label: 'Loading your bests',
                                child: ExcludeSemantics(
                                  child: Row(
                                    children: [
                                      const KRepLoader(
                                        size: 32,
                                        semanticsLabel: null,
                                      ),
                                      const SizedBox(width: KSpacing.md),
                                      Expanded(
                                        child: KLoadingLabel(
                                          messages: const [
                                            'Pulling your history…',
                                          ],
                                          textAlign: TextAlign.start,
                                          style: KText.caption.copyWith(
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : hasLogs
                          ? Column(
                              key: const ValueKey('logs'),
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: _StatColumn(
                                        label: 'Best weight',
                                        value: maxWeight,
                                        decimals: 1,
                                        unit: ' kg',
                                        color: KColor.textPrimary,
                                      ),
                                    ),
                                    Expanded(
                                      child: _StatColumn(
                                        label: 'Best reps',
                                        value: maxReps,
                                        unit: ' reps',
                                        color: KColor.textPrimary,
                                      ),
                                    ),
                                    Expanded(
                                      child: _StatColumn(
                                        label: 'Estimated max',
                                        value: bestE1rm,
                                        decimals: 1,
                                        unit: ' kg',
                                        color: KColor.ink,
                                      ),
                                    ),
                                  ],
                                ),
                                if (lastTopSet != null) ...[
                                  const SizedBox(height: KSpacing.md),
                                  Divider(height: 1, color: KColor.divider),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Last top set',
                                          style: KText.caption.copyWith(
                                            color: KColor.textSecondary,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '${lastTopSet.loadLabel} × ${plural(lastTopSet.reps, 'rep')}',
                                        style: KText.numSmall.copyWith(fontSize: 14),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            )
                          : Padding(
                              key: const ValueKey('empty'),
                              padding: const EdgeInsets.symmetric(
                                vertical: KSpacing.sm,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.insights_rounded,
                                    color: KColor.textMuted,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Nothing logged for this one yet. Your bests show up after your first session.',
                                      style: KText.caption.copyWith(
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  ),

                  if (strengthStandard != null) ...[
                    const SizedBox(height: KSpacing.md),
                    StrengthStandardCard(result: strengthStandard),
                  ],

                  const SizedBox(height: KSpacing.xl),

                  // 3. Step-by-step instructions & cues
                  if (definition.instructions.isNotEmpty) ...[
                    const _SectionHeader(
                      'How to do it',
                      Icons.format_list_numbered_rounded,
                    ),
                    const SizedBox(height: KSpacing.md),
                    // No entrance: the cues sit below the fold, and a reveal
                    // there only ran unseen during the sheet's rise.
                    for (final (i, text) in definition.instructions.indexed)
                      _CueRow(
                        index: i + 1,
                        text: text,
                        isLast: i == definition.instructions.length - 1,
                      ),
                  ],

                  // 4. The person's own exercise: name it right, say which
                  // one it really is, or drop it if it was never used.
                  if (_own case final own?) ...[
                    const SizedBox(height: KSpacing.xl),
                    const _SectionHeader('Yours to change', Icons.tune_rounded),
                    const SizedBox(height: KSpacing.xs),
                    KOptionRow(icon: Icons.edit_outlined, title: 'Rename', onTap: () => _rename(own)),
                    const KHairline(),
                    KOptionRow(
                      icon: Icons.merge_rounded,
                      title: 'It\'s the same as another',
                      subtitle: 'Joins both histories. You can undo it.',
                      onTap: () => _mergeInto(own),
                    ),
                    if (_svc.isReady && _svc.workoutsWith(own.id) == 0) ...[
                      const KHairline(),
                      KOptionRow(
                        icon: Icons.delete_outline_rounded,
                        title: 'Remove',
                        subtitle: 'You never logged it.',
                        onTap: () => _remove(own),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),

          // ── Bottom CTA
          if (showAddButton)
            Container(
              padding: const EdgeInsets.fromLTRB(
                KSpacing.p,
                KSpacing.md,
                KSpacing.p,
                KSpacing.lg,
              ),
              decoration: BoxDecoration(
                color: KColor.surface,
                border: Border(top: BorderSide(color: KColor.divider)),
              ),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  width: double.infinity,
                  child: KButton(
                    label: 'Add to workout',
                    icon: Icons.add_rounded,
                    onTap: () {
                      Navigator.of(context).pop(definition.toExercise());
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// This exercise, if the person made it.
  Exercise? get _own => _svc.customExercises.where((e) => e.id == widget.definition.id).firstOrNull;

  Future<void> _rename(Exercise own) async {
    final name = await showKSheet<String>(context: context, builder: (_) => _RenameSheet(name: own.name));
    if (name == null || !mounted) return;
    final toaster = KToaster.of(context);
    await _svc.renameCustomExercise(own.id, name);
    if (!mounted) return;
    Navigator.of(context).pop();
    toaster.show('Renamed to $name, in your history too.', kind: KToastKind.success).ignore();
  }

  Future<void> _mergeInto(Exercise own) async {
    final into = await showExercisePickerSheet(
      context,
      excludeIds: {own.id},
      title: 'Which one is it?',
      canCreate: false,
    );
    if (into == null || !mounted) return;
    final navigator = Navigator.of(context);
    await mergeWithUndo(context, own, into);
    if (mounted) navigator.pop();
  }

  Future<void> _remove(Exercise own) async {
    KHaptics.commit();
    final toaster = KToaster.of(context);
    final navigator = Navigator.of(context);
    await _svc.removeCustomExercise(own.id);
    navigator.pop();
    toaster
        .show('Removed ${own.name}.', actionLabel: 'Undo', onAction: () => _svc.addCustomExercise(own))
        .ignore();
  }

  /// Short descriptive line under the title (equipment · primary muscle),
  /// written in sentence case so it never duplicates the uppercase tags.
  String? get _subtitle {
    final definition = widget.definition;
    final parts = <String>[
      if (definition.equipment.trim().isNotEmpty) definition.equipment.trim(),
      if (definition.bodyPart.trim().isNotEmpty)
        '${definition.bodyPart.trim()} focus',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

// ─── Private pieces ──────────────────────────────────────────────────────────

class _RenameSheet extends StatefulWidget {
  const _RenameSheet({required this.name});
  final String name;

  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

class _RenameSheetState extends State<_RenameSheet> {
  late final _ctrl = TextEditingController(text: widget.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.name.length);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() {
    final name = _ctrl.text.trim();
    if (name.isEmpty) return KHaptics.reject();
    KHaptics.commit();
    Navigator.of(context).pop(name == widget.name ? null : name);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const KSheetHeader('Rename exercise', subtitle: 'Your history and plan follow the new name.'),
              Padding(
                padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.lg, KSpacing.p, KSpacing.xxl),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _ctrl,
                      autofocus: true,
                      style: KText.body,
                      cursorColor: KColor.ink,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(labelText: 'Exercise name'),
                      onSubmitted: (_) => _save(),
                    ),
                    const SizedBox(height: KSpacing.lg),
                    KButton(label: 'Save name', haptic: false, onTap: _save),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final IconData icon;
  const _SectionHeader(this.title, this.icon);

  @override
  Widget build(BuildContext context) {
    // Quiet monochrome header: icon + label, no tinted tile.
    return Row(
      children: [
        ExcludeSemantics(
          child: Icon(icon, color: KColor.textMuted, size: 16),
        ),
        const SizedBox(width: KSpacing.sm),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: KText.label.copyWith(
                fontSize: 11.5,
                color: KColor.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One fact about the movement: a small glyph and a word, no container.
class _Fact extends StatelessWidget {
  final IconData? icon;
  final String text;
  final Color? _color;
  Color get color => _color ?? KColor.textSecondary;
  const _Fact({this.icon, required this.text, Color? color}) : _color = color;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 28),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            KIcon(icon!, size: KIcons.sm, color: color),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              text,
              style: KText.bodyMedium.copyWith(fontSize: 14, color: color == KColor.textSecondary ? KColor.textPrimary : color),
            ),
          ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final Widget child;
  const _Panel({required this.child});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: KCard(
        padding: const EdgeInsets.all(KSpacing.lg),
        borderRadius: KRadius.md,
        child: child,
      ),
    );
  }
}

class _LabeledRow extends StatelessWidget {
  final String label;
  final Widget child;
  const _LabeledRow({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: KSpacing.sm,
      runSpacing: KSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          label,
          style: KText.caption.copyWith(
            color: KColor.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        child,
      ],
    );
  }
}

class _StatColumn extends StatelessWidget {
  final String label;
  final num value;
  final int decimals;
  final String unit;
  final Color color;

  const _StatColumn({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
    this.decimals = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Shown as it is on open; the digits roll only if a best changes
        // while the sheet is up (never a count up from 0 on every open).
        KRollingNumber(
          '${value.toStringAsFixed(decimals)}$unit',
          style: KText.numMedium.copyWith(
            color: color,
            fontSize: 19,
          ),
          alignment: Alignment.center,
        ),
        const SizedBox(height: KSpacing.xs),
        Text(
          label,
          textAlign: TextAlign.center,
          style: KText.caption.copyWith(
            fontSize: 12,
            color: KColor.textMuted,
          ),
        ),
      ],
    );
  }
}

class _CueRow extends StatelessWidget {
  final int index;
  final String text;
  final bool isLast;
  const _CueRow({
    required this.index,
    required this.text,
    required this.isLast,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : KSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.05),
              border: Border.all(
                color: KColor.fg.withValues(alpha: KColor.isDark ? 0.14 : 0.16),
              ),
            ),
            child: Text(
              '$index',
              style: KText.numSmall.copyWith(
                color: KColor.textPrimary,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: KSpacing.md),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                text,
                style: KText.body.copyWith(fontSize: 14.5, height: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
