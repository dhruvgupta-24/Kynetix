import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import '../models/workout_split.dart';
import '../models/exercise_definition.dart';
import '../services/exercise_library_service.dart';
import '../services/exercise_search_engine.dart';
import '../services/user_exercise_preferences_service.dart';
import '../services/workout_service.dart';
import '../screens/exercise_detail_sheet.dart';
import '../screens/workout_setup_screen.dart' show showCreateCustomExerciseSheet;
import '../config/app_theme.dart';
import 'exercise_media_widget.dart';
import 'exercise_tidy_sheet.dart';

/// Shows the relevance-ranked Kynetix Exercise Discovery Picker.
/// Features intelligent multi-signal ranking, alias resolution, instant favorites,
/// recents prioritization, and clean display names across the 1,300+ catalog.
Future<Exercise?> showExercisePickerSheet(
  BuildContext context, {
  List<Exercise>? initialAvailableExercises,
  Set<String>? excludeIds,
  String title = 'Add an exercise',
  bool canCreate = true,
}) {
  return showKSheet<Exercise>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => ExercisePickerSheet(excludeIds: excludeIds, title: title, canCreate: canCreate),
  );
}

class ExercisePickerSheet extends StatefulWidget {
  final Set<String>? excludeIds;
  final String title;

  /// Whether "Create a custom exercise" is offered (not when the question is
  /// which existing exercise something is).
  final bool canCreate;

  const ExercisePickerSheet({
    super.key,
    this.excludeIds,
    this.title = 'Add an exercise',
    this.canCreate = true,
  });

  @override
  State<ExercisePickerSheet> createState() => _ExercisePickerSheetState();
}

// ─── Flat list entries (lazy ListView.builder) ────────────────────────────────

sealed class _Entry {
  const _Entry();
}

final class _HeaderEntry extends _Entry {
  const _HeaderEntry(this.title, this.accent, this.icon);
  final String title;
  final Color accent;
  final IconData icon;
}

final class _DidYouMeanEntry extends _Entry {
  const _DidYouMeanEntry(this.definition);
  final ExerciseDefinition definition;
}

/// The way to the merged exercises, with what is new there.
final class _TidyEntry extends _Entry {
  const _TidyEntry();
}

final class _RowEntry extends _Entry {
  const _RowEntry(this.result, {required this.isBest});
  final ExerciseSearchResult result;
  final bool isBest;
}

class _ExercisePickerSheetState extends State<ExercisePickerSheet> {
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;

  /// One scored search of the ~1,400-movement catalog takes longer than a
  /// frame on a phone (about 33 ms in a debug test run), so typing waits for
  /// a short pause before searching; the typed letter itself shows at once.
  static const Duration _searchPause = Duration(milliseconds: 100);
  Timer? _searchDebounce;

  /// Whether the field is empty (drives the clear button without rebuilding
  /// the sheet on every keystroke).
  bool _fieldEmpty = true;

  /// The query the list was searched for (lags the field by [_searchPause]).
  String _query = '';
  String _selectedCategory = 'ALL';
  String _selectedEquipment = 'ALL';

  List<ExerciseSearchResult> _cachedResults = [];
  Map<String, int> _cachedCatCounts = {};
  Map<String, int> _cachedEqCounts = {};
  Set<String> _splitIds = const {};
  Set<String> _recentIds = const {};

  final ScrollController _resultsScroll = ScrollController();

  /// Live favourites, for the hearts: a toggle repaints only them.
  final ValueNotifier<Set<String>> _favs = ValueNotifier<Set<String>>(const <String>{});

  /// Favourites as the sheet opened. This is what orders the list, so a
  /// heart never re-sorts the rows under the thumb; a toggle moves its row
  /// the next time the picker opens.
  Set<String> _favOrder = const {};

  static const List<String> _categories = [
    'ALL',
    'Chest',
    'Back',
    'Shoulders',
    'Arms',
    'Legs',
    'Core',
    'Cardio',
  ];

  static const List<String> _equipmentGroups = [
    'ALL',
    'Barbell',
    'Dumbbell',
    'Cable',
    'Machine',
    'Bodyweight',
    'Band',
    'Kettlebell',
  ];

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();

