import 'dart:math' as math;

import '../data/indian_curry_table.dart';
import '../models/nutrition_result.dart';
import '../models/user_profile.dart' show PortionAnchor;
import 'food_role_classifier.dart';
import 'mock_estimation_service.dart' show NutrientRange;

// ─── AccompanimentPortionResolver ─────────────────────────────────────────────
//
// Sizes the dal, sabzi, chole or gravy in a meal by the roti and rice it was
// eaten with, and by the person's eater type.
//
//   "2 roti with white chane"               → chole to finish 2 roti
//   "3 roti with white chane"               → one roti's worth more
//   "3 roti + 1 ladle rice with white chane" → plus a ladle of rice's worth
//
// A carb first eater uses the curry as a condiment (about 35 g of chole per
// roti); a curry first eater finishes a fuller katori. Rice takes more of a
// liquid dal than a roti does and less of a dry sabzi, so every curry family
// has its own grams per roti and per rice ladle ([CurryFamily.gramsPer]).
//
// Rules:
//   • An amount the person typed always wins: "1 katori dal", "150 g rajma",
//     "2 ladle chole" log exactly that, never scaled.
//   • Several curries share the carbs: together they come to a bit more than
//     one would (1 + 0.3 per extra curry), split by each one's own size.
//   • A curry with no roti or rice is one katori (150 g) per serving.
//   • Items the person pinned (their own saved values, a scanned pack) are
//     left alone.
//   • A curry the person saved their own numbers for keeps THEIR recipe
//     (macros per gram, see [dishFromPerUnit]) but is still sized by the
//     carbs and eater type, so "2 roti + dal" and "2 roti + 1 ladle rice +
//     dal" log different amounts of the same dal.
//   • The stated roti and rice counts are never changed.
//
// Each sized curry is rewritten as "<grams> g" with macros from the person's
// own recipe when they saved one, else from [IndianCurryTable], so the meal
// shows exactly what was counted.

class AccompanimentPortionResolver {
  const AccompanimentPortionResolver._();

  /// One katori of curry.
  static const double katoriGrams = 150;

  /// Several curries together: how much more than one curry is eaten in
  /// total, per extra curry.
  static const double extraCurryShare = 0.3;

  /// Resolves [items]. [pinned] holds lower case names whose values came
  /// from the person and must not change. [userDishes] maps lower case
  /// names to the person's own recipe for that curry (macros per 100 g):
  /// it replaces the table values, the amount is still sized as usual.
  /// [userExact] holds the curries whose item already carries the person's
  /// own saved numbers for the amount they named ("butter chicken" = their
  /// 815 kcal serving): with no roti or rice on the plate those are kept
  /// exactly, with carbs they are sized like any other curry.
  /// [familyScale] is how much more or less of each curry family this person
  /// really eats than their eater type suggests, learned from their own
  /// corrections ([CurryPortionLearner]); it only touches carb-sized amounts.
  static List<NutritionItem> resolve(
    List<NutritionItem> items, {
    required PortionAnchor anchor,
    Set<String> pinned = const {},
    Map<String, CurryDish> userDishes = const {},
    Set<String> userExact = const {},
    Map<CurryFamily, double> familyScale = const {},
  }) {
    if (items.isEmpty) return items;

    // ── Carbs on the plate
    var rotiUnits = 0.0;
    var riceLadles = 0.0;
    final carbIdx = <int>{};
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final roti = _rotiUnits(it);
      if (roti != null) {
        rotiUnits += roti;
        carbIdx.add(i);
        continue;
      }
      final rice = _riceLadles(it);
      if (rice != null) {
        riceLadles += rice;
        carbIdx.add(i);
      }
    }
    final hasCarbs = rotiUnits + riceLadles > 0;

    // Plain rice with a stated amount ("1 plate rice", "2 ladle rice") is
    // counted from cooked rice per 100 g, so a plate is never a ladle.
    items = [
      for (var i = 0; i < items.length; i++)
        carbIdx.contains(i) && !pinned.contains(items[i].name.toLowerCase().trim())
            ? (_plainRiceByAmount(items[i]) ?? items[i])
            : items[i],
    ];

