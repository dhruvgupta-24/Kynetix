import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../config/app_theme.dart';
import '../models/nutrition_result.dart';
import '../data/micronutrient_library.dart';
import '../models/day_log.dart';
import '../services/shared_food_service.dart';
import '../services/nutrition_pipeline.dart';
import '../services/accompaniment_portion_resolver.dart';
import '../services/user_curry_density.dart';
import '../services/curry_portion_learner.dart';
import '../services/profile_service.dart';
import '../data/indian_curry_table.dart';
import '../services/hidden_extras.dart';
import '../services/meal_memory.dart';
import '../services/meal_tombstones.dart';
import '../services/user_nutrition_memory.dart';
import '../services/food_role_classifier.dart';
import '../services/eating_pattern_service.dart';
import '../services/item_parser.dart';
import '../services/persistence_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/saved_meal_service.dart';
import '../services/kyno_context_service.dart';
import '../services/day_fuel.dart';
import '../ui/k_rolling.dart';
import '../ui/k_toast.dart';
import '../widgets/amount_stepper.dart';
import '../widgets/k_progress_line.dart';
import '../widgets/k_success_check.dart';
import 'barcode_scanner_screen.dart';
import 'meal_camera_screen.dart';
import '../services/analytics_service.dart';

/// Sentinel returned by AddMealScreen when the user explicitly deletes an entry.
class DeleteSentinel {
  const DeleteSentinel();
}

/// How long a "Logged" face waits after its check is drawn: only as long as
/// [KSuccessPill]'s label takes to settle (it lands at 1.2 times the draw),
/// so the screen closes right after the check. Duration.zero would push the
/// label's Interval past 1.0 and trip its assert.
const Duration _loggedMomentHold = Duration(milliseconds: 60);

class AddMealScreen extends StatefulWidget {
  final MealSection section;
  final DateTime    date;
  final MealEntry?  initialEntry;
  /// Pre-filled text from a suggestion tap — also triggers auto-calculate.
  final String?     initialText;
  /// Rows to start from, e.g. a scanned product's "Edit before logging".
  /// Loaded as-is (never re-estimated); saving adds a new entry.
  final NutritionResult? initialResult;

  /// The plate photo [initialResult] was read from, shown above the composer
  /// so the person can check the rows against it.
  final Uint8List? photo;

  const AddMealScreen({
    super.key,
    required this.section,
    required this.date,
    this.initialEntry,
    this.initialText,
    this.initialResult,
    this.photo,
  });

  static bool hasParsedMealStructureChanged(String oldText, String newText) {
    final oldParsed = ItemParser.parse(oldText);
    final newParsed = ItemParser.parse(newText);
    if (oldParsed.length != newParsed.length) return true;
    for (int i = 0; i < oldParsed.length; i++) {
      if (oldParsed[i].normalizedName != newParsed[i].normalizedName) return true;
      if (oldParsed[i].quantity != newParsed[i].quantity) return true;
      if (oldParsed[i].unit != newParsed[i].unit) return true;
    }
    return false;
  }

  @override
  State<AddMealScreen> createState() => _AddMealScreenState();
}

/// A recalled curry as it was logged, and the grams the app would size it to
/// beside the same roti and rice ([basis]).
class _RecalledCurry {
  _RecalledCurry(_IngredientRow r, this.basis)
      : grams = r.parsed.quantity,
        calories = r.originalCalories,
        protein = r.originalProtein,
        carbs = r.originalCarbs,
        fat = r.originalFat,
        fiber = r.originalFiber,
        micros = r.micros;

  final double basis, grams, calories, protein, carbs, fat, fiber;
  final Micronutrients? micros;
}

class _IngredientRow {
  final TextEditingController textCtrl;
  final FocusNode focusNode;
  ParsedFoodItem parsed;
  final TextEditingController calCtrl;
  final TextEditingController proCtrl;
  final TextEditingController carbCtrl;
  final TextEditingController fatCtrl;
  final TextEditingController fibCtrl;
  FoodRole role;
  OverrideSource source;
  bool isSaved;

  /// Priced from numbers other people saved for this food (not this
  /// person's own, not Kyno's estimate).
  bool shared = false;

  /// Priced from the person's own earlier logs of this food (this phone's
  /// memory of meals still in their log): their numbers, not Kyno's.
  bool own = false;

  /// Resized by the eating-style pass to this person's habits: per unit the
  /// numbers are theirs alone, so untouched they never define a shared food.
  bool styled = false;
  bool isEstimating = false;

  /// What the app proposed for this row at its current amount, before any
  /// hand edit. "Reset to estimate" goes back to all of it.
  double originalCalories;
  double originalProtein;
  double originalCarbs;
  double originalFat;
  double originalFiber;

  /// The estimate is the app's offline guess (Kyno could not be reached).
  /// Saved as such only while the person leaves the numbers alone, so a
  /// rough guess never becomes a food's number on the global list.
  bool offlineGuess = false;
  String lastParsedText;

  /// Micronutrients the row's food carried when estimated or scanned, at
  /// [microsKcal]. Scaled to the saved calories; null means not tracked.
  Micronutrients? micros;
  double microsKcal = 0;

  /// A dal / sabzi / chole whose amount was sized by the roti and rice in
  /// the meal (not typed). It follows the carbs when their count changes.
  bool carbSized = false;

  /// Grams the app sized this curry to (while [carbSized]). If the person
  /// then types their own amount, typed / sized teaches
  /// [CurryPortionLearner] how much they really eat.
  double? sizedGrams;

  /// For a curry that came back with a repeated meal, its amount never named
  /// in the words: what it was then. It follows the carbs in proportion to
  /// this, so the person's own amount and numbers are what grows.
  _RecalledCurry? recalled;

  /// Its step in the editor's one entrance. Rows that arrive with an
  /// estimate cascade in order; rows added later (an extra, a scanned pack,
  /// "Add ingredient") enter at once, with no wait.
  int revealIndex = 0;

  /// Removed from the meal but still on screen while it leaves. Its text
  /// and numbers stay alive until the Undo window closes.
  bool leaving = false;

  /// Brought back by Undo after it had gone: grows back in place.
  bool restored = false;

  /// The number fields are showing. Closed, the row is its amount and two
  /// numbers. A row with nothing in it yet (a food the phone could not price,
  /// one added by hand) starts open.
  late bool open = originalCalories == 0;
  bool disposed = false;

  _IngredientRow({
    required String rawText,
    required this.parsed,
    required double cal,
    required double pro,
    required double carb,
    required double fat,
    required double fib,
    required this.role,
    required this.source,
    required this.isSaved,
    required this.originalCalories,
  }) : originalProtein = pro,
       originalCarbs = carb,
       originalFat = fat,
       originalFiber = fib,
       textCtrl = TextEditingController(text: rawText),
       focusNode = FocusNode(),
       calCtrl = TextEditingController(text: cal.toStringAsFixed(0)),
       proCtrl = TextEditingController(text: pro.toStringAsFixed(1)),
       carbCtrl = TextEditingController(text: carb.toStringAsFixed(1)),
       fatCtrl = TextEditingController(text: fat.toStringAsFixed(1)),
       fibCtrl = TextEditingController(text: fib.toStringAsFixed(1)),
       lastParsedText = rawText;

  /// Whether any number differs from the app's estimate: the person changed
  /// it (amount changes and re-sizing move the estimate with them).
  bool get edited {
    double v(TextEditingController c) => double.tryParse(c.text) ?? 0;
    return (v(calCtrl) - originalCalories).abs() >= 1 ||
        (v(proCtrl) - originalProtein).abs() >= 0.1 ||
        (v(carbCtrl) - originalCarbs).abs() >= 0.1 ||
        (v(fatCtrl) - originalFat).abs() >= 0.1 ||
        (v(fibCtrl) - originalFiber).abs() >= 0.1;
  }

  /// The numbers in the fields become the app's estimate (just estimated or
  /// re-sized by the app, not typed by the person).
  void rememberEstimate() {
    double v(TextEditingController c) => double.tryParse(c.text) ?? 0;
    originalCalories = v(calCtrl);
    originalProtein = v(proCtrl);
    originalCarbs = v(carbCtrl);
    originalFat = v(fatCtrl);
    originalFiber = v(fibCtrl);
  }
}

class _AddMealScreenState extends State<AddMealScreen> {
  final _controller = TextEditingController();
  final _focusNode  = FocusNode();

  NutritionResult? _result;
  bool _loading = false;
  String? _error;

  /// The composer's focus ring. Only the composer's frame listens, so focus
  /// moving in or out never rebuilds the rest of the editor.
  final ValueNotifier<bool> _composerFocused = ValueNotifier<bool>(false);
  bool _saving = false;

  /// Presentation only: the meal is saved and the button is showing its
  /// drawn check; the screen closes when that moment ends.
  bool _logged = false;
  Completer<void>? _loggedMoment;

  final List<_IngredientRow> _rows = [];

  /// What the ingredient list draws: [_rows] plus removed rows on their way
  /// out, each where it was.
  final List<_IngredientRow> _shown = [];

  /// Removed rows that Undo can still bring back.
  final Set<_IngredientRow> _undoable = {};
  bool _undoToastOpen = false;
  int _undoToken = 0;
  late bool _rememberEdits = widget.photo == null;

  /// The estimate came from a scanned barcode (analytics method only).
  bool _usedBarcode = false;

  /// The estimate came from a plate photo (analytics method only).
  late bool _usedPhoto = widget.photo != null;

  /// The photo the rows were read from, if any.
  late Uint8List? _photo = widget.photo;
  double _totalCal = 0;
  double _totalPro = 0;
  double _totalCarb = 0;
  double _totalFat = 0;
  double _totalFib = 0;
  String? _validationWarning;

  /// Bumped when only the live totals / warning changed (macro typing), so
  /// just the widgets that show them rebuild instead of the whole screen.
  final ValueNotifier<int> _totalsTick = ValueNotifier<int>(0);

  List<SavedMealMatch> _savedMealMatches = const [];
  Timer? _searchDebounceTimer;

  /// The meal text the rows on screen answer.
  String _answeredText = '';

