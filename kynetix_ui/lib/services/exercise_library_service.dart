import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import '../data/exercise_classification.dart';
import '../models/exercise_definition.dart';
import '../models/workout_split.dart';
import 'exercise_search_engine.dart';
import 'exercise_display_enhancer.dart';
import 'exercise_duplicates.dart';
import 'exercise_identity.dart';

/// Singleton service managing the comprehensive 1,300+ exercise library,
/// fast multi-token fuzzy search, dynamic categorical & equipment filters,
/// and custom exercise indexing.
/// Parses and display-enhances the bundled library. Pure and top-level so it
/// can run in a background isolate.
typedef _ParsedLibrary = ({
  List<ExerciseDefinition> defs,
  ExerciseSearchIndex index,
  Map<String, Exercise?> names,
  List<NamedExercise> named,
});

_ParsedLibrary _parseLibraryJson(String jsonString) {
  final List<dynamic> parsed = jsonDecode(jsonString) as List<dynamic>;
  final defs = parsed.map((item) {
    final def = ExerciseDefinition.fromJson(item as Map<String, dynamic>);
    final displayName = ExerciseDisplayEnhancer.deriveDisplayName(def.canonicalName, def.equipment);
    final enhancedAliases = ExerciseDisplayEnhancer.buildEnhancedAliases(def);
    return ExerciseDefinition(
      id: def.id,
      name: def.canonicalName,
      canonicalName: def.canonicalName,
      displayName: displayName,
      category: def.category,
      bodyPart: def.bodyPart,
      equipment: def.equipment,
      equipmentGroup: def.equipmentGroup,
      targetMuscle: def.targetMuscle,
      muscleGroup: def.muscleGroup,
      secondaryMuscles: def.secondaryMuscles,
      instructions: def.instructions,
      aliases: enhancedAliases,
      exerciseType: def.exerciseType,
      imageRef: def.imageRef,
      gifRef: def.gifRef,
      notes: def.notes,
      defaultTargetSets: def.defaultTargetSets,
      defaultRepMin: def.defaultRepMin,
      defaultRepMax: def.defaultRepMax,
    );
  }).toList();
  final once = onceEach(defs);
  return (
    defs: once,
    index: ExerciseSearchIndex(once),
    names: ExerciseDuplicates.libraryNames(once),
    named: ExerciseDuplicates.named(once),
  );
}

/// The catalog with every exercise in it once. The file lists the popular
/// ones twice (the app's own entry and the dataset's, with the same demo);
/// the app's stays and also answers to the dataset's name. The exercises of
/// the app's own plans that the file lacks join, with the details of the
/// dataset entry they are.
List<ExerciseDefinition> onceEach(List<ExerciseDefinition> all) {
  final byId = {for (final d in all) d.id: d};
  final names = {for (final e in deduplicatedLibrary) e.id: e.name};
  final folded = <String, List<ExerciseDefinition>>{};
  ExerciseIdentity.libraryTwins.forEach((twin, own) {
    final d = byId[twin];
    if (d != null) folded.putIfAbsent(own, () => []).add(d);
  });

  ExerciseDefinition named(ExerciseDefinition d, String id, String name, List<ExerciseDefinition> also) {
    final aliases = {
      ...d.aliases,
      for (final x in also) ...[x.canonicalName.toLowerCase(), x.displayName.toLowerCase(), ...x.aliases],
      if (names[id] case final plain?) plain.toLowerCase(),
    }..remove(name.toLowerCase());
    return ExerciseDefinition(
      id: id,
      name: name,
      canonicalName: name,
      displayName: name == d.canonicalName ? d.displayName : name,
      category: d.category,
      bodyPart: d.bodyPart,
      equipment: d.equipment,
      equipmentGroup: d.equipmentGroup,
      targetMuscle: d.targetMuscle,
      muscleGroup: d.muscleGroup,
      secondaryMuscles: d.secondaryMuscles.isEmpty && also.isNotEmpty ? also.first.secondaryMuscles : d.secondaryMuscles,
      instructions: also.isNotEmpty && also.first.instructions.isNotEmpty ? also.first.instructions : d.instructions,
      aliases: aliases.toList(),
      exerciseType: d.exerciseType,
      imageRef: d.imageRef,
      gifRef: d.gifRef,
      notes: d.notes,
      defaultTargetSets: d.defaultTargetSets,
      defaultRepMin: d.defaultRepMin,
      defaultRepMax: d.defaultRepMax,
    );
  }

  final out = <ExerciseDefinition>[];
  for (final d in all) {
    final own = ExerciseIdentity.libraryTwins[d.id];
    // Folded, unless this is an old id whose entry only the dataset has.
    if (own != null && (byId.containsKey(own) || ExerciseIdentity.planExercises.containsKey(own))) continue;
    final also = folded[d.id];
    out.add(also == null ? d : named(d, d.id, d.canonicalName, also));
  }
  ExerciseIdentity.planExercises.forEach((id, from) {
    final d = byId[from];
    if (d == null || byId.containsKey(id)) return;
    out.add(named(d, id, names[id] ?? d.canonicalName, folded[id] ?? const []));
  });
  return out;
}