    _searchController.addListener(_onSearchChanged);
    _searchFocusNode.addListener(_onFocusChanged);
    ExerciseLibraryService.instance.addListener(_onLibraryUpdated);

    final prefs = UserExercisePreferencesService.instance;
    _favs.value = prefs.favorites;
    _favOrder = _favs.value;
    prefs.initialize().then((_) {
      // First open of the app: the saved favourites land after the list.
      if (!mounted || setEquals(prefs.favorites, _favOrder)) return;
      setState(() {
        _favs.value = prefs.favorites;
        _favOrder = _favs.value;
        _recomputeData();
      });
    });

    _recomputeData();

    // Ensure async initialization finishes and updates data deterministically
    ExerciseLibraryService.instance.initialize().then((_) {
      if (mounted) {
        _recomputeData();
      }
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchFocusNode.removeListener(_onFocusChanged);
    ExerciseLibraryService.instance.removeListener(_onLibraryUpdated);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _resultsScroll.dispose();
    _favs.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onSearchChanged() {
    final text = _searchController.text;
    if (text.isEmpty != _fieldEmpty) {
      setState(() => _fieldEmpty = text.isEmpty);
    }
    _searchDebounce?.cancel();
    if (_query == text) return;
    // Clearing is instant; typing searches once the letters pause.
    if (text.trim().isEmpty) {
      _applyQuery(text);
    } else {
      _searchDebounce = Timer(_searchPause, () => _applyQuery(text));
    }
  }

  void _applyQuery(String text) {
    _searchDebounce?.cancel();
    if (!mounted || _query == text) return;
    setState(() {
      _query = text;
      _recomputeData();
    });
    // A new query starts at its best match, wherever the last list was.
    for (final p in _resultsScroll.positions) {
      if (p.pixels != 0) p.jumpTo(0);
    }
  }

  void _onLibraryUpdated() {
    if (mounted) {
      setState(() {
        _recomputeData();
      });
    }
  }

  void _recomputeData() {
    final splitIds = WorkoutService.instance.split.days
        .expand((d) => d.exercises)
        .map((e) => e.id)
        .toSet();
    final recentIds = UserExercisePreferencesService.instance.getRecentExerciseIds().toSet();
    _splitIds = splitIds;
    _recentIds = recentIds;

    final lib = ExerciseLibraryService.instance;
    if (_query.trim().isEmpty) {
      _cachedResults = lib.searchDetailed(
        query: _query,
        category: _selectedCategory,
        equipmentGroup: _selectedEquipment,
        excludeIds: widget.excludeIds,
        splitExerciseIds: splitIds,
        recentExerciseIds: recentIds,
        limit: 150,
      );
      _cachedCatCounts = lib.getCategoryCounts(
        query: _query,
        equipmentGroup: _selectedEquipment,
        excludeIds: widget.excludeIds,
      );
      _cachedEqCounts = lib.getEquipmentCounts(
        query: _query,
        category: _selectedCategory,
        excludeIds: widget.excludeIds,
      );
      return;
    }

    // Typing: one scored search, for the list. The chips drop their counts
    // while a query is in (each count was another full search of the
    // catalog, up to three per keystroke).
    _cachedResults = lib.searchDetailed(
      query: _query,
      category: _selectedCategory,
      equipmentGroup: _selectedEquipment,
      excludeIds: widget.excludeIds,
      splitExerciseIds: splitIds,
      recentExerciseIds: recentIds,
      limit: 150,
    );
  }

  void _selectExercise(ExerciseDefinition def) {
    KHaptics.commit();
    UserExercisePreferencesService.instance.recordSelection(def.id);
    // A custom exercise comes back exactly as the user made it (type, rep
    // range, notes), not rebuilt from its search entry.
    final own = WorkoutService.instance.customExercises.where((e) => e.id == def.id).firstOrNull;
    Navigator.of(context).pop(own ?? def.toExercise());
  }

  void _toggleFavorite(String exerciseId) {
    KHaptics.select();
    final prefs = UserExercisePreferencesService.instance;
    prefs.toggleFavorite(exerciseId); // saved in the background
    // Only the hearts listen; the list keeps its order (see _favOrder).
    _favs.value = prefs.favorites;
  }

  Future<void> _createCustomExercise() async {
    final navigator = Navigator.of(context);
    // What was searched for and not found is most likely the name to give it.
    final ex = await showCreateCustomExerciseSheet(context, name: _query.trim());
    if (!mounted || ex == null) return;
    UserExercisePreferencesService.instance.recordSelection(ex.id);
    navigator.pop(ex);
  }

  void _applySuggestion(String name) {
    KHaptics.select();
    _searchController.value = TextEditingValue(
      text: name,
      selection: TextSelection.collapsed(offset: name.length),
    );
    // A tapped correction is a decision, not typing: search at once.
    _applyQuery(name);
  }

  /// The user's custom exercises under the current filters, newest first.
  List<ExerciseSearchResult> _ownExercises() {
    final exclude = widget.excludeIds ?? const <String>{};
    return [
      for (final def in ExerciseLibraryService.instance.customDefinitions.reversed)
        if (!exclude.contains(def.id) &&
            (_selectedCategory == 'ALL' || def.category == _selectedCategory) &&
            (_selectedEquipment == 'ALL' || def.equipmentGroup == _selectedEquipment))
          ExerciseSearchResult(
            definition: def,
            score: 0,
            isBestMatch: false,
            matchReason: const MatchReason(MatchReasonType.categoryMatch, 'Your exercise'),
          ),
    ];
  }

  List<_Entry> _buildEntries({
    required bool isSearching,
    required List<ExerciseSearchResult> bestMatches,
    required List<ExerciseSearchResult> otherMatches,
  }) {
    final entries = <_Entry>[];
    if (isSearching) {
      // BEST MATCHES SECTION (when searching)
      if (bestMatches.isNotEmpty) {
        entries.add(_HeaderEntry(
          bestMatches.length > 1 ? 'Best matches' : 'Best match',
          KColor.textPrimary,
          Icons.verified_rounded,
        ));
        entries.addAll(bestMatches.map((r) => _RowEntry(r, isBest: true)));
        if (otherMatches.isNotEmpty) {
          entries.add(_HeaderEntry(
            'Other matches (${otherMatches.length})',
            KColor.textMuted,
            Icons.search_rounded,
          ));
        }
      } else if (otherMatches.isNotEmpty &&
          otherMatches.first.matchReason.type == MatchReasonType.typoCorrection) {
        // Only fuzzy hits: offer the closest name as a one-tap correction.
        entries.add(_DidYouMeanEntry(otherMatches.first.definition));
      }
      // OTHER MATCHES / ALL RESULTS
      entries.addAll(otherMatches.map((r) => _RowEntry(r, isBest: false)));
      return entries;
    }

    // Empty query: your own exercises → favourites → recent → everything
    // else (popular first). Customs are listed in full: the popularity cap
    // on the browse list would otherwise hide them.
    final own = _ownExercises();
    final ownIds = {for (final r in own) r.definition.id};
    final favs = <ExerciseSearchResult>[];
    final recents = <ExerciseSearchResult>[];
    final rest = <ExerciseSearchResult>[];
    final svc = WorkoutService.instance;
    if (widget.canCreate && (svc.exerciseMerges.isNotEmpty || svc.duplicateSuggestions.isNotEmpty)) {
      entries.add(const _TidyEntry());
    }
    if (own.isNotEmpty) {
      entries.add(_HeaderEntry('Your exercises', KColor.ember, Icons.person_rounded));
      entries.addAll(own.map((r) => _RowEntry(r, isBest: false)));
    }
    for (final r in otherMatches) {
      if (ownIds.contains(r.definition.id)) continue;
      if (_favOrder.contains(r.definition.id)) {
        favs.add(r);
      } else if (_recentIds.contains(r.definition.id)) {
        recents.add(r);
      } else {
        rest.add(r);
      }
    }
    if (favs.isEmpty && recents.isEmpty && own.isEmpty) {
      entries.addAll(rest.map((r) => _RowEntry(r, isBest: false)));
      return entries;
    }
    if (favs.isNotEmpty) {
      entries.add(_HeaderEntry('Favourites', KColor.ember, Icons.favorite_rounded));
      entries.addAll(favs.map((r) => _RowEntry(r, isBest: false)));
    }
    if (recents.isNotEmpty) {
      entries.add(_HeaderEntry('Recent', KColor.textSecondary, Icons.history_rounded));
      entries.addAll(recents.map((r) => _RowEntry(r, isBest: false)));
    }
    if (rest.isNotEmpty) {
      entries.add(_HeaderEntry('All movements', KColor.textMuted, Icons.grid_view_rounded));
      entries.addAll(rest.map((r) => _RowEntry(r, isBest: false)));
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    // Size and text scale only: the keyboard's inset is read by
    // [_KeyboardInset] alone, so its slide never rebuilds the sheet.
    final screenHeight = MediaQuery.sizeOf(context).height;
    final textScaler = MediaQuery.textScalerOf(context);

    final isSearching = _query.trim().isNotEmpty;
    final bestMatches = isSearching
        ? _cachedResults.where((r) => r.isBestMatch).toList()
        : <ExerciseSearchResult>[];
    final otherMatches = isSearching
        ? _cachedResults.where((r) => !r.isBestMatch).toList()
        : _cachedResults;

    final isEmpty = _cachedResults.isEmpty;
    // Result-group key: the list fades in when the mode or a filter changes.
    // Typing never changes it, so the rows update in place as letters land.
    final mode = isEmpty ? 'empty' : (isSearching ? 'search' : 'browse');
    final groupKey = '$mode|$_selectedCategory|$_selectedEquipment';

    // 48dp rows so every filter chip is a full-size touch target.
    final chipRowHeight = textScaler.scale(48).clamp(48.0, 80.0);

    return PopScope(
      canPop: !_searchFocusNode.hasFocus,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_searchFocusNode.hasFocus) {
          _searchFocusNode.unfocus();
        }
      },
      child: _KeyboardInset(
        child: Container(
          constraints: BoxConstraints(maxHeight: screenHeight * 0.90),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: KColor.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: KColor.isDark
                ? Border(top: BorderSide(color: KColor.fg.withValues(alpha: 0.10)))
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 1. Drag handle & Header
              const KDragHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(KSpacing.lg, 0, KSpacing.xs, KSpacing.xs),
                child: Row(
                  children: [
                    const _TrainBadge(icon: Icons.fitness_center_rounded),
                    const SizedBox(width: KSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              widget.title,
                              style: KText.h3.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded, color: KColor.textSecondary, size: 22),
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      padding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),

              // 2. Multi-Token Relevance Search Bar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
                child: AnimatedContainer(
                  duration: KMotion.of(context, KMotion.standard),
                  curve: KMotion.emphasizedCurve,
                  decoration: BoxDecoration(
                    borderRadius: KRadius.md,
                    boxShadow: KColor.isDark ? const [] : KShadow.card,
                  ),
                  child: TextField(
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    style: KText.body.copyWith(color: KColor.textPrimary, height: 1.3),
                    cursorColor: KColor.textPrimary,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search 1,300+ moves, like "bench" or "t bar"',
                      hintStyle: KText.body.copyWith(color: KColor.textMuted, fontSize: 14, height: 1.3),
                      prefixIcon: AnimatedSwitcher(
                        duration: KMotion.of(context, KMotion.quick),
                        child: Icon(
                          Icons.search_rounded,
                          key: ValueKey(_searchFocusNode.hasFocus),
                          color: _searchFocusNode.hasFocus ? KColor.textPrimary : KColor.textMuted,
                          size: 20,
                        ),
                      ),
                      suffixIcon: !_fieldEmpty
                          ? IconButton(
                              tooltip: 'Clear search',
                              icon: Icon(Icons.clear_rounded, color: KColor.textSecondary, size: 18),
                              onPressed: () {
                                _searchController.clear();
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: KColor.isDark ? KColor.card : KColor.cardHigh,
                      contentPadding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.md),
                      border: OutlineInputBorder(
                        borderRadius: KRadius.md,
                        borderSide: BorderSide(color: _hairline()),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: KRadius.md,
                        borderSide: BorderSide(color: _hairline()),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: KRadius.md,
                        borderSide: BorderSide(color: KColor.textPrimary, width: 1.4),
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: KSpacing.xs),

              // 3. Dynamic Category Chips Carousel
              SizedBox(
                height: chipRowHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg),
                  itemCount: _categories.length,
                  itemBuilder: (context, i) {
                    final cat = _categories[i];
                    final isSelected = _selectedCategory.toUpperCase() == cat.toUpperCase();
                    final name = cat == 'ALL' ? 'All' : cat;

                    return Padding(
                      padding: const EdgeInsets.only(right: KSpacing.sm),
                      child: _filterChip(
                        // Counts only while browsing; a query hides them.
                        label: isSearching ? name : '$name (${_cachedCatCounts[cat] ?? 0})',
                        isSelected: isSelected,
                        accent: KColor.ink,
                        onSelected: (selected) {
                          KHaptics.select();
                          setState(() {
                            _selectedCategory = selected ? cat : 'ALL';
                            _recomputeData();
                          });
                        },
                      ),
                    );
                  },
                ),
              ),

              // 4. Dynamic Equipment Chips Carousel
              SizedBox(
                height: chipRowHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg),
                  itemCount: _equipmentGroups.length,
                  itemBuilder: (context, i) {
                    final eq = _equipmentGroups[i];
                    final isSelected = _selectedEquipment.toUpperCase() == eq.toUpperCase();
                    final name = eq == 'ALL' ? 'All' : eq;

                    return Padding(
                      padding: const EdgeInsets.only(right: KSpacing.sm),
                      child: _filterChip(
                        label: isSearching ? name : '$name (${_cachedEqCounts[eq] ?? 0})',
                        isSelected: isSelected,
                        accent: KColor.ink,
                        onSelected: (selected) {
                          KHaptics.select();
                          setState(() {
                            _selectedEquipment = selected ? eq : 'ALL';
                            _recomputeData();
                          });
                        },
                      ),
                    );
                  },
                ),
              ),

              const SizedBox(height: KSpacing.xs),

              // 5. Add Custom Exercise Quick Bar
              if (widget.canCreate) Padding(
                padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg),
                child: Semantics(
                  button: true,
                  label: 'Create a custom exercise',
                  // excludeSemantics drops the InkWell's tap: re-expose it.
                  onTap: _createCustomExercise,
                  excludeSemantics: true,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: _createCustomExercise,
                      borderRadius: KRadius.md,
                      child: Ink(
                        padding: const EdgeInsets.symmetric(horizontal: KSpacing.md, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.transparent,
                          borderRadius: KRadius.md,
                          border: Border.all(
                            color: KColor.fg.withValues(alpha: KColor.isDark ? 0.16 : 0.18),
                            width: 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: KShade.convex(KColor.ink),
                              ),
                              child: Icon(Icons.add_rounded, color: KColor.onInk, size: 16),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Create a custom exercise',
                                style: KText.bodyMedium.copyWith(
                                  color: KColor.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(Icons.arrow_forward_ios_rounded, color: KColor.textMuted, size: 12),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: KSpacing.sm),
              Divider(height: 1, color: _hairline()),

              // 6. Ranked Exercise List View
              Flexible(
                // Opacity only: the new group fades in quickly and the old
                // one leaves at once, so two lists never overlap.
                child: AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.quick),
                  reverseDuration: Duration.zero,
                  switchInCurve: KMotion.easeOut,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.topCenter,
                    children: [...previous, ?current],
                  ),
                  transitionBuilder: (child, animation) =>
                      FadeTransition(opacity: animation, child: child),
                  child: KeyedSubtree(
                    key: ValueKey(groupKey),
                    child: isEmpty
                        ? _buildZeroResultsView(context)
                        : _buildResultsList(
                            _buildEntries(
                              isSearching: isSearching,
                              bestMatches: bestMatches,
                              otherMatches: otherMatches,
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterChip({
    required String label,
    required bool isSelected,
    required Color accent,
    required ValueChanged<bool> onSelected,
  }) {
    return ChoiceChip(
      label: Text(
        label,
        style: KText.caption.copyWith(
          color: isSelected ? KColor.onInk : KColor.textSecondary,
          fontSize: 13,
          // One weight either way, so selecting a chip never changes its
          // width and nudges the row (bold text, if asked for, wins).
          fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.w700 : FontWeight.w600,
          height: 1.2,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      selected: isSelected,
      showCheckmark: false,
      selectedColor: accent,
      backgroundColor: KColor.isDark ? KColor.card : KColor.cardHigh,
      side: BorderSide(
        color: isSelected ? accent : _hairline(),
        width: 1,
      ),
      shape: StadiumBorder(
        side: BorderSide(
          color: isSelected ? accent : _hairline(),
          width: 1,
        ),
      ),
      // Padded = 48dp hit area around the compact visual chip.
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.compact,
      labelPadding: const EdgeInsets.symmetric(horizontal: 6),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
      onSelected: onSelected,
    );
  }

  Widget _buildResultsList(List<_Entry> entries) {
    // Rows are keyed by exercise, so a row that moves while typing keeps its
    // element (and its decoded thumbnail) instead of showing another row's
    // photo. One key per exercise: a repeat keeps no key.
    final rowKeys = List<Key?>.filled(entries.length, null);
    final indexOfKey = <Key, int>{};
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      if (e is! _RowEntry) continue;
      final key = ValueKey<String>('row-${e.result.definition.id}');
      if (indexOfKey.containsKey(key)) continue;
      indexOfKey[key] = i;
      rowKeys[i] = key;
    }
    return ListView.builder(
      controller: _resultsScroll,
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.only(
        top: KSpacing.xs,
        // viewPadding, not padding: the keyboard doesn't change it, so its
        // slide never rebuilds the sheet.
        bottom: KSpacing.lg + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: entries.length,
      findChildIndexCallback: (key) => indexOfKey[key],
      itemBuilder: (context, i) => switch (entries[i]) {
        _HeaderEntry(:final title, :final accent, :final icon) =>
          _buildSectionHeader(title, accent, icon),
        _DidYouMeanEntry(:final definition) => _buildDidYouMean(definition),
        _TidyEntry() => const _TidyRow(),
        _RowEntry(:final result, :final isBest) =>
          _buildExerciseRow(result, isBest: isBest, key: rowKeys[i]),
      },
    );
  }

  Widget _buildSectionHeader(String title, Color accentColor, IconData icon) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, 14, KSpacing.lg, 6),
      child: Row(
        children: [
          Icon(icon, size: 14, color: accentColor),
          const SizedBox(width: KSpacing.sm),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: KText.label.copyWith(
                  color: accentColor == KColor.textMuted ? KColor.textSecondary : accentColor,
                  fontSize: 13,
                  letterSpacing: 0,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDidYouMean(ExerciseDefinition def) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, 10, KSpacing.lg, KSpacing.xs),
      child: Semantics(
        button: true,
        label: 'Did you mean ${def.displayName}?',
        onTap: () => _applySuggestion(def.displayName),
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => _applySuggestion(def.displayName),
            borderRadius: KRadius.md,
            child: Ink(
              padding: const EdgeInsets.symmetric(horizontal: KSpacing.md, vertical: 14),
              decoration: BoxDecoration(
                gradient: KShade.raised(KColor.isDark ? KColor.card : KColor.cardHigh),
                borderRadius: KRadius.md,
                border: Border.all(color: _hairline(), width: 1),
              ),
              child: Row(
                children: [
                  Icon(Icons.spellcheck_rounded, size: 16, color: KColor.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        style: KText.body.copyWith(color: KColor.textSecondary, fontSize: 14, height: 1.35),
                        children: [
                          const TextSpan(text: 'Did you mean? '),
                          TextSpan(
                            text: def.displayName,
                            style: TextStyle(
                              color: KColor.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Icon(Icons.north_west_rounded, size: 14, color: KColor.textMuted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExerciseRow(ExerciseSearchResult result, {required bool isBest, Key? key}) {
    final def = result.definition;
    final isSplit = _splitIds.contains(def.id);
    // Why a row is here is worth a line only when its name doesn't show it.
    final why = _query.trim().isEmpty
        ? null
        : switch (result.matchReason.type) {
            MatchReasonType.aliasMatch => result.matchReason.label.replaceFirst('Alias: ', 'Also called '),
            MatchReasonType.synonymMatch => result.matchReason.label.replaceFirst('Shorthand: ', 'Matches '),
            MatchReasonType.typoCorrection => result.matchReason.label,
            _ => null,
          };

    return Material(
      key: key,
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => _selectExercise(def),
        child: Ink(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, 10, KSpacing.xs, 10),
          decoration: BoxDecoration(
            color: isBest ? KColor.fg.withValues(alpha: KColor.isDark ? 0.04 : 0.03) : null,
            border: Border(
              bottom: BorderSide(
                color: KColor.isDark ? KColor.fg.withValues(alpha: 0.06) : KColor.divider,
                width: 1,
              ),
            ),
          ),
          child: Row(
            children: [
              // Best matches carry an ink spine (shape cue, not just tint).
              if (isBest) ...[
                Container(
                  width: 3,
                  height: 34,
                  decoration: BoxDecoration(
                    borderRadius: KRadius.pill,
                    color: KColor.ink,
                  ),
                ),
                const SizedBox(width: KSpacing.sm),
              ],
              // Exercise Thumbnail Preview
              ExerciseMediaWidget(
                definition: def,
                height: 46,
                width: 46,
                borderRadius: KRadius.sm,
                showMuscleMapFallback: false,
                interactiveZoom: false,
                preferAnimation: false,
                showAttribution: false,
                fit: BoxFit.cover,
              ),
              const SizedBox(width: KSpacing.md),

              // Exercise info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            def.displayName,
                            style: KText.bodyMedium.copyWith(
                              color: KColor.textPrimary,
                              fontSize: 15,
                              fontWeight: isBest ? FontWeight.w700 : FontWeight.w600,
                              height: 1.3,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // Follows a toggle in place; the row doesn't move.
                        ValueListenableBuilder<Set<String>>(
                          valueListenable: _favs,
                          builder: (context, favs, _) => favs.contains(def.id)
                              ? Padding(
                                  padding: const EdgeInsetsDirectional.only(start: 6),
                                  child: ExcludeSemantics(
                                    child: Icon(Icons.favorite_rounded, color: KColor.ember, size: 14),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        if (isSplit) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: KColor.ink.withValues(alpha: KColor.isDark ? 0.10 : 0.07),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'In split',
                              style: KText.caption.copyWith(
                                color: KColor.textPrimary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          flex: 3,
                          child: Text(
                            def.equipment,
                            style: KText.caption.copyWith(color: KColor.textSecondary, fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Container(
                          width: 3,
                          height: 3,
                          decoration: BoxDecoration(color: KColor.textDisabled, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          flex: 3,
                          child: Text(
                            def.targetMuscle,
                            style: KText.caption.copyWith(color: KColor.textSecondary, fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                      ],
                    ),
                    if (why != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(why, style: KText.caption.copyWith(color: KColor.textMuted, fontSize: 13)),
                      ),
                  ],
                ),
              ),

              // Favourite toggle: only this heart (and the one by the name)
              // repaints; the glyph swap fades and settles from 85%.
              ValueListenableBuilder<Set<String>>(
                valueListenable: _favs,
                builder: (context, favs, _) {
                  final isFav = favs.contains(def.id);
                  return IconButton(
                    tooltip: isFav ? 'Remove from favourites' : 'Add to favourites',
                    icon: AnimatedSwitcher(
                      duration: KMotion.of(context, KMotion.quick),
                      switchInCurve: KMotion.easeOut,
                      switchOutCurve: KMotion.easeOut,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: ScaleTransition(
                          scale: anim.drive(Tween<double>(begin: 0.85, end: 1)),
                          child: child,
                        ),
                      ),
                      child: Icon(
                        isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        key: ValueKey(isFav),
                        color: isFav ? KColor.ember : KColor.textMuted,
                        size: 19,
                      ),
                    ),
                    onPressed: () => _toggleFavorite(def.id),
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    padding: EdgeInsets.zero,
                  );
                },
              ),

              // Detail Info Button
              IconButton(
                tooltip: 'Exercise details',
                icon: Icon(
                  Icons.info_outline_rounded,
                  color: KColor.textSecondary,
                  size: 19,
                ),
                onPressed: () {
                  showExerciseDetailSheet(context, definition: def);
                },
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                padding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _filtersOn => _selectedCategory != 'ALL' || _selectedEquipment != 'ALL';

  void _clearFilters() {
    KHaptics.select();
    setState(() {
      _selectedCategory = 'ALL';
      _selectedEquipment = 'ALL';
      _recomputeData();
    });
  }

  /// Nothing to show. With a filter on, the filter is the likely cause, so
  /// clearing it is the action; otherwise the query found nothing in the
  /// catalog and making your own is the way forward.
  Widget _buildZeroResultsView(BuildContext context) {
    final q = _query.trim();
    final filtered = _filtersOn;
    final String title;
    if (filtered) {
      title = q.isEmpty ? 'Nothing matches these filters' : 'Nothing matches "$q" with these filters';
    } else {
      title = q.isEmpty ? 'No exercises to show' : 'No catalog exercises match "$q"';
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(KSpacing.xxl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: KSpacing.lg),
          // Quiet hairline ring around the "nothing found" glyph.
          ExcludeSemantics(
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: KShade.raised(KColor.isDark ? KColor.card : KColor.cardHigh),
                border: Border.all(color: _hairline(), width: 1),
              ),
              child: Icon(
                filtered ? Icons.filter_alt_off_outlined : Icons.search_off_rounded,
                size: 32,
                color: KColor.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: KSpacing.lg),
          Text(
            title,
            style: KText.h3,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            filtered
                ? 'Clear the filters to see everything that matches.'
                : 'Check the spelling, or make your own.',
            style: KText.body.copyWith(color: KColor.textSecondary, fontSize: 14),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: KSpacing.xl),
          filtered
              ? KButton(
                  label: 'Clear filters',
                  icon: Icons.filter_alt_off_outlined,
                  onTap: _clearFilters,
                )
              : KButton(
                  label: 'Create a custom exercise',
                  icon: Icons.add_rounded,
                  onTap: _createCustomExercise,
                ),
        ],
      ),
    );
  }
}

// ─── Private pieces ───────────────────────────────────────────────────────────

/// Theme hairline: a whisper of white on Carbon, the warm paper border on Paper.
Color _hairline() => KColor.isDark ? KColor.fg.withValues(alpha: 0.09) : KColor.border;

/// Lifts the sheet above the keyboard. Only this reads the keyboard inset,
/// and its child is the same widget instance every frame, so the keyboard's
/// slide rebuilds this padding and nothing under it.
class _KeyboardInset extends StatelessWidget {
  const _KeyboardInset({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: child,
      );
}

class _TrainBadge extends StatelessWidget {
  const _TrainBadge({required this.icon});
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          borderRadius: KRadius.sm,
          color: KColor.ink.withValues(alpha: KColor.isDark ? 0.08 : 0.06),
          border: Border.all(color: KColor.ink.withValues(alpha: 0.20), width: 1),
        ),
        child: Icon(icon, color: KColor.ink, size: 20),
      ),
    );
  }
}

/// One quiet line above the person's own exercises: what was tidied, or what
/// the app would like to ask. Stays as the way back to every merge.
class _TidyRow extends StatelessWidget {
  const _TidyRow();

  @override
  Widget build(BuildContext context) {
    final svc = WorkoutService.instance;
    final fresh = svc.newMerges, asks = svc.duplicateSuggestions.length, merged = svc.exerciseMerges.length;
    final (title, detail) = switch ((fresh, asks)) {
      (> 0, _) => (
          'Tidied up ${plural(fresh, 'duplicate')}',
          asks > 0 ? 'Their history is together now. $asks more to check.' : 'Their history is together now.',
        ),
      (_, > 0) => ('${plural(asks, 'exercise looks', plural: 'exercises look')} the same', 'Merge them to join their history.'),
      _ => ('Merged exercises', plural(merged, 'copy', plural: 'copies')),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg),
      child: KOptionRow(
        icon: Icons.merge_rounded,
        title: title,
        subtitle: detail,
        onTap: () => showExerciseTidySheet(context),
      ),
    );
  }
}