  /// Whether the text still wants an estimate: none yet, the words changed
  /// since, or it was only a rough offline guess. Otherwise the Estimate
  /// button and the saved meals step away and the answer sits right under
  /// the words.
  bool get _asking =>
      _result == null || _controller.text.trim() != _answeredText || _rows.any((r) => r.offlineGuess && !r.edited);
  bool _askingShown = true;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
    if (widget.initialEntry != null) {
      _controller.text = widget.initialEntry!.finalSavedInput;
      _result = widget.initialEntry!.result;
      _initRowsFromResult(_result!);
    } else if (widget.initialResult != null) {
      _controller.text = widget.initialResult!.canonicalMeal;
      _result = widget.initialResult;
      _initRowsFromResult(_result!);
    } else if (widget.initialText != null) {
      _controller.text = widget.initialText!;
    }
    _focusNode.addListener(_onComposerFocusChanged);
    // Auto-calculate when opened with suggestion text.
    if (widget.initialText != null && widget.initialEntry == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _calculate());
    }
    // A fresh, empty meal: the keyboard is already up, one tap saved.
    if (widget.initialText == null && widget.initialEntry == null && widget.initialResult == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  void _onComposerFocusChanged() {
    if (!mounted) return;
    // A ValueNotifier only notifies on a real change.
    _composerFocused.value = _focusNode.hasFocus;
  }

  void _onTextChanged() {
    if (_asking != _askingShown) setState(() {});
    final text = _controller.text.trim();
    if (text.length < 2) {
      _searchDebounceTimer?.cancel();
      if (_savedMealMatches.isNotEmpty) {
        setState(() {
          _savedMealMatches = const [];
        });
      }
      return;
    }

    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      final currentText = _controller.text.trim();
      if (currentText.length >= 2) {
        final matches = SavedMealService.instance.search(currentText, limit: 3);
        if (!_areMatchListsEqual(_savedMealMatches, matches)) {
          setState(() {
            _savedMealMatches = matches;
          });
        }
      } else if (_savedMealMatches.isNotEmpty) {
        setState(() {
          _savedMealMatches = const [];
        });
      }
    });
  }

  bool _areMatchListsEqual(List<SavedMealMatch> a, List<SavedMealMatch> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].title != b[i].title || a[i].matchScore != b[i].matchScore) return false;
    }
    return true;
  }

  void _useSavedMeal(SavedMealMatch match) {
    KHaptics.commit();
    setState(() {
      _controller.text = match.rawInput;
      _controller.selection = TextSelection.fromPosition(
        TextPosition(offset: _controller.text.length),
      );
      _savedMealMatches = const [];
      _result = match.result;
      _initRowsFromResult(match.result);
    });
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.removeListener(_onComposerFocusChanged);
    _focusNode.dispose();
    _composerFocused.dispose();
    _clearRows();
    _totalsTick.dispose();
    super.dispose();
  }

  /// Every row goes: the meal is being replaced (a new estimate, a saved
  /// meal) or the screen is closing. A pending Undo can't bring a row of the
  /// old meal back, so its toast goes too.
  void _clearRows() {
    _closeUndo();
    for (final row in {..._rows, ..._shown, ..._undoable}) {
      _disposeRow(row);
    }
    _rows.clear();
    _shown.clear();
    _undoable.clear();
  }

  void _disposeRow(_IngredientRow row) {
    if (row.disposed) return;
    row.disposed = true;
    row.calCtrl.removeListener(_onMacroFieldChanged);
    row.proCtrl.removeListener(_onMacroFieldChanged);
    row.carbCtrl.removeListener(_onMacroFieldChanged);
    row.fatCtrl.removeListener(_onMacroFieldChanged);
    row.fibCtrl.removeListener(_onMacroFieldChanged);

    row.calCtrl.dispose();
    row.proCtrl.dispose();
    row.carbCtrl.dispose();
    row.fatCtrl.dispose();
    row.fibCtrl.dispose();
    row.textCtrl.dispose();
    row.focusNode.dispose();
  }

  /// Totals follow the macro fields, and a changed food is re-read when its
  /// field loses focus.
  void _wireRow(_IngredientRow row) {
    row.calCtrl.addListener(_onMacroFieldChanged);
    row.proCtrl.addListener(_onMacroFieldChanged);
    row.carbCtrl.addListener(_onMacroFieldChanged);
    row.fatCtrl.addListener(_onMacroFieldChanged);
    row.fibCtrl.addListener(_onMacroFieldChanged);

    row.focusNode.addListener(() {
      if (!row.focusNode.hasFocus) {
        _onFocusLost(row);
      }
    });
  }

  /// One editable row for [item], with its tags read from [result] (where
  /// its numbers came from).
  _IngredientRow _rowFromItem(NutritionItem item, NutritionResult result) {
    final rawText = _constructItemString(ParsedFoodItem(
      rawChunk: item.name,
      normalizedName: item.name,
      quantity: item.quantity,
      unit: item.unit,
    ));
    final parsedItem = ParsedFoodItem(
      rawChunk: item.name,
      normalizedName: item.name,
      quantity: item.quantity,
      unit: item.unit,
    );

    final cal = (item.calories.min + item.calories.max) / 2;
    final pro = (item.protein.min + item.protein.max) / 2;
    final carb = item.carbohydrates != null ? (item.carbohydrates!.min + item.carbohydrates!.max) / 2 : 0.0;
    final fat = item.fat != null ? (item.fat!.min + item.fat!.max) / 2 : 0.0;
    final fib = item.fiber != null ? (item.fiber!.min + item.fiber!.max) / 2 : 0.0;

    final role = FoodRoleClassifier.classify(item.name);
    final (stored, source) = UserNutritionMemory.instance.lookupWithSource(item.name);

    final row = _IngredientRow(
      rawText: rawText,
      parsed: parsedItem,
      cal: cal,
      pro: pro,
      carb: carb,
      fat: fat,
      fib: fib,
      role: role,
      source: source,
      isSaved: stored != null,
      originalCalories: cal,
    )
      ..micros = item.micros
      ..microsKcal = cal
      ..shared = stored == null && NutritionPipeline.usedSharedNumbers(result, item.name)
      ..own = stored == null && NutritionPipeline.usedOwnNumbers(result, item.name)
      ..styled = NutritionPipeline.usedStyleScaling(result, item.name)
      ..offlineGuess = item.offlineGuess
      ..carbSized = item.unit == 'g' &&
          item.mode == EstimationMode.contextualIntake &&
          (IndianCurryTable.match(item.name) != null || role == FoodRole.accompaniment);
    if (row.carbSized) row.sizedGrams = item.quantity;
    _wireRow(row);
    return row;
  }

  /// Adds [items] as new rows under the ones already here. The rows above
  /// keep their fields, focus and edits, and don't play their entrance
  /// again. Call inside setState.
  void _appendRows(List<NutritionItem> items, NutritionResult source) {
    for (final item in items) {
      final row = _rowFromItem(item, source);
      _rows.add(row);
      _shown.add(row);
    }
    _answeredText = _controller.text.trim();
    _updateTotalsAndValidate();
  }

  void _initRowsFromResult(NutritionResult result) {
    _clearRows();
    final effectiveItems = result.items.isNotEmpty
        ? result.items
        : [
            NutritionItem(
              name: result.canonicalMeal.isNotEmpty
                  ? result.canonicalMeal
                  : (_controller.text.trim().isNotEmpty ? _controller.text.trim() : 'Meal'),
              quantity: 1.0,
              unit: 'serving',
              estimated: false,
              mode: EstimationMode.directQuantity,
              calories: result.calories,
              protein: result.protein,
              carbohydrates: result.carbohydrates,
              fat: result.fat,
              fiber: result.fiber,
            ),
          ];

    for (final item in effectiveItems) {
      // A fresh meal: its rows cascade in after the summary and header.
      final row = _rowFromItem(item, result)..revealIndex = 4 + _rows.length;
      _rows.add(row);
      _shown.add(row);
    }
    _answeredText = _controller.text.trim();
    _markRecalledCurries();
    _updateTotalsAndValidate();
    debugPrint('''
=================== REAL APP RUNTIME AUDIT TRACE (EDIT SCREEN INITIALIZED) ===================
  7. Detail sheet values          : Calories=${result.calories.mid}, Pro=${result.protein.mid}, Carbs=${result.carbohydrates?.mid}, Fat=${result.fat?.mid}, Fiber=${result.fiber?.mid}, Score=${result.mealQualityScore}
  8. Edit screen values before Calc: Calories=$_totalCal, Pro=$_totalPro, Carbs=$_totalCarb, Fat=$_totalFat, Fiber=$_totalFib
=============================================================================================
''');
  }

  String _constructItemString(ParsedFoodItem parsed) {
    if (parsed.quantity == 1.0 && parsed.unit == 'serving') return parsed.normalizedName;
    // "1 ladle rice", not "ladle rice".
    if (parsed.quantity == 1.0) return '1 ${parsed.unit} ${parsed.normalizedName}'.trim();
    String formattedQty = parsed.quantity == parsed.quantity.toInt() ? '${parsed.quantity.round()}' : '${parsed.quantity}';
    // "serving" is the parser's unit for countable foods: people say
    // "3 roti", not "3 serving roti".
    if (parsed.unit == 'serving') return '$formattedQty ${parsed.normalizedName}'.trim();
    return '$formattedQty ${parsed.unit} ${parsed.normalizedName}'.trim();
  }

  Future<void> _onFocusLost(_IngredientRow row) async {
    // A removed row (leaving, or waiting on Undo) is not re-read.
    if (row.disposed || !_rows.contains(row)) return;
    final text = row.textCtrl.text.trim();
    if (text.isEmpty || text == row.lastParsedText) return;
    row.lastParsedText = text;

    final parsedList = ItemParser.parse(text);
    if (parsedList.isEmpty) return;
    final p = parsedList.first;

    // A new food, or the same food in a different unit ("70 g dal" to
    // "1 katori dal"), is estimated again: scaling by the bare numbers would
    // turn 70 g into 1 katori as if it were 1 g.
    if (p.normalizedName != row.parsed.normalizedName ||
        !_sameUnit(p.unit, row.parsed.unit)) {
      setState(() => row.isEstimating = true);
      try {
        final result = await NutritionPipeline.instance.estimateMeal(text);
        // The screen may have closed, or the row been removed (its
        // controllers disposed), while the estimate was in flight.
        if (!mounted || !_rows.contains(row)) return;
        final cal = result.calories.mid;
        final pro = result.protein.mid;
        final carb = result.carbohydrates?.mid ?? 0.0;
        final fat = result.fat?.mid ?? 0.0;
        final fib = result.fiber?.mid ?? 0.0;

        row.calCtrl.text = cal.toStringAsFixed(0);
        row.proCtrl.text = pro.toStringAsFixed(1);
        row.carbCtrl.text = carb.toStringAsFixed(1);
        row.fatCtrl.text = fat.toStringAsFixed(1);
        row.fibCtrl.text = fib.toStringAsFixed(1);

        row.role = FoodRoleClassifier.classify(p.normalizedName);
        final (stored, source) = UserNutritionMemory.instance.lookupWithSource(p.normalizedName);
        row.source = source;
        row.isSaved = stored != null;
        row.shared = stored == null && NutritionPipeline.usedSharedNumbers(result, p.normalizedName);
        row.own = stored == null && NutritionPipeline.usedOwnNumbers(result, p.normalizedName);
        row.styled = NutritionPipeline.usedStyleScaling(result, p.normalizedName);
        // A different food: what the old one was sized to teaches nothing.
        if (p.normalizedName != row.parsed.normalizedName) row.sizedGrams = null;
        row.recalled = null;
        row.parsed = p;
        // Only a bare curry name follows the carbs; "150 g dal" or
        // "1 katori dal" is an amount the person typed and stays as typed.
        row.carbSized = p.unit == 'serving' &&
            (IndianCurryTable.match(p.normalizedName) != null || row.role == FoodRole.accompaniment);
        row.rememberEstimate();
        row.offlineGuess = result.items.any((i) => i.offlineGuess);
        row.micros = result.items.isNotEmpty && result.items.every((i) => i.micros != null)
            ? result.items.fold<Micronutrients>(Micronutrients.empty, (a, i) => a + i.micros!)
            : null;
        row.microsKcal = cal;
      } catch (_) {
      } finally {
        if (mounted && _rows.contains(row)) {
          setState(() => row.isEstimating = false);
          _resizeCarbSizedCurries();
          _updateTotalsAndValidate();
        }
      }
    } else if (p.quantity != row.parsed.quantity && row.parsed.quantity > 0) {
      _scaleRow(row, p);
    }
  }

  /// One tap on the row's minus or plus. Words still being typed in the row
  /// are read first, so the tap never works from an old amount.
  void _stepRow(_IngredientRow row, double quantity) {
    if (row.disposed || row.isEstimating || !_rows.contains(row)) return;
    KHaptics.select();
    if (row.textCtrl.text.trim() != row.lastParsedText) {
      row.focusNode.unfocus();
      _onFocusLost(row);
      return;
    }
    final p = ParsedFoodItem(
      rawChunk: row.parsed.rawChunk,
      normalizedName: row.parsed.normalizedName,
      quantity: quantity,
      unit: row.parsed.unit,
    );
    row.lastParsedText = row.textCtrl.text = _constructItemString(p);
    _scaleRow(row, p);
  }

  /// The same food in a new amount: every number follows it.
  void _scaleRow(_IngredientRow row, ParsedFoodItem p) {
      final scale = p.quantity / row.parsed.quantity;
      final wasEdited = row.edited;
      final oldCal = double.tryParse(row.calCtrl.text) ?? 0.0;
      final oldPro = double.tryParse(row.proCtrl.text) ?? 0.0;
      final oldCarb = double.tryParse(row.carbCtrl.text) ?? 0.0;
      final oldFat = double.tryParse(row.fatCtrl.text) ?? 0.0;
      final oldFib = double.tryParse(row.fibCtrl.text) ?? 0.0;

      row.originalCalories *= scale;
      row.originalProtein *= scale;
      row.originalCarbs *= scale;
      row.originalFat *= scale;
      row.originalFiber *= scale;

      // An amount change is not an edit: untouched numbers become the
      // estimate for the new amount (from the unrounded estimate, so the
      // rounding of the old fields can't make the row look edited). Numbers
      // the person changed scale with the amount and stay theirs.
      row.calCtrl.text = (wasEdited ? oldCal * scale : row.originalCalories).toStringAsFixed(0);
      row.proCtrl.text = (wasEdited ? oldPro * scale : row.originalProtein).toStringAsFixed(1);
      row.carbCtrl.text = (wasEdited ? oldCarb * scale : row.originalCarbs).toStringAsFixed(1);
      row.fatCtrl.text = (wasEdited ? oldFat * scale : row.originalFat).toStringAsFixed(1);
      row.fibCtrl.text = (wasEdited ? oldFib * scale : row.originalFiber).toStringAsFixed(1);
      row.micros = row.micros?.scaled(scale);
      row.microsKcal = row.microsKcal * scale;
      row.parsed = p;
      if (row.carbSized) {
        // The person set this curry's amount themselves now.
        row.carbSized = false;
      } else {
        _resizeCarbSizedCurries();
      }
      _updateTotalsAndValidate();
  }

  static bool _sameUnit(String a, String b) {
    final x = a.trim().toLowerCase(), y = b.trim().toLowerCase();
    if (x == y) return true;
    String base(String u) => switch (u) {
          'gram' || 'grams' || 'gm' || 'gms' => 'g',
          'servings' => 'serving',
          'katoris' => 'katori',
          'ladles' => 'ladle',
          'bowls' => 'bowl',
          'cups' => 'cup',
          'pieces' || 'pc' || 'pcs' => 'piece',
          'slices' => 'slice',
          _ => u,
        };
    return base(x) == base(y);
  }

  /// A saved meal marks every amount as typed, so a repeated "2 roti with
  /// dal" comes back with a fixed 70 g. The words say otherwise: a curry they
  /// name without an amount was sized by the app, and follows the carbs again.
  ///
  /// Not when editing a logged meal (those amounts are the record) and not
  /// from a photo (those were seen on the plate).
  void _markRecalledCurries() {
    if (widget.initialEntry != null || _photo != null) return;
    String key(String name) => name.toLowerCase().trim();
    final unsized = {
      for (final w in ItemParser.parse(_controller.text))
        if (w.unit == 'serving' && w.quantity == 1) key(w.normalizedName),
    };
    final found = {
      for (final r in _rows)
        if (!r.carbSized &&
            r.parsed.unit == 'g' &&
            r.parsed.quantity > 0 &&
            unsized.contains(key(r.parsed.normalizedName)) &&
            (IndianCurryTable.match(r.parsed.normalizedName) != null || r.role == FoodRole.accompaniment))
          r,
    };
    if (found.isEmpty) return;
    final now = _sizeByCarbs({...found, ..._rows.where((r) => r.carbSized)});
    // Eaten on its own: nothing to follow.
    if (!now.withCarbs) return;
    for (final r in found) {
      final basis = now.sizes[r]!;
      if (basis.unit != 'g' || basis.quantity <= 0) continue;
      r
        ..recalled = _RecalledCurry(r, basis.quantity)
        ..carbSized = true;
    }
  }

  /// What the app would size [curries] to beside the roti and rice on screen
  /// now, and whether there is any to size them by.
  ({Map<_IngredientRow, NutritionItem> sizes, bool withCarbs}) _sizeByCarbs(Set<_IngredientRow> curries) {
    NutrientRange at(TextEditingController c) {
      final v = double.tryParse(c.text) ?? 0;
      return NutrientRange(min: v, max: v);
    }

    final items = [
      for (final r in _rows)
        NutritionItem(
          name: r.parsed.normalizedName,
          quantity: curries.contains(r) ? 1 : r.parsed.quantity,
          unit: curries.contains(r) ? 'serving' : r.parsed.unit,
          estimated: true,
          mode: EstimationMode.contextualIntake,
          calories: at(r.calCtrl),
          protein: at(r.proCtrl),
        ),
    ];
    // A curry the person saved their own recipe for keeps it while being
    // re-sized (same rule as the estimate).
    final sized = AccompanimentPortionResolver.resolve(
      items,
      anchor: ProfileService.instance.activePortionAnchor,
      userDishes: UserCurryDensity.forNames(curries.map((r) => r.parsed.normalizedName)),
      familyScale: CurryPortionLearner.instance.scales,
    );
    return (
      sizes: {
        for (var i = 0; i < _rows.length; i++)
          if (curries.contains(_rows[i])) _rows[i]: sized[i],
      },
      withCarbs: AccompanimentPortionResolver.hasCarbs(items),
    );
  }

  /// After a roti or rice count changes, the dal / sabzi / chole that was
  /// sized by the carbs is sized again: 3 roti take more chole than 2.
  /// Rows whose macros were edited by hand, or whose amount the person gave,
  /// are left alone.
  void _resizeCarbSizedCurries() {
    // Any macro the person changed (not just calories) keeps the row as is.
    final follow = {
      for (final r in _rows)
        if (r.carbSized && !r.edited) r,
    };
    if (follow.isEmpty) return;
    final now = _sizeByCarbs(follow);
    for (final row in follow) {
      final it = now.sizes[row]!;
      final was = row.recalled;
      if (was == null) {
        _setCurry(row, it.quantity, it.unit,
            cal: it.calories.mid,
            pro: it.protein.mid,
            carb: it.carbohydrates?.mid ?? 0,
            fat: it.fat?.mid ?? 0,
            fib: it.fiber?.mid ?? 0);
        if (it.unit == 'g') row.sizedGrams = it.quantity;
        continue;
      }
      // Recalled: as much more (or less) as the carbs call for, of the
      // amount and the numbers it was logged with. Always worked out from
      // that log, so going up and back down lands where it began.
      if (!now.withCarbs || it.unit != 'g') continue;
      final share = it.quantity / was.basis;
      final grams = (share - 1).abs() < 0.01 ? was.grams : math.max(5.0, (was.grams * share / 5).round() * 5.0);
      final k = grams / was.grams;
      _setCurry(row, grams, 'g',
          cal: was.calories * k,
          pro: was.protein * k,
          carb: was.carbs * k,
          fat: was.fat * k,
          fib: was.fiber * k);
      row.micros = was.micros?.scaled(k);
    }
  }

  /// A curry's new amount and numbers, as the app's own (not an edit).
  void _setCurry(
    _IngredientRow row,
    double quantity,
    String unit, {
    required double cal,
    required double pro,
    required double carb,
    required double fat,
    required double fib,
  }) {
    row.parsed = ParsedFoodItem(
      rawChunk: row.parsed.rawChunk,
      normalizedName: row.parsed.normalizedName,
      quantity: quantity,
      unit: unit,
    );
    row.lastParsedText = row.textCtrl.text = _constructItemString(row.parsed);
    row.calCtrl.text = cal.toStringAsFixed(0);
    row.proCtrl.text = pro.toStringAsFixed(1);
    row.carbCtrl.text = carb.toStringAsFixed(1);
    row.fatCtrl.text = fat.toStringAsFixed(1);
    row.fibCtrl.text = fib.toStringAsFixed(1);
    if (row.microsKcal > 0) row.micros = row.micros?.scaled(cal / row.microsKcal);
    row.microsKcal = cal;
    row.rememberEstimate();
  }

  /// Macro field listener. Controllers also notify on cursor / focus moves,
  /// so this only rebuilds when a total or the warning actually changed.
  void _onMacroFieldChanged() => _updateTotalsAndValidate(skipIfUnchanged: true);

  void _updateTotalsAndValidate({bool skipIfUnchanged = false}) {
    double calSum = 0;
    double proSum = 0;
    double carbSum = 0;
    double fatSum = 0;
    double fibSum = 0;

    for (int i = 0; i < _rows.length; i++) {
      calSum  += double.tryParse(_rows[i].calCtrl.text) ?? 0;
      proSum  += double.tryParse(_rows[i].proCtrl.text) ?? 0;
      carbSum += double.tryParse(_rows[i].carbCtrl.text) ?? 0;
      fatSum  += double.tryParse(_rows[i].fatCtrl.text) ?? 0;
      fibSum  += double.tryParse(_rows[i].fibCtrl.text) ?? 0;
    }

    final impliedCalories = proSum * 4 + carbSum * 4 + fatSum * 9;
    final String? warning;
    if (calSum > 0 && impliedCalories > 0 &&
        ((impliedCalories - calSum) / calSum).abs() > 0.15) {
      warning = "The macros don't quite add up to the calories. Worth a quick look.";
    } else {
      warning = null;
    }
    if (skipIfUnchanged &&
        calSum == _totalCal &&
        proSum == _totalPro &&
        carbSum == _totalCarb &&
        fatSum == _totalFat &&
        fibSum == _totalFib &&
        warning == _validationWarning) {
      return;
    }

    if (!mounted) return;
    void apply() {
      _totalCal = calSum;
      _totalPro = proSum;
      _totalCarb = carbSum;
      _totalFat = fatSum;
      _totalFib = fibSum;
      _validationWarning = warning;
    }
    if (skipIfUnchanged) {
      // Typing in a macro field: only the totals and warning changed.
      apply();
      _totalsTick.value++;
    } else {
      setState(apply);
    }
  }

  void _resetItemToOriginal(_IngredientRow row) {
    if (row.disposed) return;
    // Every macro, not only calories: a reset must undo the whole edit.
    row.calCtrl.text = row.originalCalories.toStringAsFixed(0);
    row.proCtrl.text = row.originalProtein.toStringAsFixed(1);
    row.carbCtrl.text = row.originalCarbs.toStringAsFixed(1);
    row.fatCtrl.text = row.originalFat.toStringAsFixed(1);
    row.fibCtrl.text = row.originalFiber.toStringAsFixed(1);
    _updateTotalsAndValidate();
  }

  void _addRow() {
    final parsed = ParsedFoodItem(
      rawChunk: '1 serving food',
      normalizedName: 'food',
      quantity: 1.0,
      unit: 'serving',
    );
    final row = _IngredientRow(
      rawText: '1 serving food',
      parsed: parsed,
      cal: 100,
      pro: 5,
      carb: 10,
      fat: 2,
      fib: 0,
      role: FoodRole.completeMeal,
      source: OverrideSource.userCorrected,
      isSaved: false,
      originalCalories: 100,
    );
    _wireRow(row);
    row.open = true; // placeholder numbers: they are here to be typed over

    setState(() {
      _rows.add(row);
      _shown.add(row);
    });
    _updateTotalsAndValidate();
  }

  /// Takes the row out of the meal at once (totals, saving and curry sizing
  /// stop counting it), lets it leave on screen, and offers Undo. Its text
  /// and numbers are kept until the Undo window closes.
  void _deleteRow(_IngredientRow row) {
    final at = _rows.indexOf(row);
    if (at < 0) return;
    // Put the keyboard away with it; a removed row is never re-read.
    if (row.focusNode.hasFocus) row.focusNode.unfocus();
    setState(() {
      _rows.removeAt(at);
      row.leaving = true;
      _undoable.add(row);
    });
    _resizeCarbSizedCurries();
    _updateTotalsAndValidate();
    _offerUndo(row, at);
  }

  void _offerUndo(_IngredientRow row, int at) {
    final name = row.textCtrl.text.trim();
    final token = ++_undoToken;
    _undoToastOpen = true;
    showKToast(
      context,
      name.isEmpty ? 'Ingredient removed.' : 'Removed $name.',
      actionLabel: 'Undo',
      onAction: () => _restoreRow(row, at),
    ).then((_) {
      if (token == _undoToken) _undoToastOpen = false;
      // Undo is no longer on offer for this row: let it go once it is off
      // screen (restored rows are back in the meal and stay).
      if (!_undoable.remove(row)) return;
      if (!_shown.contains(row) && !_rows.contains(row)) _disposeRow(row);
    });
  }

  /// Undo: the row goes back where it was, with everything it held.
  void _restoreRow(_IngredientRow row, int at) {
    if (!mounted || row.disposed || !_undoable.remove(row)) return;
    setState(() {
      row.leaving = false;
      _rows.insert(at.clamp(0, _rows.length), row);
      if (!_shown.contains(row)) {
        // Already gone: it grows back in just above the row that now
        // follows it.
        row.restored = true;
        final i = _rows.indexOf(row);
        final next = i + 1 < _rows.length ? _shown.indexOf(_rows[i + 1]) : -1;
        _shown.insert(next < 0 ? _shown.length : next, row);
      }
    });
    _resizeCarbSizedCurries();
    _updateTotalsAndValidate();
  }

  /// A removed row has finished leaving the screen.
  void _onRowGone(_IngredientRow row) {
    if (!mounted || !row.leaving || !_shown.contains(row)) return;
    setState(() => _shown.remove(row));
    if (!_undoable.contains(row)) _disposeRow(row);
  }

  /// Closes this screen's Undo toast if it is still the one showing (a
  /// newer toast has already replaced it otherwise).
  void _closeUndo() {
    if (_undoToastOpen) {
      _undoToastOpen = false;
      KToaster.hide();
    }
  }

  Future<void> _calculate() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _loading) return;
    // Just a number ("3") isn't a meal: say what's missing instead of
    // returning a confident 0 kcal.
    if (!RegExp(r'[A-Za-zऀ-ॿ]').hasMatch(text)) {
      setState(() {
        _result = null;
        _error = 'Add what you ate too, like "3 roti" or "1 katori dal".';
      });
      return;
    }

    _focusNode.unfocus();
    // Haptic for the commit is fired by the tap surface (KButton / keyboard
    // submit), so this method stays silent and fires exactly once per action.
    setState(() { _loading = true; _result = null; _error = null; });
    try {
      final result = await NutritionPipeline.instance.estimateMeal(text);
      if (mounted) {
        // The answer shows the moment it lands: nothing waits on the
        // progress line.
        setState(() {
          _result = result;
          _loading = false;
          _initRowsFromResult(result);
        });
      }
    } catch (e) {
      if (mounted) {
        debugPrint('[AddMeal] estimate failed: $e');
        setState(() {
          _loading = false;
          _error = "Couldn't estimate that just now. Check your connection and try again.";
        });
      }
    }
  }

  /// Scan a packaged product into this meal. The scanner returns the exact
  /// portion (e.g. 40 g) as label figures; they land in the editable rows and
  /// save through the normal path. An empty editor takes the product as the
  /// meal; an existing meal gets it as one more row.
  Future<void> _scanBarcode() async {
    if (_loading || _saving) return;
    _focusNode.unfocus();
    final outcome = await openBarcodeFlow(
      context,
      date: widget.date,
      section: widget.section,
      mode: BarcodeFlowMode.fill,
    );
    if (outcome == null || !mounted) return;
    _usedBarcode = true;
    _mergeIn(outcome.result, outcome.result.canonicalMeal);
  }

  /// Snap the plate into this meal. Kyno's foods land in the editable rows,
  /// priced by the same pipeline as typed text; an existing meal gets them
  /// as more rows (a second plate, a side).
  Future<void> _snapPhoto() async {
    if (_loading || _saving) return;
    _focusNode.unfocus();
    final outcome = await openMealPhotoFlow(
      context,
      date: widget.date,
      section: widget.section,
      mode: MealPhotoMode.fill,
    );
    final result = outcome?.result;
    if (result == null || !mounted) return;
    final fromPhoto = outcome!.photo != null;
    setState(() {
      if (fromPhoto) {
        _usedPhoto = true;
        _photo = outcome.photo;
        // Kyno's photo numbers are not the person's own: don't pin them as
        // their saved values unless they choose to.
        _rememberEdits = false;
      } else {
        _usedBarcode = true;
      }
    });
    _mergeIn(result, outcome.text ?? result.canonicalMeal);
  }

  /// Takes [scanned] (a scanned pack or a photo's foods) as the meal when the
  /// editor is empty, or adds its rows to the meal already here.
  void _mergeIn(NutritionResult scanned, String scannedText) {
    if (_result == null || _rows.isEmpty) {
      setState(() {
        _result = scanned;
        _controller.text = scannedText;
        _controller.selection = TextSelection.collapsed(offset: scannedText.length);
        _savedMealMatches = const [];
        _error = null;
        _initRowsFromResult(scanned);
      });
      return;
    }

    final existing = _rows.toList(growable: false);
    final carried = <NutritionItem>[
      for (final row in existing)
        NutritionItem(
          name: row.parsed.normalizedName,
          quantity: row.parsed.quantity,
          unit: row.parsed.unit,
          estimated: false,
          mode: EstimationMode.directQuantity,
          calories: _exact(row.calCtrl.text),
          protein: _exact(row.proCtrl.text),
          carbohydrates: _exact(row.carbCtrl.text),
          fat: _exact(row.fatCtrl.text),
          fiber: _exact(row.fibCtrl.text),
          micros: _microsForRow(row, double.tryParse(row.calCtrl.text) ?? 0),
          offlineGuess: row.offlineGuess && !row.edited,
        ),
      ...scanned.items,
    ];
    final current = _controller.text.trim();
    final text = current.isEmpty ? scannedText : '$current + $scannedText';
    NutrientRange sum(NutrientRange? Function(NutritionItem) f) {
      var v = 0.0;
      for (final i in carried) {
        v += f(i)?.mid ?? 0;
      }
      return NutrientRange(min: v, max: v);
    }

    final merged = NutritionResult(
      canonicalMeal: text,
      items: carried,
      calories: sum((i) => i.calories),
      protein: sum((i) => i.protein),
      carbohydrates: sum((i) => i.carbohydrates),
      fat: sum((i) => i.fat),
      fiber: sum((i) => i.fiber),
      sugar: sum((i) => i.sugar),
      confidence: _result!.confidence,
      warnings: const [],
      source: _result!.source,
      createdAt: _result!.createdAt,
    );
    setState(() {
      _result = merged;
      _controller.text = text;
      _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
      _savedMealMatches = const [];
      // The rows already here stay as they are (edits, focus, tags); the
      // scanned foods join under them.
      _appendRows(scanned.items, scanned);
    });
  }

  /// Adds a forgotten extra (ghee, oil, sugar) as one more row, keeping any
  /// numbers already edited in the rows above.
  void _addExtra(HiddenExtra extra) {
    final base = _result;
    if (base == null) return;
    KHaptics.commit();
    NutrientRange n(double v) => NutrientRange(min: v, max: v);
    final extraItem = NutritionItem(
      name: extra.label.replaceFirst(RegExp(r'^[\d.]+\s*(tsp|tbsp)\s*'), ''),
      quantity: 1,
      unit: extra.label.contains('tbsp') ? 'tbsp' : 'tsp',
      estimated: false,
      mode: EstimationMode.directQuantity,
      calories: n(extra.kcal),
      protein: n(extra.protein),
      carbohydrates: n(extra.carbs),
      fat: n(extra.fat),
      fiber: n(0),
    );
    final carried = <NutritionItem>[
      for (final row in _rows)
        NutritionItem(
          name: row.parsed.normalizedName,
          quantity: row.parsed.quantity,
          unit: row.parsed.unit,
          estimated: false,
          mode: EstimationMode.directQuantity,
          calories: _exact(row.calCtrl.text),
          protein: _exact(row.proCtrl.text),
          carbohydrates: _exact(row.carbCtrl.text),
          fat: _exact(row.fatCtrl.text),
          fiber: _exact(row.fibCtrl.text),
          offlineGuess: row.offlineGuess && !row.edited,
        ),
      extraItem,
    ];
    NutrientRange sum(NutrientRange? Function(NutritionItem) f) {
      var v = 0.0;
      for (final i in carried) {
        v += f(i)?.mid ?? 0;
      }
      return NutrientRange(min: v, max: v);
    }

    final text = '${_controller.text.trim()}, ${extra.label}';
    setState(() {
      _result = NutritionResult(
        canonicalMeal: text,
        items: carried,
        calories: sum((i) => i.calories),
        protein: sum((i) => i.protein),
        carbohydrates: sum((i) => i.carbohydrates),
        fat: sum((i) => i.fat),
        fiber: sum((i) => i.fiber),
        confidence: base.confidence,
        warnings: const [],
        source: base.source,
        createdAt: base.createdAt,
      );
      _controller.text = text;
      _controller.selection = TextSelection.collapsed(offset: text.length);
      _savedMealMatches = const [];
      // One more row under the others; nothing above is rebuilt.
      _appendRows([extraItem], _result!);
    });
  }

  static NutrientRange _exact(String text) {
    final v = double.tryParse(text.trim()) ?? 0;
    return NutrientRange(min: v, max: v);
  }

  Future<void> _onSavePressed() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _saveMeal();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// The row's micros at [kcal]: what it carried (pack label or estimate),
  /// scaled to the saved calories, with the food library filling any gaps.
  Micronutrients? _microsForRow(_IngredientRow row, double kcal) {
    var own = row.micros;
    if (own != null && row.microsKcal > 0 && kcal >= 0) own = own.scaled(kcal / row.microsKcal);
    return MicronutrientLibrary.instance.enrich(row.parsed.normalizedName, kcal, own, preferExisting: true);
  }

  Future<void> _saveMeal() async {
    if (_result == null) return;
    
    final text = _controller.text.trim();
    final updatedItems = <NutritionItem>[];
    double totalCal = 0;
    double totalPro = 0;
    double totalCarb = 0;
    double totalFat = 0;
    double totalFib = 0;
    
    for (final row in _rows) {
      final cVal = double.tryParse(row.calCtrl.text) ?? 0;
      final pVal = double.tryParse(row.proCtrl.text) ?? 0;
      final carbVal = double.tryParse(row.carbCtrl.text) ?? 0;
      final fatVal = double.tryParse(row.fatCtrl.text) ?? 0;
      final fibVal = double.tryParse(row.fibCtrl.text) ?? 0;
      
      updatedItems.add(NutritionItem(
        name: row.parsed.normalizedName,
        quantity: row.parsed.quantity,
        unit: row.parsed.unit,
        estimated: false,
        mode: row.role == FoodRole.completeMeal ? EstimationMode.packagedKnown : EstimationMode.directQuantity,
        calories: NutrientRange(min: cVal, max: cVal),
        protein: NutrientRange(min: pVal, max: pVal),
        carbohydrates: NutrientRange(min: carbVal, max: carbVal),
        fat: NutrientRange(min: fatVal, max: fatVal),
        fiber: NutrientRange(min: fibVal, max: fibVal),
        micros: _microsForRow(row, cVal),
        // Numbers the person set are theirs to log; an untouched offline
        // guess stays marked so it never defines a food for everyone.
        offlineGuess: row.offlineGuess && !row.edited,
        // Fit for the global food list: logged here by the person, sharing
        // on, and not an untouched guess or eating-style resize.
        share: FoodSharingPreference.instance.enabled.value &&
            !((row.offlineGuess || row.styled) && !row.edited),
      ));
      
      totalCal += cVal;
      totalPro += pVal;
      totalCarb += carbVal;
      totalFat += fatVal;
      totalFib += fibVal;
      
      final qty = row.parsed.quantity > 0.0 ? row.parsed.quantity : 1.0;
      
      if (_rememberEdits && (!row.carbSized || row.edited)) {
        // The person's own memory: their numbers, edits included, theirs
        // alone. (The global food list is filled on the server from logged
        // meals, and an edit never changes a food already on it.)
        await UserNutritionMemory.instance.saveOverride(
          row.parsed.normalizedName,
          cVal / qty,
          pVal / qty,
          carbohydratesPerUnit: carbVal / qty,
          fatPerUnit: fatVal / qty,
          fiberPerUnit: fibVal / qty,
          referenceQuantity: qty,
          referenceUnit: row.parsed.unit,
        );
      }
      
      // The person replaced a carb-sized curry amount with their own: learn
      // how much of this kind of curry they really eat with their carbs.
      final sized = row.sizedGrams;
      if (sized != null && !row.carbSized && _rows.any((r) => r.role == FoodRole.primary)) {
        final typed = AccompanimentPortionResolver.explicitGramsOf(NutritionItem(
          name: row.parsed.normalizedName,
          quantity: row.parsed.quantity,
          unit: row.parsed.unit,
          estimated: false,
          mode: EstimationMode.directQuantity,
          calories: const NutrientRange(min: 0, max: 0),
          protein: const NutrientRange(min: 0, max: 0),
        ));
        if (typed != null && (typed - sized).abs() >= 5) {
          await CurryPortionLearner.instance.record(
            AccompanimentPortionResolver.familyOf(row.parsed.normalizedName),
            sizedGrams: sized,
            typedGrams: typed,
          );
        }
      }

      final origCal = row.originalCalories;
      EatingPatternService.instance.recordIngredientCorrection(
        correctedItemRole: row.role,
        mealHasPrimary: _rows.any((r) => r.role == FoodRole.primary),
        pipelineCalEstimate: origCal,
        userCorrectedCal: cVal,
      );
    }
    
    await EatingPatternService.instance.save();
    CloudSyncService.instance.syncEatingPatternsBackground().ignore();
    
    final quality = NutritionResult.assessItems(
      totalCal,
      totalPro,
      text.isNotEmpty ? text : _result!.canonicalMeal,
      updatedItems,
      fat: totalFat,
      fiber: totalFib,
    );
    
    final finalResult = NutritionResult(
      canonicalMeal: text.isNotEmpty ? text : _result!.canonicalMeal,
      items: updatedItems,
      calories: NutrientRange(min: totalCal, max: totalCal),
      protein: NutrientRange(min: totalPro, max: totalPro),
      confidence: 1.0,
      warnings: const [],
      source: 'user_override',
      createdAt: _result!.createdAt,
      carbohydrates: NutrientRange(min: totalCarb, max: totalCarb),
      fat: NutrientRange(min: totalFat, max: totalFat),
      fiber: NutrientRange(min: totalFib, max: totalFib),
      mealQualityScore: quality.score,
      mealQualityExplanation: quality.explanation,
      mealQualityPositive: quality.positive,
      mealQualityImprovement: quality.improvement,
      macrosLockedByUser: true,
      userCorrected: true,
    );
    
    if (kDebugMode) {
      debugPrint('''
=================== REAL APP RUNTIME AUDIT TRACE (AFTER CALCULATE / SAVE) ===================
  9. Detail sheet values after Calc: Calories=${finalResult.calories.mid}, Pro=${finalResult.protein.mid}, Carbs=${finalResult.carbohydrates?.mid}, Fat=${finalResult.fat?.mid}, Fiber=${finalResult.fiber?.mid}, Score=${finalResult.mealQualityScore}
=============================================================================================
''');
    }
    
    final isEditing = widget.initialEntry != null;
    final entry = MealEntry(
      rawInput: widget.initialEntry?.rawInput ?? text,
      result: finalResult,
      addedAt: widget.initialEntry?.addedAt ?? DateTime.now(),
      section: widget.section,
      dayOfWeek: widget.date.weekday,
      parsedFoods: updatedItems.map((i) => i.name).toList(),
      edited: isEditing || true,
      editCount: (widget.initialEntry?.editCount ?? 0) + (isEditing ? 1 : 0),
      finalSavedInput: text,
      userCorrected: true,
      // An edit keeps the entry's identity and is stamped so it wins the
      // cross-device merge over older copies.
      id: widget.initialEntry?.id,
      updatedAt: isEditing ? DateTime.now().toUtc() : null,
    );

    if (isEditing) {
      logFor(widget.date).replace(widget.initialEntry!.section, widget.initialEntry!, entry);
      MealTombstones.instance.recordReplace(dateKey(widget.date), widget.initialEntry!, entry);
      AnalyticsService.instance.track('meal_edited', {'kcal_bucket': AnalyticsService.kcalBucket(entry.calMid)});
    } else {
      logFor(widget.date).add(widget.section, entry);
      AnalyticsService.instance.track('meal_logged', {'method': _usedPhoto ? 'photo' : (_usedBarcode ? 'barcode' : 'text'), 'kcal_bucket': AnalyticsService.kcalBucket(entry.calMid)});
    }
    
    // The in-memory log above is the source of truth, so the screen closes
    // right away. Both writes below update memory synchronously and then
    // persist through coalesced writers that are flushed on app pause/logout.
    MealMemory.instance.store(
      entry.rawInput,
      entry.result,
      finalSavedInput: entry.finalSavedInput,
      canonicalMeal: entry.result.canonicalMeal,
    ).ignore();

    PersistenceService.saveDay(widget.date).ignore();
    // Tell everything that reads the logs (heatmap, avatar rings, Kyno).
    PersistenceService.notifyLogsChanged();
    KynoContextService.instance.invalidate();
    if (!mounted) return;
    // The meal is saved without any row removed above: Undo can't bring one
    // back now.
    _closeUndo();
    // Everything above is already written. The button draws its check
    // (instant under reduced motion), then the screen closes with the entry
    // exactly as before. Close, back or any tap ends the moment at once.
    await _playLoggedMoment();
    if (!mounted) return;
    Navigator.of(context).pop(entry);
  }

  /// Swaps the save button for its "Logged" face and completes when the
  /// check is drawn, or sooner if the person moves on. The commit haptic
  /// already fired once on the tap (KButton), the same frame the save
  /// landed, so none is added here.
  Future<void> _playLoggedMoment() {
    final moment = Completer<void>();
    _loggedMoment = moment;
    setState(() => _logged = true);
    return moment.future;
  }

  void _onLoggedMomentFinished() {
    final moment = _loggedMoment;
    _loggedMoment = null;
    if (moment != null && !moment.isCompleted) moment.complete();
  }


  /// Deletes the meal being edited. No confirmation: the day screen removes
  /// it with an Undo toast, the same as a swipe (UI_UX 7.7).
  void _deleteEntry() {
    KHaptics.commit();
    KynoContextService.instance.invalidate();
    Navigator.of(context).pop(const DeleteSentinel());
  }

  // ─── Small building blocks ──────────────────────────────────────────────────

  Widget _buildField(
    String label,
    TextEditingController ctrl,
    Color color, {
    bool isProminent = false,
  }) {
    final radius = KRadius.sm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                style: KText.caption.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isProminent ? KColor.textSecondary : KColor.textMuted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // The label above is separate text: name the field for TalkBack,
        // and Next walks the numbers in reading order.
        Semantics(
          label: label,
          child: TextField(
          controller: ctrl,
          textInputAction: TextInputAction.next,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*')),
          ],
          cursorColor: KColor.ink,
          style: KText.numSmall.copyWith(
            color: KColor.textPrimary,
            fontSize: isProminent ? 17 : 15,
            fontWeight: isProminent ? FontWeight.w700 : FontWeight.w600,
          ),
          decoration: InputDecoration(
            filled: true,
            fillColor: KColor.fg.withValues(alpha: KColor.isDark ? 0.04 : 0.035),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(
                color: KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border,
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(
                color: isProminent
                    ? color.withValues(alpha: KColor.isDark ? 0.32 : 0.36)
                    : (KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(
                color: KColor.ink,
                width: 1.4,
              ),
            ),
          ),
        ),
        ),
      ],
    );
  }

  /// Whose numbers an unsaved row shows. Changed by the person, or taken
  /// from their own earlier logs: theirs. Otherwise the list's or Kyno's
  /// (Reset brings the app's numbers back, label included).
  Widget _numbersTag(_IngredientRow row) {
    if (row.edited) {
      return Semantics(
        label: 'Numbers you changed for this food',
        excludeSemantics: true,
        child: _Tag(label: 'Your numbers', color: KColor.textSecondary),
      );
    }
    if (row.own) {
      return Semantics(
        label: 'Numbers from your earlier logs of this food',
        excludeSemantics: true,
        child: _Tag(label: 'Your numbers', color: KColor.textSecondary),
      );
    }
    if (row.shared) {
      return Semantics(
        label: 'Numbers other people saved for this food',
        excludeSemantics: true,
        child: _Tag(label: "Others' numbers", color: KColor.textSecondary),
      );
    }
    if (row.offlineGuess) {
      // Kyno could not be reached: say so, so the person checks it.
      return Semantics(
        label: 'Rough guess made offline. Check these numbers',
        excludeSemantics: true,
        child: _Tag(label: 'Rough guess, check it', color: KColor.ember),
      );
    }
    return _Tag(label: "Kyno's estimate", color: KColor.textMuted, filled: true);
  }

  Widget _buildSourceBadge(OverrideSource source) {
    final (label, color) = switch (source) {
      OverrideSource.userCorrected => ('Your numbers', KColor.textSecondary),
    };
    return _Tag(label: label, color: color);
  }

  Widget _buildMealTypeBadge(SavedMealType type) {
    final (label, col) = switch (type) {
      SavedMealType.recurringMeal => ('Recurring', KColor.textSecondary),
      SavedMealType.savedMeal => ('Saved', KColor.textSecondary),
      SavedMealType.rememberedFood => ('Remembered', KColor.textSecondary),
      SavedMealType.oneOffMeal => ('Recent', KColor.textMuted),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: KColor.fg.withValues(alpha: KColor.isDark ? 0.07 : 0.06),
        borderRadius: const BorderRadius.all(Radius.circular(6)),
      ),
      child: Text(
        label,
        style: KText.label.copyWith(
          color: col,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
        ),
      ),
    );
  }

  Widget _buildSavedMealsAutocompleteSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            KIcon(Icons.bookmark_border, size: 16, color: KColor.textMuted),
            const SizedBox(width: 6),
            Text('Saved meals', style: KText.h3.copyWith(fontSize: 14, color: KColor.textSecondary)),
          ],
        ),
        const SizedBox(height: KSpacing.sm),
        ..._savedMealMatches.map((match) {
          final calStr = match.calories.toStringAsFixed(0);
          final proVal = match.protein;
          final proStr = proVal == proVal.truncateToDouble()
              ? proVal.toStringAsFixed(0)
              : proVal.toStringAsFixed(1);
          final carbVal = match.carbohydrates;
          final carbStr = carbVal > 0
              ? ' • ${carbVal.toStringAsFixed(carbVal == carbVal.truncateToDouble() ? 0 : 1)}g C'
              : '';

          return Container(
            margin: const EdgeInsets.only(bottom: KSpacing.sm),
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            decoration: BoxDecoration(
              gradient: KShade.raised(KColor.card),
              borderRadius: KRadius.md,
              border: Border.all(
                color: KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border,
                width: 1,
              ),
            ),
            child: Row(
              children: [
                KIcon(KIcons.food(match.title), size: KIcons.lg),
                const SizedBox(width: KSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        match.title,
                        style: KText.h3.copyWith(
                          fontSize: 15,
                          color: KColor.textPrimary,
                        ),
                        softWrap: true,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _buildMealTypeBadge(match.mealType),
                          KDotStat(calStr, 'kcal', color: KColor.ember),
                          KDotStat(proStr, 'g protein', color: KColor.protein),
                          if (carbStr.isNotEmpty)
                            KDotStat(amount(match.carbohydrates), 'g carbs', color: KColor.carbs),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Pressable(
                  onTap: () => _useSavedMeal(match),
                  semanticLabel: 'Use saved meal ${match.title}',
                  borderRadius: KRadius.pill,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          gradient: KShade.convex(KColor.ink),
                          borderRadius: KRadius.pill,
                          boxShadow: KShadow.lifted,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Use',
                              style: KText.label.copyWith(
                                color: KColor.onInk,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.arrow_forward_rounded,
                              size: 14,
                              color: KColor.onInk,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  // ─── Composer ───────────────────────────────────────────────────────────────

  Widget _buildComposer() {
    // Built once per screen build; only the frame below follows focus. The
    // wait for an estimate is told by the progress line under the button, so
    // the frame itself holds still while estimating.
    final field = TextField(
      controller: _controller,
      focusNode: _focusNode,
      style: KText.body.copyWith(fontSize: 17, color: KColor.textPrimary),
      cursorColor: KColor.ink,
      minLines: 2,
      maxLines: 5,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) {
        if (_controller.text.trim().isNotEmpty && !_loading) {
          KHaptics.commit();
        }
        _calculate();
      },
      decoration: InputDecoration(
        hintText: 'e.g. 2 roti, a katori of dal, some salad',
        hintStyle: KText.body.copyWith(color: KColor.textMuted),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
      ),
    );
    return ValueListenableBuilder<bool>(
      valueListenable: _composerFocused,
      child: field,
      builder: (context, focused, field) => AnimatedContainer(
        duration: KMotion.of(context, KMotion.quick),
        curve: KMotion.easeOut,
        decoration: BoxDecoration(
          gradient: KShade.raised(focused ? KColor.cardHigh : KColor.card),
          borderRadius: KRadius.lg,
          border: Border.all(
            color: focused
                ? KColor.ink
                : (KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border),
            width: focused ? 1.5 : 1,
          ),
          boxShadow: KShadow.card,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: KSpacing.lg,
          vertical: 4,
        ),
        child: field,
      ),
    );
  }

  // ─── Estimate states ────────────────────────────────────────────────────────

  Widget _buildStateArea() {
    final Widget child;
    if (_loading) {
      child = const _EstimateSkeleton(key: ValueKey('loading'));
    } else if (_result != null) {
      child = KeyedSubtree(
        key: const ValueKey('result'),
        // Live totals repaint on their own while macro fields are typed in.
        child: ValueListenableBuilder<int>(
          valueListenable: _totalsTick,
          builder: (context, tick, child) => _buildEstimateSummary(),
        ),
      );
    } else if (_error != null) {
      child = Padding(
        key: const ValueKey('error'),
        padding: const EdgeInsets.only(bottom: KSpacing.xxl),
        child: KErrorCard(
          title: "Couldn't estimate that",
          message: 'Check your connection and try again, or reword the meal a little.',
          onRetry: _calculate,
        ),
      );
    } else {
      child = const _ComposerHint(key: ValueKey('idle'));
    }
    // The height eases between states (the skeleton is taller than the
    // result), so the ingredients below glide up instead of jumping.
    return KEaseSize(
      curve: KMotion.easeOut,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: KMotion.of(context, KMotion.standard),
        reverseDuration: KMotion.of(context, KMotion.quick),
        switchInCurve: KMotion.easeOut,
        switchOutCurve: KMotion.accelerate,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [...previous, ?current],
        ),
        child: child,
      ),
    );
  }

  /// The editor's one entrance: the summary, the header, the rows and the
  /// notes share a single cascade, capped at five steps (275 ms of stagger)
  /// with 12 px of travel.
  static Widget _cascade(int index, Widget child, {bool enabled = true}) => KReveal(
        index: index,
        maxIndex: 5,
        rise: 12,
        duration: KMotion.standard,
        enabled: enabled,
        child: child,
      );

  /// The estimate preview: calories → protein → confidence & macro split,
  /// revealed in one stagger. Values are the live totals (single numbers —
  /// no fabricated ranges).
  Widget _buildEstimateSummary() {
    final r = _result!;
    final confirmed = r.userCorrected || r.macrosLockedByUser;
    final confColor = confirmed
        ? KColor.textSecondary
        : (r.confidence >= 0.86
              ? KColor.ink
              : (r.confidence >= 0.62 ? KColor.textSecondary : KColor.ember));
    final confLabel = confirmed ? 'Your confirmed macros' : r.confidenceLabel;
    final confIcon = confirmed
        ? Icons.lock_rounded
        : (r.confidence >= 0.86 ? Icons.verified_rounded : Icons.tune_rounded);

    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _cascade(
                  0,
                  _HeroStat(
                    label: 'Calories',
                    icon: KIcons.calories,
                    value: _totalCal,
                    decimals: 0,
                    unit: 'kcal',
                    colors: KGradient.fuel,
                  ),
                ),
              ),
              const SizedBox(width: KSpacing.md),
              Expanded(
                child: _cascade(
                  1,
                  _HeroStat(
                    label: 'Protein',
                    icon: KIcons.protein,
                    value: _totalPro,
                    decimals: 1,
                    unit: 'g',
                    colors: KGradient.protein,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: KSpacing.md),
          _cascade(
            2,
            Wrap(
              spacing: KSpacing.sm,
              runSpacing: KSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                KChip(confLabel, color: confColor, icon: confIcon),
                _MiniMacro(
                  label: 'Carbs',
                  value: _totalCarb,
                  color: KColor.carbs,
                ),
                _MiniMacro(
                  label: 'Fat',
                  value: _totalFat,
                  color: KColor.fat,
                ),
                _MiniMacro(
                  label: 'Fiber',
                  value: _totalFib,
                  color: KColor.fiber,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// "Anything on top?": one-tap extras people forget (ghee on roti, sugar
  /// in chai), shown under the ingredients.
  Widget _buildExtras() {
    final extras = HiddenExtras.suggest(_controller.text);
    if (extras.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Anything on top?',
            style: KText.caption.copyWith(color: KColor.textMuted, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: KSpacing.xs),
          Wrap(
            spacing: KSpacing.sm,
            runSpacing: KSpacing.sm,
            children: [
              for (final e in extras)
                ActionChip(
                  avatar: Icon(Icons.add_rounded, size: 16, color: KColor.fuel),
                  label: Text('${e.label} · ${e.kcal.round()} kcal', style: KText.caption.copyWith(color: KColor.textPrimary)),
                  side: BorderSide(color: KColor.fuel.withValues(alpha: 0.3)),
                  backgroundColor: KColor.tint(KColor.fuel, dark: 0.06, light: 0.04),
                  onPressed: () => _addExtra(e),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRememberToggle() {
    return Container(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, 6, 6, 6),
      decoration: BoxDecoration(
        color: KColor.card.withValues(alpha: KColor.isDark ? 0.7 : 1),
        borderRadius: KRadius.md,
        border: Border.all(color: KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.psychology_alt_rounded,
            size: 16,
            color: KColor.textSecondary,
          ),
          const SizedBox(width: KSpacing.sm),
          Expanded(
            child: Text(
              'Remember my numbers for next time',
              style: KText.bodyMedium.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: KColor.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: KSpacing.sm),
          Switch(
            value: _rememberEdits,
            onChanged: (v) {
              KHaptics.select();
              setState(() => _rememberEdits = v);
            },
            activeThumbColor: KColor.onInk,
            activeTrackColor: KColor.ink,
          ),
        ],
      ),
    );
  }

  Widget _buildIngredientsHeader() {
    return _cascade(
      3,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text('Ingredients', style: KText.h2),
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Expanded(
                child: Text(
                  'Tap numbers to edit',
                  textAlign: TextAlign.end,
                  style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: KSpacing.md),
        ],
      ),
    );
  }

  Widget _buildIngredientCard(_IngredientRow row) {
    // Keyed by the row itself, so adding or removing a row never rebuilds,
    // re-reveals or unfocuses the others.
    return _RowPresence(
      key: ObjectKey(row),
      leaving: row.leaving,
      enter: row.restored,
      onGone: () => _onRowGone(row),
      child: _cascade(
        row.revealIndex,
        enabled: !row.restored,
        Container(
        margin: const EdgeInsets.only(bottom: KSpacing.md),
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, 10, 10, 4),
        decoration: KShade.surface(KRadius.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: row.textCtrl,
                    focusNode: row.focusNode,
                    cursorColor: KColor.ink,
                    // A long name takes a second line; Enter still means done.
                    minLines: 1,
                    maxLines: 2,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    style: KText.h3.copyWith(
                      fontSize: 16,
                      color: KColor.textPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: 'e.g. 2 roti',
                      hintStyle: KText.body.copyWith(
                        color: KColor.textDisabled,
                      ),
                      isDense: true,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
                const SizedBox(width: KSpacing.sm),
                AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.quick),
                  child: row.isEstimating
                      ? SizedBox(
                          width: 97,
                          height: 48,
                          child: Center(
                            child: KSpinner(
                              size: 16,
                              color: KColor.textSecondary,
                              semanticsLabel: 'Re-estimating this one',
                            ),
                          ),
                        )
                      : AmountStepper(
                          unit: row.parsed.unit,
                          quantity: row.parsed.quantity,
                          name: row.parsed.normalizedName,
                          onChanged: (q) => _stepRow(row, q),
                          onRemove: () => _deleteRow(row),
                        ),
                ),
              ],
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () => _toggleNumbers(row),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Expanded(
                      // Typing only ticks the totals, so the line follows the
                      // same tick instead of rebuilding the screen.
                      child: ValueListenableBuilder<int>(
                        valueListenable: _totalsTick,
                        builder: (context, tick, child) => _numbersLine(row),
                      ),
                    ),
                    Semantics(
                      button: true,
                      expanded: row.open,
                      label: row.open ? 'Hide the numbers' : 'Change the numbers',
                      onTap: () => _toggleNumbers(row),
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: AnimatedRotation(
                          turns: row.open ? 0.5 : 0,
                          duration: KMotion.of(context, KMotion.standard),
                          curve: KMotion.easeOut,
                          child: Icon(Icons.expand_more_rounded, size: 22, color: KColor.textMuted),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            KEaseSize(
              curve: KMotion.easeOut,
              alignment: Alignment.topCenter,
              child: row.open ? _numberFields(row) : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
      ),
    );
  }

  void _toggleNumbers(_IngredientRow row) {
    if (row.leaving) return;
    KHaptics.select();
    // Closing puts the keyboard away with the fields it was typing in.
    if (row.open) FocusManager.instance.primaryFocus?.unfocus();
    setState(() => row.open = !row.open);
  }

  /// "200 kcal  6 g protein", rolling as the amount steps, and whose numbers
  /// they are.
  Widget _numbersLine(_IngredientRow row) {
    final cal = (double.tryParse(row.calCtrl.text) ?? 0).toStringAsFixed(0);
    final pro = amount(double.tryParse(row.proCtrl.text) ?? 0);
    final number = KText.numSmall.copyWith(fontSize: 16, fontWeight: FontWeight.w700);
    final unit = KText.caption.copyWith(fontSize: 13, color: KColor.textSecondary);
    Widget stat(String value, String word) => Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            KRollingNumber(value, style: number, duration: KMotion.standard),
            Flexible(child: Text(' $word', style: unit)),
          ],
        );
    return Wrap(
      spacing: KSpacing.md,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Semantics(
          label: '$cal kcal, $pro g protein',
          excludeSemantics: true,
          child: Wrap(
            spacing: KSpacing.md,
            runSpacing: 2,
            children: [stat(cal, 'kcal'), stat(pro, 'g protein ')],
          ),
        ),
        // Kyno's own estimate is the usual case and waits inside the opened
        // row; anyone else's numbers, or a rough guess, say so here.
        if (row.isSaved)
          _buildSourceBadge(row.source)
        else if (row.open || !_isPlainEstimate(row))
          _numbersTag(row),
      ],
    );
  }

  bool _isPlainEstimate(_IngredientRow row) => !row.edited && !row.own && !row.shared && !row.offlineGuess;

  /// All five numbers as fields, and what else can be done with the row.
  Widget _numberFields(_IngredientRow row) => Padding(
        padding: const EdgeInsets.only(right: 6, top: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _buildField('Calories (kcal)', row.calCtrl, KColor.calorie, isProminent: true),
                ),
                const SizedBox(width: KSpacing.md),
                Expanded(
                  child: _buildField('Protein (g)', row.proCtrl, KColor.protein, isProminent: true),
                ),
              ],
            ),
            const SizedBox(height: KSpacing.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _buildField('Carbs (g)', row.carbCtrl, KColor.carbs)),
                const SizedBox(width: KSpacing.sm),
                Expanded(child: _buildField('Fat (g)', row.fatCtrl, KColor.fat)),
                const SizedBox(width: KSpacing.sm),
                Expanded(child: _buildField('Fiber (g)', row.fibCtrl, KColor.fiber)),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => _resetItemToOriginal(row),
                      icon: const Icon(Icons.undo_rounded, size: 14),
                      label: const Text('Reset to estimate'),
                      style: TextButton.styleFrom(
                        foregroundColor: KColor.textSecondary,
                        textStyle: KText.caption.copyWith(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                        padding: const EdgeInsets.only(right: 10),
                        minimumSize: const Size(48, 48),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: KColor.textSecondary,
                    size: 20,
                  ),
                  tooltip: 'Remove ingredient',
                  onPressed: () => _deleteRow(row),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _buildAssumptions() {
    final warnings = _result?.userFacingWarnings ?? const <String>[];
    if (warnings.isEmpty) return const SizedBox.shrink();
    // A note, not an alert: a raised neutral card (ember stays for
    // calories and the log action).
    return _cascade(
      4 + _rows.length,
      Container(
        margin: const EdgeInsets.only(bottom: KSpacing.lg),
        padding: const EdgeInsets.all(KSpacing.lg),
        decoration: BoxDecoration(
          gradient: KShade.raised(KColor.cardHigh),
          borderRadius: KRadius.lg,
          border: Border.all(color: KColor.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'How Kyno estimated this',
              style: KText.h3.copyWith(fontSize: 14, color: KColor.textPrimary),
            ),
            const SizedBox(height: KSpacing.sm),
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(top: 3),
                      child: Icon(
                        Icons.info_outline_rounded,
                        color: KColor.textSecondary,
                        size: 13,
                      ),
                    ),
                    const SizedBox(width: KSpacing.sm),
                    Expanded(
                      child: Text(
                        w,
                        style: KText.caption.copyWith(
                          fontSize: 13,
                          color: KColor.textSecondary,
                          height: 1.45,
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

  /// "Leaves 1,773 kcal and 80 g protein today": the answer most people log
  /// for, live while rows change. Null without a target.
  Widget? _leavesLine() {
    final day = DayFuel.of(widget.date);
    if (day.targetKcal <= 0) return null;
    final before = widget.initialEntry; // already counted in the day
    final kcal = day.targetKcal - day.kcal + (before?.calMid.round() ?? 0) - _totalCal.round();
    final protein = day.targetProtein - day.protein + (before?.result.protein.mid.round() ?? 0) - _totalPro.round();
    final when = DateUtils.isSameDay(widget.date, DateTime.now()) ? 'today' : 'that day';
    final words = KText.caption.copyWith(fontSize: 13.5, color: KColor.textSecondary);
    final number = KText.numSmall.copyWith(fontSize: 16, fontWeight: FontWeight.w700);
    final k = thousands(kcal.abs());
    final sentence = [
      if (kcal >= 0) 'Leaves $k kcal' else 'Goes $k kcal over',
      if (day.targetProtein > 0) protein > 0 ? 'and $protein g protein' : 'with protein done',
      when,
    ].join(' ');
    return Semantics(
      label: sentence,
      excludeSemantics: true,
      child: Wrap(
        spacing: 4,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(kcal >= 0 ? 'Leaves' : 'Goes', style: words),
          KRollingNumber(k, style: number, duration: KMotion.standard),
          Text(kcal >= 0 ? 'kcal' : 'kcal over', style: words),
          if (day.targetProtein > 0 && protein > 0) ...[
            Text('and', style: words),
            KRollingNumber('$protein', style: number, duration: KMotion.standard),
            Text('g protein', style: words),
          ] else if (day.targetProtein > 0)
            Text('with protein done', style: words),
          Text(when, style: words),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    final isEditing = widget.initialEntry != null;
    // Lands with the estimate it belongs to: no entrance of its own.
    return Container(
      padding: EdgeInsets.fromLTRB(
        KSpacing.p,
        KSpacing.md,
        KSpacing.p,
        KSpacing.md + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: BoxDecoration(
        color: KColor.surface.withValues(alpha: 0.96),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(
          top: BorderSide(color: KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Warning + running total repaint on their own while macro
          // fields are typed in; the rest of the bar stays as built.
          ValueListenableBuilder<int>(
            valueListenable: _totalsTick,
            builder: (context, tick, child) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                  KEaseSize(
                    curve: KMotion.emphasizedCurve,
                    alignment: Alignment.topCenter,
                    child: _validationWarning == null
                        ? const SizedBox(width: double.infinity)
                        : Semantics(
                            liveRegion: true,
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              margin: const EdgeInsets.only(bottom: KSpacing.md),
                              decoration: BoxDecoration(
                                color: KColor.warning.withValues(alpha: 0.1),
                                borderRadius: KRadius.sm,
                                border: Border.all(
                                  color: KColor.warning.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.warning_amber_rounded,
                                    color: KColor.warning,
                                    size: 16,
                                  ),
                                  const SizedBox(width: KSpacing.sm),
                                  Expanded(
                                    child: Text(
                                      _validationWarning!,
                                      style: KText.caption.copyWith(
                                        fontSize: 13,
                                        color: KColor.warning,
                                        height: 1.4,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  // What the meal leaves of the day; without a target to
                  // count against, the running total.
                  Padding(
                    padding: const EdgeInsets.only(bottom: KSpacing.md),
                    child: _leavesLine() ?? Wrap(
                      spacing: KSpacing.lg,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Total',
                          style: KText.caption.copyWith(fontSize: 13, color: KColor.textMuted),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(color: KColor.calorie, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            // Totals roll digit by digit as rows are edited.
                            Flexible(
                              child: _RollingTotal(
                                value: _totalCal.toStringAsFixed(0),
                                unit: ' kcal',
                                style: KText.numSmall.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(color: KColor.protein, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: _RollingTotal(
                                value: _totalPro.toStringAsFixed(1),
                                unit: 'g protein',
                                style: KText.numSmall.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // Idle / saving is the normal button; a successful save turns it
          // into the drawn-check "Logged" face, then the screen closes.
          AnimatedSwitcher(
            duration: KMotion.of(context, KMotion.quick),
            switchInCurve: KMotion.decelerate,
            switchOutCurve: KMotion.accelerate,
            layoutBuilder: (current, previous) => Stack(
              fit: StackFit.passthrough,
              alignment: Alignment.center,
              children: [...previous, ?current],
            ),
            child: _logged
                ? SizedBox(
                    key: const ValueKey('logged'),
                    width: double.infinity,
                    // The check draws and the screen closes: no hold
                    // beyond the label settling.
                    child: KSuccessPill(
                      label: isEditing ? 'Saved' : 'Logged',
                      hold: _loggedMomentHold,
                      onFinished: _onLoggedMomentFinished,
                    ),
                  )
                : KButton(
                    key: const ValueKey('save'),
                    label: isEditing ? 'Save changes' : 'Log meal',
                    icon: isEditing ? Icons.check_rounded : Icons.add_task_rounded,
                    loading: _saving,
                    onTap: _onSavePressed,
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.initialEntry != null;
    final asking = _askingShown = _asking;
    // While the "Logged" moment plays the meal is already saved. Back, Close
    // or a tap anywhere ends the moment at once, and the route still closes
    // through _saveMeal, so the caller receives the entry exactly once.
    return PopScope(
      canPop: !_logged,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _logged) _onLoggedMomentFinished();
      },
      child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _logged ? (_) => _onLoggedMomentFinished() : null,
      child: KPage(
      tone: KTone.fuel,
      intensity: 0.8,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: Icon(Icons.close_rounded, color: KColor.textPrimary),
          tooltip: 'Close',
          onPressed: _logged ? _onLoggedMomentFinished : () => Navigator.of(context).pop(null),
        ),
        title: Text(
          !isEditing
              ? 'Add to ${widget.section.displayName}'
              : 'Edit ${widget.section.displayName}',
          style: KText.h2,
        ),
        centerTitle: false,
        actions: [
          if (isEditing)
            IconButton(
              icon: Icon(
                Icons.delete_outline_rounded,
                color: KColor.danger,
              ),
              tooltip: 'Delete meal',
              // Saved already: nothing left to delete from here.
              onPressed: _logged ? null : _deleteEntry,
            ),
        ],
      ),
      body: SafeArea(
        bottom: _result == null,
        child: CustomScrollView(
          // Keep the (few) ingredient editors mounted when scrolled away so
          // focus-loss re-estimation and live totals never lose a row.
          cacheExtent: 1600,
          // Scrolling to the totals or the Log button puts the keyboard away.
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  KSpacing.p,
                  4,
                  KSpacing.p,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_photo != null) ...[
                      _PhotoHeader(photo: _photo!),
                      const SizedBox(height: KSpacing.lg),
                    ],
                    // Label and the two other ways in share a line; under
                    // large text the pills wrap below, left-aligned, at full
                    // size (never shrunk).
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: KSpacing.sm,
                      runSpacing: KSpacing.xs,
                      children: [
                        Text('What did you eat?', style: KText.h3.copyWith(color: KColor.textSecondary)),
                        Wrap(
                          spacing: KSpacing.sm,
                          runSpacing: KSpacing.xs,
                          children: [
                            _ComposerPill(
                              icon: KIcons.camera,
                              label: 'Photo',
                              tooltip: 'Snap a photo',
                              semanticLabel: 'Snap a photo of the meal',
                              onTap: _snapPhoto,
                            ),
                            _ComposerPill(
                              icon: KIcons.scan,
                              label: 'Barcode',
                              tooltip: 'Scan barcode',
                              semanticLabel: 'Scan a barcode',
                              onTap: _scanBarcode,
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: KSpacing.md),
                    _buildComposer(),
                    const SizedBox(height: KSpacing.md),
                    // The button holds its place under the thumb: saved meals
                    // that match the text open below it, never above it.
                    KEaseSize(
                      curve: KMotion.easeOut,
                      alignment: Alignment.topCenter,
                      child: !asking
                          ? const SizedBox(width: double.infinity)
                          : KButton(
                              label: _result == null ? 'Estimate macros' : 'Re-estimate',
                              loading: _loading,
                              // Once a preview exists, re-calculating is secondary to saving.
                              outlined: _result != null,
                              onTap: _loading ? null : _calculate,
                            ),
                    ),
                    // Matches are tappable on the very next frame; the space
                    // they take eases open, and closes faster than it opens.
                    KEaseSize(
                      curve: KMotion.easeOut,
                      alignment: Alignment.topCenter,
                      child: AnimatedSwitcher(
                        duration: KMotion.of(context, KMotion.standard),
                        reverseDuration: KMotion.of(context, KMotion.quick),
                        switchInCurve: KMotion.easeOut,
                        switchOutCurve: KMotion.accelerate,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.topCenter,
                          children: [
                            for (final p in previous) IgnorePointer(child: p),
                            ?current,
                          ],
                        ),
                        transitionBuilder: (child, anim) => FadeTransition(
                          opacity: anim,
                          child: SlideTransition(
                            position: Tween(begin: const Offset(0, -0.04), end: Offset.zero)
                                .animate(anim),
                            child: child,
                          ),
                        ),
                        child: asking && _savedMealMatches.isNotEmpty
                            ? Padding(
                                key: const ValueKey('saved-matches'),
                                padding: const EdgeInsets.only(top: KSpacing.md),
                                child: _buildSavedMealsAutocompleteSection(),
                              )
                            : const SizedBox(key: ValueKey('no-matches'), width: double.infinity),
                      ),
                    ),
                    const SizedBox(height: KSpacing.xl),
                    _buildStateArea(),
                  ],
                ),
              ),
            ),

            if (_result != null) ...[
              // A meal has a handful of ingredients: build them eagerly so every
              // row's controllers/fields stay mounted while the user edits.
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildIngredientsHeader(),
                      for (final row in _shown) _buildIngredientCard(row),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KSpacing.p,
                    vertical: KSpacing.sm,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildExtras(),
                      _buildAssumptions(),
                      _buildRememberToggle(),
                      const SizedBox(height: KSpacing.lg),
                      Center(
                        child: TextButton.icon(
                          onPressed: () {
                            KHaptics.select();
                            _addRow();
                          },
                          icon: Icon(
                            Icons.add_rounded,
                            color: KColor.textPrimary,
                          ),
                          label: const Text('Add ingredient'),
                          style: TextButton.styleFrom(
                            foregroundColor: KColor.textPrimary,
                            textStyle: KText.bodyMedium.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(
                              vertical: 12,
                              horizontal: 18,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: KRadius.pill,
                              side: BorderSide(
                                color: KColor.fg.withValues(alpha: KColor.isDark ? 0.18 : 0.2),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 30),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: _result != null ? _buildBottomBar() : null,
      ),
      ),
    );
  }
}

// ─── Private presentational widgets ───────────────────────────────────────────

/// Small rounded tag used for ingredient role / source.
/// The photo the rows were read from: a rounded thumbnail with a plain note,
/// so the rows can be checked against the plate.
class _PhotoHeader extends StatelessWidget {
  const _PhotoHeader({required this.photo});
  final Uint8List photo;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Read from your photo. Check the amounts against your plate.',
      excludeSemantics: true,
      child: Row(
        children: [
          ClipRRect(
            borderRadius: KRadius.md,
            child: Container(
              width: 64,
              height: 64,
              foregroundDecoration: BoxDecoration(
                borderRadius: KRadius.md,
                border: Border.all(color: KColor.fg.withValues(alpha: 0.1)),
              ),
              child: Image.memory(
                photo,
                fit: BoxFit.cover,
                cacheWidth: 192,
                gaplessPlayback: true,
              ),
            ),
          ),
          const SizedBox(width: KSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Read from your photo', style: KText.h3),
                const SizedBox(height: 2),
                Text(
                  'Kyno named the foods and sized them. Fix any amount that looks off.',
                  style: KText.caption.copyWith(color: KColor.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline "Photo" / "Barcode" affordances beside the composer label: quiet
/// outlined pills, 48dp tall, that read as other ways in, not chrome.
class _ComposerPill extends StatelessWidget {
  const _ComposerPill({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.semanticLabel,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final String tooltip;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      // Its long-press buzz would bypass the app's Haptics switch.
      enableFeedback: false,
      // Opens the camera or the scanner: a plain way in, so no haptic. The
      // log inside it buzzes once on its own commit.
      child: Pressable(
        onTap: onTap,
        semanticLabel: semanticLabel,
        borderRadius: KRadius.pill,
        scale: 0.96,
        // 48dp tap height, but only as wide as the pill: a Container with
        // alignment would stretch to the full line and stack the pills.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            widthFactor: 1,
            child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              gradient: KShade.raised(KColor.card),
              borderRadius: KRadius.pill,
              border: Border.all(
                color: KColor.isDark ? KColor.fg.withValues(alpha: 0.12) : KColor.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                KIcon(icon, size: 16, color: KColor.textPrimary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    style: KText.caption.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: KColor.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label, required this.color, this.filled = false});
  final String label;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: filled ? KColor.fg.withValues(alpha: KColor.isDark ? 0.07 : 0.06) : null,
        borderRadius: KRadius.xs,
        border: filled
            ? null
            : Border.all(color: KColor.fg.withValues(alpha: KColor.isDark ? 0.16 : 0.14)),
      ),
      child: Text(
        label,
        style: KText.label.copyWith(
          fontSize: 12,
          letterSpacing: 0,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// One hero number of the estimate preview (calories / protein). The number
/// counts to its live value; the unit is a separate label.
class _HeroStat extends StatelessWidget {
  const _HeroStat({
    required this.label,
    required this.icon,
    required this.value,
    required this.decimals,
    required this.unit,
    required this.colors,
  });

  final String label;
  final IconData icon;
  final double value;
  final int decimals;
  final String unit;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final accent = colors.first;
    final shown = value.toStringAsFixed(decimals);
    return Semantics(
      container: true,
      label: '$label $shown $unit',
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.only(top: 10),
          decoration: BoxDecoration(
            // Printed, not boxed: an ink rule on top, the number below.
            border: Border(top: BorderSide(color: accent, width: 2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  KIcon(icon, size: 15, color: accent),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      style: KText.caption.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: KColor.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: KSpacing.sm),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.end,
                spacing: 4,
                children: [
                  // Rolls up from zero on reveal, then digit by digit as
                  // ingredient numbers change. Tabular, so it never reflows.
                  KRollingNumber(
                    shown,
                    fromZero: true,
                    duration: KMotion.slow,
                    style: KText.numDisplay.copyWith(
                      fontSize: 34,
                      color: KColor.textPrimary,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      unit,
                      style: KText.caption.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ),

            ],
          ),
        ),
      ),
    );
  }
}

class _MiniMacro extends StatelessWidget {
  const _MiniMacro({
    required this.label,
    required this.value,
    required this.color,
  });
  final String label;
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        _RollingTotal(
          prefix: '$label ',
          value: value.toStringAsFixed(0),
          unit: 'g',
          style: KText.caption.copyWith(
            fontSize: 13,
            color: KColor.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// Idle / empty state below the composer: how to talk to Kyno.
class _ComposerHint extends StatelessWidget {
  const _ComposerHint({super.key});

  static const _examples = [
    '2 roti + dal',
    'rice thoda, rajma',
    '1 scoop whey in milk',
  ];

  @override
  Widget build(BuildContext context) {
    // The state area's cross-fade brings it in; it has no entrance of its own.
    return Padding(
      padding: const EdgeInsets.only(bottom: KSpacing.xxl),
      child: Container(
        padding: const EdgeInsets.only(top: KSpacing.lg),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: KColor.fg.withValues(alpha: KColor.isDark ? 0.10 : 0.09))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const KynoMark(size: 20),
                const SizedBox(width: KSpacing.sm),
                Expanded(
                  child: Text('Type it like you’d say it', style: KText.h3),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Katori, roti, thoda, scoop. Kyno gets everyday portions.',
              style: KText.caption.copyWith(fontSize: 13),
            ),
            const SizedBox(height: KSpacing.md),
            Wrap(
              spacing: KSpacing.lg,
              runSpacing: KSpacing.xs,
              children: [
                for (final e in _examples)
                  Text(
                    '“$e”',
                    style: KText.body.copyWith(
                      fontSize: 14,
                      color: KColor.textSecondary,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A number with its words around it ("Carbs 42g", "512 kcal") where only the
/// digits roll when the value changes. Read by screen readers as one phrase.
class _RollingTotal extends StatelessWidget {
  const _RollingTotal({
    required this.value,
    required this.style,
    this.prefix = '',
    this.unit = '',
  });

  final String value;
  final String prefix;
  final String unit;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final st = style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return Semantics(
      label: '$prefix$value$unit',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          if (prefix.isNotEmpty) Text(prefix, style: st),
          KRollingNumber(value, style: st, duration: KMotion.standard),
          // The unit wraps under large text rather than being cut short.
          if (unit.isNotEmpty) Flexible(child: Text(unit, style: st)),
        ],
      ),
    );
  }
}

/// Estimating state: a still skeleton shaped like the estimate preview, under
/// a calm ticked progress line that eases toward ~90% over the usual wait
/// (3 to 8 s). The estimate replaces it the moment it lands. No shimmer, no
/// glow.
class _EstimateSkeleton extends StatelessWidget {
  const _EstimateSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final fill = KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.05);
    Widget box(double h, {double? w, BorderRadius? r}) => Container(
      width: w ?? double.infinity,
      height: h,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: r ?? KRadius.sm,
      ),
    );

    return Semantics(
      liveRegion: true,
      label: 'Crunching your macros',
      child: Padding(
        padding: const EdgeInsets.only(bottom: KSpacing.xxl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeSemantics(
              child: Row(
                children: [
                  const KMacroLoader(size: 32, semanticsLabel: null),
                  const SizedBox(width: KSpacing.md),
                  Expanded(
                    child: KLoadingLabel(
                      textAlign: TextAlign.start,
                      style: KText.bodyMedium.copyWith(color: KColor.textSecondary),
                      messages: const [
                        'Crunching your macros…',
                        'Reading the portions…',
                        'Adding it all up…',
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: KSpacing.sm),
            const KProgressLine(),
            const SizedBox(height: KSpacing.md),
            ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: box(104, r: KRadius.lg)),
                      const SizedBox(width: KSpacing.md),
                      Expanded(child: box(104, r: KRadius.lg)),
                    ],
                  ),
                  const SizedBox(height: KSpacing.md),
                  Row(
                    children: [
                      box(24, w: 110, r: KRadius.pill),
                      const SizedBox(width: KSpacing.sm),
                      Expanded(child: box(12)),
                    ],
                  ),
                  const SizedBox(height: KSpacing.xl),
                  box(132, r: KRadius.lg),
                  const SizedBox(height: KSpacing.md),
                  box(132, r: KRadius.lg),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Moment declaration: ingredient removed
//   trigger: the row's Remove button
//   change:  the row fades out, then the rows below close the gap; Undo
//            puts it back where it was, growing in if it had already gone
//   duration role: quick (160 ms), the fade inside its first 60%
//   haptic:  none (a quiet edit; the Undo toast says what happened)
//   reduced motion: the row goes (and comes back) at once
//
// Size and opacity only, on one ticker per row that only runs while the row
// moves; at rest the row draws exactly as it would without this wrapper.

/// Keeps a removed ingredient on screen while it leaves, and grows a
/// restored one back in. Touches and screen readers skip a leaving row.
class _RowPresence extends StatefulWidget {
  const _RowPresence({
    super.key,
    required this.leaving,
    required this.enter,
    required this.onGone,
    required this.child,
  });

  final bool leaving;

  /// Grow in on first show (a row brought back by Undo).
  final bool enter;

  /// The row has finished leaving.
  final VoidCallback onGone;
  final Widget child;

  @override
  State<_RowPresence> createState() => _RowPresenceState();
}

class _RowPresenceState extends State<_RowPresence> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    value: widget.enter ? 0.0 : 1.0,
  );
  // The gap closes on a soft landing both ways; the fade leaves first.
  late final Animation<double> _size = CurvedAnimation(
    parent: _c,
    curve: KMotion.easeOut,
    reverseCurve: KMotion.easeOut.flipped,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.4, 1.0, curve: KMotion.easeOut),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.leaving) {
      _leave();
    } else if (widget.enter) {
      _show();
    }
  }

  @override
  void didUpdateWidget(covariant _RowPresence old) {
    super.didUpdateWidget(old);
    if (old.leaving == widget.leaving) return;
    if (widget.leaving) {
      _leave();
    } else {
      _show();
    }
  }

  void _show() {
    final d = KMotion.of(context, KMotion.quick);
    if (d == Duration.zero) {
      _c.value = 1;
      return;
    }
    _c.animateTo(1, duration: d);
  }

  void _leave() {
    final d = KMotion.of(context, KMotion.quick);
    if (d == Duration.zero) {
      _c.value = 0;
      // Not mid-build: the parent drops the row on the next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.leaving) widget.onGone();
      });
      return;
    }
    // TickerFuture.then fires only on completion: an Undo that turns the
    // row around mid-way never reports it gone.
    _c.animateBack(0, duration: d).then((_) {
      if (mounted && widget.leaving) widget.onGone();
    });
  }

  @override
  void dispose() {
    (_size as CurvedAnimation).dispose();
    (_fade as CurvedAnimation).dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final leaving = widget.leaving;
    return IgnorePointer(
      ignoring: leaving,
      child: ExcludeSemantics(
        excluding: leaving,
        child: SizeTransition(
          sizeFactor: _size,
          axisAlignment: -1,
          child: FadeTransition(opacity: _fade, child: widget.child),
        ),
      ),
    );
  }
}