class ExerciseLibraryService extends ChangeNotifier {
  ExerciseLibraryService._();
  static final ExerciseLibraryService instance = ExerciseLibraryService._();

  static const String _kAssetPath = 'assets/data/exercises_library.json';

  bool _initialized = false;
  bool get isInitialized => _initialized;

  List<ExerciseDefinition> _allDefinitions = [];
  final Map<String, ExerciseDefinition> _byId = {};
  final List<ExerciseDefinition> _customDefinitions = [];

  List<ExerciseDefinition> get allDefinitions {
    if (!_initialized && _allDefinitions.isEmpty) {
      _loadFallbackSync();
    }
    return List.unmodifiable([..._customDefinitions, ..._allDefinitions]);
  }

  /// The built-in exercises alone, without the person's own.
  List<ExerciseDefinition> get catalog {
    if (!_initialized && _allDefinitions.isEmpty) {
      _loadFallbackSync();
    }
    return _allDefinitions;
  }

  Map<String, Exercise?> _names = const {};
  List<NamedExercise> _named = const [];

  /// The built-in exercise each name belongs to (see
  /// [ExerciseDuplicates.libraryNames]), worked out off the UI thread as the
  /// catalog loads.
  Map<String, Exercise?> get names => _names;
  List<NamedExercise> get named => _named;

  Future<void>? _initFuture;

  /// Initialize and load the 1,300+ exercise database into memory.
  Future<void> initialize() {
    if (_initialized) return Future.value();
    _initFuture ??= _doInitialize();
    return _initFuture!;
  }

