import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models/recipe.dart';
import 'app_state_provider.dart';
import 'domain_providers.dart';

/// Hard ceiling for the "Dinner in 20" list: prep + cook must fit inside it.
const int kDinnerIn20MaxMinutes = 20;

/// A meal that fits inside the 20-minute window plus how it lines up with the
/// shopper's ingredients, so the list can explain *why* it is ranked where it
/// is ("You have 2 of 4 ingredients").
class QuickMeal {
  const QuickMeal({
    required this.recipe,
    required this.missing,
    required this.matched,
  });

  final Recipe recipe;

  /// Ingredient names the shopper already has in the pantry / most recent scan.
  final List<String> matched;

  /// Ingredient names the shopper still needs.
  final List<String> missing;

  int get missingCount => missing.length;
}

/// Forgiving ingredient matching: "Bread slices" counts for "Bread", "Eggs"
/// for "Egg" and "Ripe plantains" for "Plantain", while "Pea" never matches
/// "Peanut". Matching is done per token so phrases and plurals both work.
bool _matchesIngredient(String ingredientName, Set<String> available) {
  final name = ingredientName.toLowerCase().trim();
  final nameTokens = name.split(RegExp(r'[^a-z0-9#]+'));
  for (final candidate in available) {
    final key = candidate.toLowerCase().trim();
    if (_form(key) == _form(name)) return true;
    for (final token in key.split(RegExp(r'[^a-z0-9#]+'))) {
      if (token.isEmpty) continue;
      final form = _form(token);
      if (nameTokens.any((t) => _form(t) == form)) return true;
    }
  }
  return false;
}

/// Lower-cases and strips a trailing plural 's' so eggs/egg, peas/pea and
/// plantains/plantain all compare equal.
String _form(String value) {
  final word = value.trim();
  if (word.endsWith('s') && word.length > 3) {
    return word.substring(0, word.length - 1);
  }
  return word;
}

bool _passesDiets(Recipe recipe, List<DietTag> diets) =>
    diets.every(recipe.diets.contains);

bool _hitsAllergy(Recipe recipe, List<String> allergies) =>
    recipe.ingredients.any((ingredient) {
      final name = ingredient.name.toLowerCase();
      return allergies.any((a) => name.contains(a.toLowerCase().trim()));
    });

/// Builds the ranked "Dinner in 20" list from the full [recipes] pool.
///
/// Ordering rules:
/// * only meals whose total time is ≤ [kDinnerIn20MaxMinutes] ever appear, and
///   strict duplicates (same id / same title) are dropped;
/// * diets and allergies from the profile are respected;
/// * when the shopper has ingredients available the meals they can make
///   cheapest (fewest missing) float to the top, with time as the tiebreak —
///   otherwise the list is purely fastest-first with saved/previous picks as a
///   gentle tiebreak. Time never loses to taste.
List<QuickMeal> rankDinnerIn20({
  required List<Recipe> recipes,
  Set<String> available = const {},
  List<DietTag> diets = const [],
  List<String> allergies = const [],
  Set<String> favoriteIds = const {},
}) {
  final seenIds = <String>{};
  final seenTitles = <String>{};
  final pool = <Recipe>[];
  for (final recipe in recipes) {
    if (recipe.totalMinutes > kDinnerIn20MaxMinutes) continue;
    if (!seenIds.add(recipe.id)) continue;
    if (!seenTitles.add(recipe.title.toLowerCase().trim())) continue;
    if (!_passesDiets(recipe, diets)) continue;
    if (_hitsAllergy(recipe, allergies)) continue;
    pool.add(recipe);
  }

  final meals = <QuickMeal>[
    for (final recipe in pool)
      QuickMeal(
        recipe: recipe,
        matched: recipe.ingredients
            .where((ingredient) => _matchesIngredient(ingredient.name, available))
            .map((ingredient) => ingredient.name)
            .toList(growable: false),
        missing: recipe.ingredients
            .where((ingredient) => !_matchesIngredient(ingredient.name, available))
            .map((ingredient) => ingredient.name)
            .toList(growable: false),
      ),
  ];

  if (available.isEmpty) {
    meals.sort((a, b) {
      final byTime = a.recipe.totalMinutes.compareTo(b.recipe.totalMinutes);
      if (byTime != 0) return byTime;
      final bySaved = _savedTail(b.recipe.id, favoriteIds).compareTo(
        _savedTail(a.recipe.id, favoriteIds),
      );
      if (bySaved != 0) return bySaved;
      return b.recipe.rating.compareTo(a.recipe.rating);
    });
  } else {
    meals.sort((a, b) {
      final byMissing = a.missingCount.compareTo(b.missingCount);
      if (byMissing != 0) return byMissing;
      final byTime = a.recipe.totalMinutes.compareTo(b.recipe.totalMinutes);
      if (byTime != 0) return byTime;
      final byRating = b.recipe.rating.compareTo(a.recipe.rating);
      if (byRating != 0) return byRating;
      return a.recipe.title.compareTo(b.recipe.title);
    });
  }
  return meals;
}

/// 1 when the meal is in the saved/previous-picks set, 0 otherwise — used only
/// as a tiebreak *after* time, so a saved meal never overtakes a faster one.
int _savedTail(String id, Set<String> favorites) => favorites.contains(id) ? 1 : 0;

/// The "Dinner in 20" recommendations.
///
/// Watches the full recipe pool (catalog + AI-generated), the profile
/// (diets/allergies + family size), the pantry, the most recent scan and saved
/// picks. Because this is a plain provider over watched inputs the filtered +
/// ranked list is cached and only recomputed when one of those inputs changes.
final dinnerIn20Provider = Provider<List<QuickMeal>>((ref) {
  final repo = ref.watch(recipeRepositoryProvider);
  final profile = ref.watch(appStateProvider.select((s) => s.value?.profile));
  final pantryNames =
      ref.watch(pantryProvider).map((item) => item.name).toSet();
  final recent = ref.watch(recentScanProvider);
  final favorites =
      ref.watch(favoritesProvider.select((s) => s.recipeIds));
  return rankDinnerIn20(
    recipes: repo.all(),
    available: <String>{
      ...pantryNames,
      if (recent != null && !recent.dismissed) ...recent.names,
    },
    diets: profile?.diets ?? const <DietTag>[],
    allergies: profile?.allergies ?? const <String>[],
    favoriteIds: favorites,
  );
});