    // ── Curries: explicit amounts first, then the ones sized by the carbs
    final dishes = <int, CurryDish>{};
    final explicitGrams = <int, double>{};
    for (var i = 0; i < items.length; i++) {
      if (carbIdx.contains(i)) continue;
      final it = items[i];
      final key = it.name.toLowerCase().trim();
      if (pinned.contains(key)) continue;
      var dish = userDishes[key] ?? IndianCurryTable.match(it.name);
      if (dish == null) {
        final role = FoodRoleClassifier.classify(it.name);
        if (role == FoodRole.accompaniment) {
          dish = _syntheticDishFor(it);
        }
      }
      if (dish == null) continue;
      dishes[i] = dish;
      final g = explicitGramsOf(it);
      if (g != null) {
        explicitGrams[i] = g;
      } else if (!hasCarbs && userExact.contains(key)) {
        // Eaten on its own: the person's own number for it, untouched.
        dishes.remove(i);
      }
    }
    if (dishes.isEmpty) return _lockCarbs(items, carbIdx);

    final sized = [for (final i in dishes.keys) if (!explicitGrams.containsKey(i)) i];
    // Raita rides alongside the curries rather than sharing their carbs.
    final sharing = sized.where((i) => dishes[i]!.family != CurryFamily.raita).length;
    final share = sharing <= 1 ? 1.0 : (1 + extraCurryShare * (sharing - 1)) / sharing;