  Future<void> _doInitialize() async {
    try {
      final jsonString = await rootBundle.loadString(_kAssetPath);
      // 1.5 MB of JSON: decode and enhance off the UI isolate so first
      // frames and the boot loader never stall on it.
      final parsed = await compute(_parseLibraryJson, jsonString,
          debugLabel: 'parseExerciseLibrary');
      _allDefinitions = parsed.defs;
      _names = parsed.names;
      _named = parsed.named;

      _byId.clear();
      for (final def in _allDefinitions) {
        _byId[def.id] = def;
      }
      ExerciseIdentity.instance.inCatalog = (id) => _byId[id]?.toExercise();
      // Lets saved exercises be labelled by their library equipment.
      ExerciseClassifier.registerLibraryEquipment({
        for (final def in _allDefinitions) def.id: def.equipment,
      });
      _initialized = true;
      if (_customDefinitions.isEmpty) {
        ExerciseSearchEngine.instance.setPrebuiltIndex(parsed.index);
      } else {
        ExerciseSearchEngine.instance.setDefinitions(allDefinitions);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('ExerciseLibraryService asset load fallback: $e');
      _loadFallbackSync();
      _initialized = true;
      ExerciseSearchEngine.instance.setDefinitions(allDefinitions);
      notifyListeners();
    }
  }

  /// Synchronous fallback when running in headless unit tests or before async initialization.
  void _loadFallbackSync() {
    if (_allDefinitions.isNotEmpty) return;
    _allDefinitions = deduplicatedLibrary.map((ex) {
      final def = ExerciseDefinition.fromExercise(ex);
      final displayName = ExerciseDisplayEnhancer.deriveDisplayName(def.canonicalName, def.equipment);
      final enhancedAliases = ExerciseDisplayEnhancer.buildEnhancedAliases(def);
      return ExerciseDefinition(
        id: def.id,
        name: def.canonicalName,
        canonicalName: def.canonicalName,
        displayName: displayName,
        category: def.category,
        bodyPart: def.bodyPart,
        equipment: def.equipment,
        equipmentGroup: def.equipmentGroup,
        targetMuscle: def.targetMuscle,
        muscleGroup: def.muscleGroup,
        secondaryMuscles: def.secondaryMuscles,
        instructions: def.instructions,
        aliases: enhancedAliases,
        exerciseType: def.exerciseType,
        notes: def.notes,
      );
    }).toList();

    _byId.clear();
    for (final def in _allDefinitions) {
      _byId[def.id] = def;
    }
    ExerciseSearchEngine.instance.setDefinitions(allDefinitions);
  }

  /// Retrieve definition by ID, checking custom definitions first, then
  /// built-ins. An id folded into another exercise answers with that one.
  ExerciseDefinition? getById(String asked) {
    final id = ExerciseIdentity.instance.idOf(asked);
    if (!_initialized && _allDefinitions.isEmpty) {
      _loadFallbackSync();
    }
    for (final c in _customDefinitions) {
      if (c.id == id) return c;
    }
    return _byId[id];
  }

  /// Register user-created custom exercises so they are instantly searchable.
  void registerCustomExercises(List<Exercise> customs) {
    _customDefinitions.clear();
    for (final ex in customs) {
      final def = ExerciseDefinition.fromExercise(ex);
      final displayName = ExerciseDisplayEnhancer.deriveDisplayName(def.canonicalName, def.equipment);
      final enhancedAliases = ExerciseDisplayEnhancer.buildEnhancedAliases(def);
      _customDefinitions.add(
        ExerciseDefinition(
          id: def.id,
          name: def.canonicalName,
          canonicalName: def.canonicalName,
          displayName: displayName,
          category: def.category,
          bodyPart: def.bodyPart,
          equipment: def.equipment,
          equipmentGroup: def.equipmentGroup,
          targetMuscle: def.targetMuscle,
          muscleGroup: def.muscleGroup,
          secondaryMuscles: def.secondaryMuscles,
          instructions: def.instructions,
          aliases: enhancedAliases,
          exerciseType: def.exerciseType,
          notes: def.notes,
        ),
      );
    }
    // Before the catalog loads, initialize() indexes these with it; building
    // the index now would force the slow synchronous fallback.
    if (_initialized || _allDefinitions.isNotEmpty) {
      ExerciseSearchEngine.instance.setDefinitions(allDefinitions);
    }
    notifyListeners();
  }

  /// The user's own exercises, newest last.
  List<ExerciseDefinition> get customDefinitions => List.unmodifiable(_customDefinitions);

  /// Detailed relevance-ranked search returning scored results with match reasons.
  List<ExerciseSearchResult> searchDetailed({
    String query = '',
    String? category,
    String? equipmentGroup,
    Set<String>? excludeIds,
    Set<String>? splitExerciseIds,
    Set<String>? recentExerciseIds,
    int limit = 100,
  }) {
    if (!_initialized && _allDefinitions.isEmpty) {
      _loadFallbackSync();
    }
    return ExerciseSearchEngine.instance.search(
      allDefinitions: allDefinitions,
      query: query,
      category: category,
      equipmentGroup: equipmentGroup,
      excludeIds: excludeIds,
      splitExerciseIds: splitExerciseIds,
      recentExerciseIds: recentExerciseIds,
      limit: limit,
    );
  }

  /// Relevance-Ranked Multi-Token Search with Dynamic Filtering.
  List<ExerciseDefinition> search({
    String query = '',
    String? category,
    String? equipmentGroup,
    Set<String>? excludeIds,
    Set<String>? splitExerciseIds,
    Set<String>? recentExerciseIds,
    int limit = 100,
  }) {
    final results = searchDetailed(
      query: query,
      category: category,
      equipmentGroup: equipmentGroup,
      excludeIds: excludeIds,
      splitExerciseIds: splitExerciseIds,
      recentExerciseIds: recentExerciseIds,
      limit: limit,
    );
    return results.map((r) => r.definition).toList();
  }

  /// Dynamic Category Counts based on current equipment filter and query
  Map<String, int> getCategoryCounts({
    String query = '',
    String? equipmentGroup,
    Set<String>? excludeIds,
  }) {
    final counts = <String, int>{'ALL': 0};
    final selectedEq = (equipmentGroup == null || equipmentGroup == 'ALL') ? null : equipmentGroup.toLowerCase();

    final Iterable<ExerciseDefinition> candidates;
    if (query.trim().isNotEmpty) {
      candidates = search(
        query: query,
        equipmentGroup: equipmentGroup,
        excludeIds: excludeIds,
        limit: 1500,
      );
    } else {
      candidates = [..._customDefinitions, ..._allDefinitions];
    }

    for (final ex in candidates) {
      if (excludeIds != null && excludeIds.contains(ex.id)) continue;
      if (selectedEq != null && ex.equipmentGroup.toLowerCase() != selectedEq) continue;

      counts['ALL'] = (counts['ALL'] ?? 0) + 1;
      counts[ex.category] = (counts[ex.category] ?? 0) + 1;
    }

    return counts;
  }

  /// Dynamic Equipment Counts based on current category filter and query
  Map<String, int> getEquipmentCounts({
    String query = '',
    String? category,
    Set<String>? excludeIds,
  }) {
    final counts = <String, int>{'ALL': 0};
    final selectedCat = (category == null || category == 'ALL') ? null : category.toLowerCase();

    final Iterable<ExerciseDefinition> candidates;
    if (query.trim().isNotEmpty) {
      candidates = search(
        query: query,
        category: category,
        excludeIds: excludeIds,
        limit: 1500,
      );
    } else {
      candidates = [..._customDefinitions, ..._allDefinitions];
    }

    for (final ex in candidates) {
      if (excludeIds != null && excludeIds.contains(ex.id)) continue;
      if (selectedCat != null && ex.category.toLowerCase() != selectedCat) continue;

      counts['ALL'] = (counts['ALL'] ?? 0) + 1;
      counts[ex.equipmentGroup] = (counts[ex.equipmentGroup] ?? 0) + 1;
    }

    return counts;
  }
}
