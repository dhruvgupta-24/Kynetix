import '../data/indian_curry_table.dart';
import 'accompaniment_portion_resolver.dart';
import 'food_role_classifier.dart';
import 'user_nutrition_memory.dart';

/// The signed-in person's own recipe for a curry, dal, sabzi, gravy or raita.
///
/// When someone corrects a curry's numbers, what they told the app is how
/// rich THEIR version is (macros per gram), not that they always eat the
/// same amount of it. So their saved numbers become a per 100 g recipe and
/// the amount is still sized by the roti and rice on the plate and their
/// eater type ([AccompanimentPortionResolver]).
///
/// Nothing here is per dish: any food that reads as a curry (a table dish,
/// or any accompaniment the role classifier recognises) works the same way.
/// Reads go through [UserNutritionMemory.overrideFor], so they FAIL CLOSED
/// for anyone but the account whose memory is loaded.
abstract final class UserCurryDensity {
  /// Whether [name] is eaten as a curry alongside roti or rice.
  static bool isCurry(String name) =>
      IndianCurryTable.match(name) != null ||
      FoodRoleClassifier.classify(name) == FoodRole.accompaniment;

  /// The person's own recipe for the curry [name], or null when [name] is not
  /// a curry, they saved nothing for it, or what they saved is not in a
  /// curry measure.
  static CurryDish? dishFor(String name) {
    if (name.trim().isEmpty || !isCurry(name)) return null;
    final o = UserNutritionMemory.instance.overrideFor(name);
    if (o == null) return null;
    return AccompanimentPortionResolver.dishFromPerUnit(
      name: name,
      unit: o.referenceUnit,
      kcalPerUnit: o.caloriesPerUnit,
      proteinPerUnit: o.proteinPerUnit,
      carbsPerUnit: o.carbohydratesPerUnit,
      fatPerUnit: o.fatPerUnit,
      fiberPerUnit: o.fiberPerUnit,
    );
  }

  /// Recipes for every curry in [names] that has one, keyed by lower case
  /// name (the key [AccompanimentPortionResolver.resolve] reads).
  static Map<String, CurryDish> forNames(Iterable<String> names) {
    final out = <String, CurryDish>{};
    for (final n in names) {
      final key = n.toLowerCase().trim();
      if (out.containsKey(key)) continue;
      final dish = dishFor(n);
      if (dish != null) out[key] = dish;
    }
    return out;
  }
}