    final out = List<NutritionItem>.of(items);
    for (final e in dishes.entries) {
      final i = e.key;
      final dish = e.value;
      final it = items[i];
      double grams;
      if (explicitGrams.containsKey(i)) {
        grams = explicitGrams[i]!;
      } else if (hasCarbs) {
        grams = (rotiUnits * dish.family.gramsPer(anchor, perRoti: true) +
                riceLadles * dish.family.gramsPer(anchor, perRoti: false)) *
            (familyScale[dish.family] ?? 1.0);
        if (dish.family != CurryFamily.raita) grams *= share;
        // An implicit "2 dal" still means two helpings' worth.
        final q = it.mode == EstimationMode.contextualIntake ? 1.0 : math.max(1.0, it.quantity);
        grams *= q;
      } else {
        final q = it.mode == EstimationMode.contextualIntake ? 1.0 : (it.quantity > 0 ? it.quantity : 1.0);
        grams = katoriGrams * q;
      }
      grams = (grams / 5).round() * 5.0;
      if (grams < 5) grams = 5;
      // A typed amount keeps its own words ("2 katori") and stays a typed
      // amount (direct quantity), so a later pass never re-sizes it; a sized
      // one reads in grams.
      final typed = explicitGrams.containsKey(i);
      out[i] = itemFor(dish, grams,
          name: it.name,
          mode: typed ? EstimationMode.directQuantity : it.mode,
          keepMode: typed,
          micros: it.micros,
          oldKcal: it.calories.mid,
          quantity: typed ? it.quantity : null,
          unit: typed ? it.unit : null);
    }
    return _lockCarbs(out, carbIdx);
  }

  /// Whether [items] hold any roti, bread or plain rice to size a curry by.
  static bool hasCarbs(List<NutritionItem> items) =>
      items.any((it) => (_rotiUnits(it) ?? _riceLadles(it) ?? 0) > 0);

  /// [dish] at [grams], with a ±10% range around the table value.
  ///
  /// The item is marked as eaten in context (sized by the meal) unless
  /// [keepMode] is set: an amount the person typed keeps
  /// [EstimationMode.directQuantity] so it is never re-sized.
  static NutritionItem itemFor(
    CurryDish dish,
    double grams, {
    required String name,
    EstimationMode mode = EstimationMode.contextualIntake,
    bool keepMode = false,
    Micronutrients? micros,
    double? oldKcal,
    double? quantity,
    String? unit,
  }) {
    NutrientRange r(double per100) {
      final mid = per100 * grams / 100;
      return NutrientRange(min: mid * 0.9, max: mid * 1.1);
    }

    final kcal = dish.kcal * grams / 100;
    return NutritionItem(
      name: name,
      quantity: quantity ?? grams,
      unit: unit ?? 'g',
      estimated: true,
      mode: !keepMode && mode == EstimationMode.directQuantity ? EstimationMode.contextualIntake : mode,
      calories: r(dish.kcal),
      protein: r(dish.protein),
      carbohydrates: r(dish.carbs),
      fat: r(dish.fat),
      fiber: r(dish.fiber),
      eatingPatternScalarApplied: true,
      // Micros follow the calories they came with.
      micros: micros == null || oldKcal == null || oldKcal <= 0 ? null : micros.scaled(kcal / oldKcal),
    );
  }

  // ── Amounts ─────────────────────────────────────────────────────────────────

  static final RegExp _katoriWord = RegExp(r'\b(katori|katoris|bowl|bowls)\b');
  static final RegExp _ladleWord = RegExp(r'\b(ladle|ladles|scoop|scoops)\b');
  static final RegExp _cupWord = RegExp(r'\b(cup|cups)\b');
  static final RegExp _plateWord = RegExp(r'\b(plate|plates)\b');

  /// Grams of a curry the person stated, or null when they gave only a dish
  /// name (to be sized by the carbs).
  static double? explicitGramsOf(NutritionItem it) {
    if (it.mode == EstimationMode.contextualIntake && it.eatingPatternScalarApplied) {
      return null;
    }
    final unit = it.unit.toLowerCase().trim();
    final q = it.quantity > 0 ? it.quantity : 1.0;
    switch (unit) {
      case 'g' || 'gm' || 'gms' || 'gram' || 'grams' || 'ml':
        return q;
      case 'kg':
        return q * 1000;
      case 'l' || 'litre' || 'liter':
        return q * 1000;
      case 'katori' || 'katoris' || 'bowl' || 'bowls':
        return q * katoriGrams;
      case 'ladle' || 'ladles' || 'scoop' || 'scoops':
        return q * 100;
      case 'cup' || 'cups':
        return q * 200;
      case 'plate' || 'plates':
        return q * 250;
      case 'tbsp' || 'tablespoon' || 'tablespoons':
        return q * 15;
    }
    // "2 katori dal" parses as name "katori dal", unit serving.
    final lc = it.name.toLowerCase();
    if (_katoriWord.hasMatch(lc)) return q * katoriGrams;
    if (_ladleWord.hasMatch(lc)) return q * 100;
    if (_cupWord.hasMatch(lc)) return q * 200;
    if (_plateWord.hasMatch(lc)) return q * 250;
    return null;
  }

  // ── Carbs ───────────────────────────────────────────────────────────────────

  /// Breads by how much curry each takes, relative to a mess roti.
  static final List<(RegExp, double)> _breads = [
    (RegExp(r'\b(butter |garlic )?naans?\b'), 1.8),
    (RegExp(r'\b(laccha|lachha) parathas?\b'), 1.5),
    (RegExp(r'\b(aloo|gobi|paneer|mooli|methi) parathas?\b'), 1.0),
    (RegExp(r'\bparathas?\b|\bparanthas?\b'), 1.3),
    (RegExp(r'\b(kulchas?|bhature|bhaturas?)\b'), 1.5),
    (RegExp(r'\b(tandoori|missi|makki|bajra|jowar) (roti|rotis)\b'), 1.3),
    (RegExp(r'\b(phulka|phulkas)\b'), 0.8),
    (RegExp(r'\b(roti|rotis|rotiyan|chapati|chapatis|chapatti|chapattis|chapathi)\b'), 1.0),
    (RegExp(r'\b(puri|puris|poori|pooris)\b'), 0.6),
    (RegExp(r'\b(theplas?)\b'), 0.9),
    (RegExp(r'\b(pav|pao)\b'), 0.8),
    (RegExp(r'\bbread\b|\bslices?\b'), 0.6),
  ];

  // Rice that is eaten with a curry. Biryani, pulao, khichdi, fried, curd
  // and lemon rice are meals of their own.
  static final RegExp _rice =
      RegExp(r'\b(rice|chawal|chaawal)\b');
  static final RegExp _riceMeal =
      RegExp(r'\b(biryani|pulao|pulav|khichdi|khichri|fried|curd|lemon|tamarind|puliyogare|kheer|poha|flakes|cake|noodles?|paper)\b');

  /// Roti equivalents of [it], or null when it is not a bread eaten with curry.
  static double? _rotiUnits(NutritionItem it) {
    final lc = it.name.toLowerCase();
    if (IndianCurryTable.match(lc) != null) return null;
    for (final (re, factor) in _breads) {
      if (!re.hasMatch(lc)) continue;
      final unit = it.unit.toLowerCase().trim();
      final q = it.quantity > 0 ? it.quantity : 1.0;
      // A weighed roti: a mess roti is about 35 g cooked.
      if (unit == 'g' || unit == 'gram' || unit == 'grams') return q / 35 * factor;
      return q * factor;
    }
    return null;
  }

  /// Rice ladle equivalents (about 100 g cooked) of [it], or null when it is
  /// not plain rice.
  static double? _riceLadles(NutritionItem it) {
    final lc = it.name.toLowerCase();
    if (!_rice.hasMatch(lc) || _riceMeal.hasMatch(lc)) return null;
    final unit = it.unit.toLowerCase().trim();
    final q = it.quantity > 0 ? it.quantity : 1.0;
    switch (unit) {
      case 'ladle' || 'ladles' || 'scoop' || 'scoops':
        return q;
      case 'katori' || 'katoris' || 'bowl' || 'bowls' || 'cup' || 'cups':
        return q * 1.5;
      case 'plate' || 'plates':
        return q * 2.5;
      case 'g' || 'gram' || 'grams':
        return q / 100;
      case 'kg':
        return q * 10;
    }
    // No amount: size it by its calories (a ladle is about 130 kcal).
    final kcal = it.calories.mid;
    return kcal > 0 ? (kcal / 130).clamp(0.5, 6.0) : q;
  }

  static final RegExp _plainRice =
      RegExp(r'^(plain |white |steamed |boiled |sada )?(rice|chawal|chaawal)$');

  /// Cooked white rice per 100 g (IFCT / USDA): 130 kcal, 2.7 g protein,
  /// 28 g carbs, 0.3 g fat, 0.4 g fibre. A ladle is about 100 g.
  static NutritionItem? _plainRiceByAmount(NutritionItem it) {
    final unit = it.unit.toLowerCase().trim();
    const stated = {
      'ladle', 'ladles', 'scoop', 'scoops', 'katori', 'katoris', 'bowl', 'bowls',
      'cup', 'cups', 'plate', 'plates', 'g', 'gram', 'grams', 'kg',
    };
    if (!stated.contains(unit) || !_plainRice.hasMatch(it.name.toLowerCase().trim())) return null;
    final grams = (_riceLadles(it) ?? 0) * 100;
    if (grams <= 0) return null;
    NutrientRange r(double per100) {
      final mid = per100 * grams / 100;
      return NutrientRange(min: mid * 0.92, max: mid * 1.08);
    }

    return NutritionItem(
      name: it.name,
      quantity: it.quantity,
      unit: it.unit,
      estimated: it.estimated,
      mode: it.mode,
      calories: r(130),
      protein: r(2.7),
      carbohydrates: r(28.2),
      fat: r(0.3),
      fiber: r(0.4),
      eatingPatternScalarApplied: true,
      micros: it.micros == null || it.calories.mid <= 0 ? null : it.micros!.scaled(130 * grams / 100 / it.calories.mid),
    );
  }

  static final RegExp _liquidRe = RegExp(
    r'\b(dal|daal|dhal|sambar|sambhar|rasam|kadhi|kadi|soup|shorba|broth|kootu|jhol|tari|saaru|charu|kuzhambu|kulambu)\b',
  );
  static final RegExp _raitaRe = RegExp(
    r'\b(raita|dahi|curd|yogurt|pachadi|tzatziki)\b',
  );
  static final RegExp _legumeRe = RegExp(
    r'\b(chole|chhole|chana|rajma|rajmah|lobia|beans?|chawli|chickpea|chickpeas|kidney bean|kidney beans)\b',
  );
  static final RegExp _richRe = RegExp(
    r'\b(paneer|chicken|meat|mutton|lamb|fish|prawns?|shrimp|egg|anda|machli|soya|chaap|korma|kurma|makhani|kofta|butter|malai|bhurji|tikka|keema|kheema|sukka)\b',
  );
  static final RegExp _dryRe = RegExp(
    r'\b(dry|sukhi|sookhi|fry|bharta|bhujia|jeera|bhindi|karela|tindora|shimla mirch|gobi|gobhi|cabbage|patta|bandh|poriyal|thoran|bhaja)\b',
  );

  /// How [name] is eaten with roti or rice: the table's family when the dish
  /// is known, else read from the words in its name (any dal, kadhi, sabzi,
  /// gravy or raita, listed or not).
  static CurryFamily familyOf(String name) {
    final table = IndianCurryTable.match(name);
    if (table != null) return table.family;
    final lc = name.toLowerCase().trim();
    if (_liquidRe.hasMatch(lc)) return CurryFamily.liquid;
    if (_raitaRe.hasMatch(lc)) return CurryFamily.raita;
    if (_legumeRe.hasMatch(lc)) return CurryFamily.legume;
    if (_richRe.hasMatch(lc)) return CurryFamily.rich;
    if (_dryRe.hasMatch(lc)) return CurryFamily.dry;
    return CurryFamily.vegGravy;
  }

  /// Typical macros per 100 g for a curry of [family] (kcal, protein, carbs,
  /// fat, fibre), used when nothing better is known.
  static (double, double, double, double, double) familyBase(CurryFamily family) => switch (family) {
    CurryFamily.liquid   => (75.0, 3.8, 9.0, 2.2, 1.8),
    CurryFamily.rasam    => (30.0, 1.0, 4.0, 1.1, 0.6),
    CurryFamily.legume   => (130.0, 5.5, 14.0, 5.0, 5.0),
    CurryFamily.rich     => (160.0, 8.0, 7.0, 12.0, 1.5),
    CurryFamily.vegGravy => (80.0, 2.0, 8.0, 4.5, 2.5),
    CurryFamily.dry      => (90.0, 2.0, 9.0, 5.0, 3.0),
    CurryFamily.raita    => (55.0, 2.8, 5.0, 2.5, 0.3),
  };

  /// Grams in one [unit] of a curry, or null when [unit] does not measure a
  /// curry (a piece, a slice, a scoop of powder...). A bare "serving" of a
  /// curry is one katori, the same rule [resolve] uses for a curry eaten
  /// with no roti or rice.
  static double? gramsPerUnit(String unit) {
    switch (unit.toLowerCase().trim()) {
      case 'g' || 'gm' || 'gms' || 'gram' || 'grams' || 'ml':
        return 1;
      case 'kg' || 'l' || 'litre' || 'liter':
        return 1000;
      case 'katori' || 'katoris' || 'bowl' || 'bowls' || 'serving' || 'servings':
        return katoriGrams;
      case 'ladle' || 'ladles':
        return 100;
      case 'cup' || 'cups':
        return 200;
      case 'plate' || 'plates':
        return 250;
      case 'tbsp' || 'tablespoon' || 'tablespoons':
        return 15;
    }
    return null;
  }

  /// The person's own recipe for the curry [name], from the numbers they
  /// saved per one [unit]. Returns a dish with macros per 100 g, or null when
  /// [unit] is not a curry measure or the numbers are empty.
  ///
  /// Energy density is kept between a quarter and four times the dish's
  /// usual value (table dish, else its family) and never above 450 kcal per
  /// 100 g (no real curry is denser), with every macro scaled by the same
  /// factor so the recipe's proportions stay the person's. That only stops
  /// an implausible number from being multiplied by the carbs; a light home
  /// dal and a buttery dal makhani both stay exactly as the person saved.
  static CurryDish? dishFromPerUnit({
    required String name,
    required String unit,
    required double kcalPerUnit,
    required double proteinPerUnit,
    double? carbsPerUnit,
    double? fatPerUnit,
    double? fiberPerUnit,
  }) {
    final g = gramsPerUnit(unit);
    if (g == null || g <= 0 || !kcalPerUnit.isFinite || kcalPerUnit <= 0) return null;
    final family = familyOf(name);
    final table = IndianCurryTable.match(name);
    final (fk, fp, fc, ff, fb) = familyBase(family);
    final refKcal = table?.kcal ?? fk;

    double per100(double? v) => v == null || !v.isFinite || v < 0 ? -1 : v * 100 / g;
    var kcal = per100(kcalPerUnit);
    var pro = per100(proteinPerUnit);
    var carb = per100(carbsPerUnit);
    var fat = per100(fatPerUnit);
    var fib = per100(fiberPerUnit);

    // Missing macros follow the usual dish's proportions at this energy.
    final fill = kcal / refKcal;
    if (pro < 0) pro = (table?.protein ?? fp) * fill;
    if (carb < 0) carb = (table?.carbs ?? fc) * fill;
    if (fat < 0) fat = (table?.fat ?? ff) * fill;
    if (fib < 0) fib = (table?.fiber ?? fb) * fill;

    final double clamped = kcal.clamp(refKcal * 0.25, math.min(refKcal * 4.0, 450.0)).toDouble();
    if (clamped != kcal) {
      final f = clamped / kcal;
      kcal = clamped;
      pro *= f;
      carb *= f;
      fat *= f;
      fib *= f;
    }
    return CurryDish(name, family, kcal, pro, carb, fat, fib, aliases: [name.toLowerCase().trim()]);
  }

  /// Builds a dynamic [CurryDish] for any accompaniment not in the static
  /// [IndianCurryTable], using its estimated macros per 100g.
  static CurryDish _syntheticDishFor(NutritionItem it) {
    final lc = it.name.toLowerCase().trim();
    final family = familyOf(lc);
    final (baseKcal100, basePro100, baseCarb100, baseFat100, baseFib100) = familyBase(family);

    final kcalMid = it.calories.mid;
    final double kcal100, pro100, carb100, fat100, fib100;
    if (kcalMid > 0) {
      final refGrams = (it.unit.toLowerCase() == 'g' || it.unit.toLowerCase() == 'ml') && it.quantity > 0
          ? it.quantity
          : katoriGrams;
      final scaleTo100 = 100.0 / refGrams;
      kcal100 = (kcalMid * scaleTo100).clamp(20.0, 450.0);
      pro100 = (it.protein.mid * scaleTo100).clamp(0.0, 50.0);
      carb100 = ((it.carbohydrates?.mid ?? 0) * scaleTo100).clamp(0.0, 50.0);
      fat100 = ((it.fat?.mid ?? 0) * scaleTo100).clamp(0.0, 40.0);
      fib100 = ((it.fiber?.mid ?? 0) * scaleTo100).clamp(0.0, 20.0);
    } else {
      kcal100 = baseKcal100;
      pro100 = basePro100;
      carb100 = baseCarb100;
      fat100 = baseFat100;
      fib100 = baseFib100;
    }

    return CurryDish(
      it.name,
      family,
      kcal100,
      pro100,
      carb100,
      fat100,
      fib100,
      aliases: [lc],
    );
  }

  /// The stated roti and rice counts must never be rescaled by the later
  /// eater-type pass.
  static List<NutritionItem> _lockCarbs(List<NutritionItem> items, Set<int> carbIdx) {
    if (carbIdx.isEmpty) return items;
    return [
      for (var i = 0; i < items.length; i++)
        carbIdx.contains(i) && !items[i].eatingPatternScalarApplied ? items[i].withScalar(1.0) : items[i],
    ];
  }
}
