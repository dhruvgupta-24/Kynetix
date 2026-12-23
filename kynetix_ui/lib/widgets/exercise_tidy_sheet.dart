import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../models/exercise_definition.dart';
import '../models/workout_split.dart';
import '../services/exercise_duplicates.dart';
import '../services/exercise_identity.dart';
import '../services/exercise_library_service.dart';
import '../services/workout_service.dart';
import '../ui/k_toast.dart';
import 'exercise_media_widget.dart';

// ─── Merged exercises ─────────────────────────────────────────────────────────
// The one place for exercises that are the same one. On top, the pairs the
// app is not sure about, each with its two answers. Under them, everything
// already joined, with a way back for every copy.
//
// Moment: a pair is answered
//   change:  its row folds away (KMotion.standard), the ones below close up
//   haptic:  KHaptics.commit on "Merge", select on "Keep apart"
//   reduced motion: the row is simply gone

Future<void> showExerciseTidySheet(BuildContext context) {
  WorkoutService.instance.markMergesSeen();
  return showKSheet<void>(context: context, builder: (_) => const ExerciseTidySheet());
}

/// Joins [from] into [into] and offers the way back.
Future<void> mergeWithUndo(BuildContext context, Exercise from, Exercise into) async {
  final toaster = KToaster.of(context);
  final svc = WorkoutService.instance;
  await svc.mergeExercises([(from: from, into: into)]);
  toaster
      .show(
        'Merged into ${into.name}. One history now.',
        kind: KToastKind.success,
        actionLabel: 'Undo',
        onAction: () => svc.takeBackExerciseRule(from),
      )
      .ignore();
}

class ExerciseTidySheet extends StatefulWidget {
  const ExerciseTidySheet({super.key});

  @override
  State<ExerciseTidySheet> createState() => _ExerciseTidySheetState();
}

class _ExerciseTidySheetState extends State<ExerciseTidySheet> {
  final _svc = WorkoutService.instance;

  /// Every pair asked about while the sheet is open, in the order first
  /// seen: an answered one folds away in place instead of jumping out.
  final List<DuplicateSuggestion> _asked = [];

  /// Which merged exercise shows its copies.
  String? _open;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_changed);
    _collect();
  }

  @override
  void dispose() {
    _svc.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(_collect);
  }

  void _collect() {
    for (final s in _svc.duplicateSuggestions) {
      final at = _asked.indexWhere((x) => x.from.id == s.from.id);
      if (at < 0) {
        _asked.add(s);
      } else {
        _asked[at] = s;
      }
    }
  }

  Future<void> _merge(DuplicateSuggestion s) {
    KHaptics.commit();
    return mergeWithUndo(context, s.from, s.into);
  }

  Future<void> _mergeAll(List<DuplicateSuggestion> all) async {
    KHaptics.commit();
    final toaster = KToaster.of(context);
    await _svc.mergeExercises([for (final s in all) (from: s.from, into: s.into)]);
    toaster
        .show(
          'Merged ${all.length}. Each has one history now.',
          kind: KToastKind.success,
          actionLabel: 'Undo',
          onAction: () async {
            for (final s in all) {
              await _svc.takeBackExerciseRule(s.from);
            }
          },
        )
        .ignore();
  }

  Future<void> _keepApart(DuplicateSuggestion s) async {
    final toaster = KToaster.of(context);
    await _svc.keepApart(s.from, s.into);
    toaster
        .show('Kept apart. I won\'t ask again.', actionLabel: 'Undo', onAction: () => _svc.takeBackExerciseRule(s.from))
        .ignore();
  }

  Future<void> _splitOff(ExerciseMerge m) async {
    final toaster = KToaster.of(context);
    await _svc.keepApart(m.from, m.into);
    toaster
        .show(
          '${m.from.name} is on its own again, with its workouts.',
          actionLabel: 'Undo',
          onAction: () => _svc.mergeExercises([(from: m.from, into: m.into)]),
        )
        .ignore();
  }

  @override
  Widget build(BuildContext context) {
    final open = {for (final s in _svc.duplicateSuggestions) s.from.id};
    final asks = [for (final s in _asked) if (open.contains(s.from.id)) s];
    final merged = <String, List<ExerciseMerge>>{};
    for (final m in _svc.exerciseMerges) {
      merged.putIfAbsent(ExerciseIdentity.instance.idOf(m.from.id), () => []).add(m);
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KSheetHeader(
            'One exercise, one history',
            subtitle: 'Copies of the same exercise share their sets, bests and progress. Nothing is deleted.',
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.fromLTRB(
                KSpacing.p,
                0,
                KSpacing.p,
                KSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
              ),
              children: [
                KEaseSize(
                  alignment: Alignment.topCenter,
                  child: asks.isEmpty
                      ? const SizedBox(width: double.infinity)
                      : const KSectionTitle('Same exercise?', padding: EdgeInsets.only(top: KSpacing.xl)),
                ),
                for (final s in _asked)
                  KEaseSize(
                    key: ValueKey('ask-${s.from.id}'),
                    alignment: Alignment.topCenter,
                    child: open.contains(s.from.id)
                        ? _AskRow(
                            suggestion: s,
                            workouts: _svc.workoutsWith(s.from.id),
                            onMerge: () => _merge(s),
                            onApart: () => _keepApart(s),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                if (asks.length > 1) ...[
                  const SizedBox(height: KSpacing.md),
                  KButton(label: 'Merge all ${asks.length}', haptic: false, onTap: () => _mergeAll(asks)),
                ],
                if (merged.isNotEmpty)
                  const KSectionTitle('Merged', padding: EdgeInsets.only(top: KSpacing.xxl, bottom: KSpacing.xs)),
                for (final (i, e) in merged.entries.indexed) ...[
                  if (i > 0) const KHairline(),
                  _MergedRow(
                    key: ValueKey('merged-${e.key}'),
                    into: ExerciseIdentity.instance.canonical(e.value.first.into),
                    copies: e.value,
                    workouts: _svc.workoutsWith(e.key),
                    open: _open == e.key,
                    onTap: () {
                      KHaptics.select();
                      setState(() => _open = _open == e.key ? null : e.key);
                    },
                    onSplitOff: _splitOff,
                  ),
                ],
                if (asks.isEmpty && merged.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: KSpacing.xl),
                    child: Text(
                      'Nothing to merge. Every exercise you log is its own.',
                      style: KText.body.copyWith(color: KColor.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

ExerciseDefinition _definitionOf(Exercise e) =>
    ExerciseLibraryService.instance.getById(e.id) ?? ExerciseDefinition.fromExercise(e);

/// The demo's still, so a name can be checked against the movement.
class _Still extends StatelessWidget {
  const _Still(this.exercise);
  final Exercise exercise;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: ExerciseMediaWidget(
          definition: _definitionOf(exercise),
          height: 52,
          width: 52,
          borderRadius: KRadius.sm,
          showMuscleMapFallback: false,
          interactiveZoom: false,
          preferAnimation: false,
          showAttribution: false,
          fit: BoxFit.cover,
        ),
      );
}

class _AskRow extends StatelessWidget {
  const _AskRow({required this.suggestion, required this.workouts, required this.onMerge, required this.onApart});
  final DuplicateSuggestion suggestion;
  final int workouts;
  final VoidCallback onMerge, onApart;

  @override
  Widget build(BuildContext context) {
    final from = suggestion.from, into = suggestion.into;
    return Padding(
      padding: const EdgeInsets.only(top: KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Still(into),
              const SizedBox(width: KSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(from.name, style: KText.bodyMedium.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        text: 'Yours, ${workouts == 0 ? 'never logged' : plural(workouts, 'workout')}. Is it ',
                        children: [
                          TextSpan(
                            text: into.name,
                            style: TextStyle(color: KColor.textPrimary, fontWeight: FontWeight.w600),
                          ),
                          const TextSpan(text: '?'),
                        ],
                      ),
                      style: KText.caption.copyWith(fontSize: 13.5, height: 1.4, color: KColor.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 52 + KSpacing.md - 4),
            child: Wrap(
              spacing: KSpacing.lg,
              children: [
                KTextAction(
                  'Merge',
                  haptic: false,
                  semanticLabel: 'Merge ${from.name} into ${into.name}',
                  onTap: onMerge,
                ),
                KTextAction(
                  'Keep apart',
                  color: KColor.textSecondary,
                  semanticLabel: 'Keep ${from.name} apart from ${into.name}',
                  onTap: onApart,
                ),
              ],
            ),
          ),
          const KHairline(),
        ],
      ),
    );
  }
}

class _MergedRow extends StatelessWidget {
  const _MergedRow({
    super.key,
    required this.into,
    required this.copies,
    required this.workouts,
    required this.open,
    required this.onTap,
    required this.onSplitOff,
  });
  final Exercise into;
  final List<ExerciseMerge> copies;
  final int workouts;
  final bool open;
  final VoidCallback onTap;
  final ValueChanged<ExerciseMerge> onSplitOff;

  @override
  Widget build(BuildContext context) {
    final facts = '${plural(copies.length, 'copy', plural: 'copies')} joined'
        '${workouts == 0 ? '' : ', ${plural(workouts, 'workout')} together'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          label: '${into.name}. $facts',
          onTap: onTap,
          excludeSemantics: true,
          child: Pressable(
            onTap: onTap,
            scale: 0.985,
            borderRadius: KRadius.sm,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
              child: Row(
                children: [
                  _Still(into),
                  const SizedBox(width: KSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(into.name, style: KText.bodyMedium.copyWith(fontSize: 15, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(facts, style: KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary)),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: KMotion.of(context, KMotion.quick),
                    curve: KMotion.easeOut,
                    child: Icon(Icons.keyboard_arrow_down_rounded, size: 22, color: KColor.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        KEaseSize(
          alignment: Alignment.topCenter,
          child: !open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsetsDirectional.only(start: 52 + KSpacing.md, bottom: KSpacing.sm),
                  child: Column(
                    children: [
                      for (final m in copies)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                m.auto ? '${m.from.name}, same name' : m.from.name,
                                style: KText.caption.copyWith(fontSize: 13.5, color: KColor.textSecondary),
                              ),
                            ),
                            KTextAction(
                              'Split off',
                              semanticLabel: 'Split ${m.from.name} off ${into.name}',
                              onTap: () => onSplitOff(m),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
