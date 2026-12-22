import '../models/recipe.dart';
import '../models/scan.dart';
import '../repositories/recipe_repository.dart';
import 'ingredient_detection.dart';

/// A recipe is only worth suggesting when the scan covers a meaningful part of
/// it. Two paths qualify a dish:
///
/// * it shares at least [kMinMatchedIngredients] scanned ingredients (a genuine
///   overlap, even on a long ingredient list), or
/// * the scan already covers at least [kMinRecipeMatch] of it (the shopper has
///   most of a short recipe, e.g. 1 of 2).
///
/// Anything weaker is noise — a single shared pantry staple should never drag
/// an unrelated dish into the results.
const int kMinMatchedIngredients = 2;
const double kMinRecipeMatch = 0.5;

class RecipeMatch {
  const RecipeMatch({
    required this.recipe,
    required this.matched,
    required this.missing,
    required this.reason,
  });

  final Recipe recipe;
  final List<String> matched;
  final List<String> missing;
  final String reason;

  /// How many ingredients were considered at all — everything except the ones
  /// filtered out by the chef's allergies.
  int get considered => matched.length + missing.length;

  /// The share of the dish the scan covers (0 → 1). This is the headline
  /// number: the higher it is, the less the shopper still has to buy.
  double get matchRatio => considered == 0 ? 0 : matched.length / considered;

  /// [matchRatio] as a whole percentage, e.g. 67.
  int get matchPercent => (matchRatio * 100).round();

  /// How many of the considered ingredients the shopper still needs.
  int get missingCount => missing.length;

  /// Preparation plus cooking time in minutes.
  int get totalMinutes => recipe.minutes;

  /// Whether the overlap is strong enough to show this dish at all.
  bool get isRelevant =>
      matched.length >= kMinMatchedIngredients || matchRatio >= kMinRecipeMatch;
}

/// Ranks suggestions the way a hungry cook reads them — best match first:
///
/// 1. highest ingredient-match percentage,
/// 2. fewest missing ingredients,
/// 3. quickest total time (preparation + cooking),
/// 4. simplest technique (Easy → Medium → Hard),
/// 5. best rated, as the final tie-break.
///
/// Every suggestion therefore comes from what was actually detected — the
/// order is computed per scan, never read from a fixed list.
int compareSuggestions(RecipeMatch a, RecipeMatch b) {
  final byMatch = b.matchRatio.compareTo(a.matchRatio);
  if (byMatch != 0) return byMatch;

  final byMissing = a.missingCount.compareTo(b.missingCount);
  if (byMissing != 0) return byMissing;

  final byTime = a.totalMinutes.compareTo(b.totalMinutes);
  if (byTime != 0) return byTime;

  final byDifficulty = a.recipe.difficulty.index.compareTo(
    b.recipe.difficulty.index,
  );
  if (byDifficulty != 0) return byDifficulty;

  final byRating = b.recipe.rating.compareTo(a.recipe.rating);
  if (byRating != 0) return byRating;

  return a.recipe.title.compareTo(b.recipe.title);
}

abstract class AiService {
  Future<IngredientDetections> detectIngredients(List<ScanImage> images);

  Future<List<RecipeMatch>> suggestRecipes({
    required List<String> ingredients,
    required List<DietTag> diets,
    required List<String> allergies,
  });

  Future<List<RecipeMatch>> suggestNigerian({
    required List<String> ingredients,
  });
}

/// What a demo scan seed represents. Real captures are judged by
/// [ImageQualityAnalyzer]; the demo camera has no pixels, so the seed names the
/// scene instead.
enum DemoScene { food, noFood, lowConfidence, blurry, dark }

class DemoAiService implements AiService {
  static const _fridge = [
    'Eggs',
    'Spinach',
    'Cherry tomatoes',
    'Cheddar',
    'Greek yogurt',
    'Bell peppers',
    'Chicken thighs',
    'Milk',
    'Butter',
    'Onion',
  ];

  static const _cupboard = [
    'Pasta',
    'Canned tomatoes',
    'Garlic',
    'Olive oil',
    'Rice',
    'Red lentils',
    'Flour',
    'Miso paste',
  ];

  static const _freezer = [
    'Salmon fillets',
    'Frozen berries',
    'Sweetcorn',
    'Peas',
  ];

  List<String> _pool(int seed) => switch (seed.abs() % 3) {
    0 => _fridge,
    1 => _cupboard,
    _ => _freezer,
  };

  /// The demo camera has no real pixels, so a seed stands in for the scene:
  /// seeds 0–4 are a typical kitchen (food), while 5–9 replay the tricky
  /// captures the accuracy work targets.
  DemoScene _scene(int seed) => switch (seed.abs() % 10) {
    5 || 6 => DemoScene.noFood,
    7 => DemoScene.lowConfidence,
    8 => DemoScene.blurry,
    9 => DemoScene.dark,
    _ => DemoScene.food,
  };

  List<DetectedIngredient> _foodDetections(int seed, {double cap = 0.99}) {
    final pool = _pool(seed);
    final count = 4 + (seed.abs() % 3);
    final boxes = _gridBoxes(count);
    final items = <DetectedIngredient>[];
    for (var i = 0; i < count; i++) {
      final name = pool[(seed.abs() + i * 3) % pool.length];
      final confidence = 0.85 + ((seed.abs() * 37 + i * 13) % 15) / 100;
      items.add(
        DetectedIngredient(
          name: name,
          confidence: confidence.clamp(0.85, cap),
          sourceSeed: seed,
          box: boxes[i],
        ),
      );
    }
    return items;
  }

  /// Deterministic, non-overlapping boxes laid out on a grid. The demo camera
  /// has no pixels, so this stands in for a localiser: every box stays inside
  /// the frame with padding, and boxes never overlap each other.
  static List<NormalizedBox> _gridBoxes(int count) {
    const cols = 2;
    final rows = (count / cols).ceil();
    const padX = 0.05;
    const padY = 0.06;
    return [
      for (var i = 0; i < count; i++)
        NormalizedBox.fromLtrb(
          (i % cols) / cols + padX,
          (i ~/ cols) / rows + padY,
          (i % cols + 1) / cols - padX,
          (i ~/ cols + 1) / rows - padY,
        ),
    ];
  }

  @override
  Future<IngredientDetections> detectIngredients(List<ScanImage> images) async {
    await Future<void>.delayed(const Duration(milliseconds: 2100));

    // The demo pipeline has no pixels to read: it replays a named scene from
    // the image seed. That is fine for the seeded "demo scan", but a real
    // capture carries bytes we cannot interpret here, so we must never turn
    // one into a fabricated result. Report it as unavailable instead.
    if (images.any((image) => image.hasBytes)) {
      return const IngredientDetections(unavailable: true);
    }

    final accepted = <String, DetectedIngredient>{};
    final rejected = <String, DetectedIngredient>{};
    var qualityProblem = false;

    for (final image in images) {
      switch (_scene(image.seed)) {
        case DemoScene.food:
          for (final item in _foodDetections(image.seed)) {
            final key = item.name.toLowerCase();
            if (item.confidence >= kMinIngredientConfidence) {
              accepted.putIfAbsent(key, () => item);
            } else {
              rejected.putIfAbsent(key, () => item);
            }
          }
        case DemoScene.noFood:
          break;
        case DemoScene.lowConfidence:
          for (final item in _foodDetections(image.seed)) {
            rejected.putIfAbsent(
              item.name.toLowerCase(),
              () => DetectedIngredient(
                name: item.name,
                confidence: 0.42 + (item.confidence - 0.85) * 1.2,
                sourceSeed: image.seed,
                box: item.box,
              ),
            );
          }
        case DemoScene.blurry:
        case DemoScene.dark:
          qualityProblem = true;
      }
    }

    if (qualityProblem && accepted.isEmpty) {
      return const IngredientDetections(
        qualityError: 'Image quality is too low for ingredient detection.',
      );
    }
    rejected.removeWhere((key, _) => accepted.containsKey(key));
    return IngredientDetections(
      ingredients: accepted.values.toList(growable: false),
      lowConfidence: rejected.values.toList(growable: false),
    );
  }

  static const _aliases = <String, Set<String>>{
    'Tomatoes': {'tomato', 'fresh tomatoes', 'chopped tomatoes'},
    'Tomato paste': {'tomato paste', 'tomato puree', 'tin tomato'},
    'Pepper (Scotch bonnet)': {
      'pepper',
      'scotch bonnet',
      'scotch bonnets',
      'ata rodo',
      'fresh pepper',
    },
    'Green chilli (Ata rodo)': {'green chilli', 'chilli', 'ata rodo'},
    'Onion': {'onions', 'chopped onion'},
    'Red onion': {'red onions'},
    'Eggs': {'egg'},
    'Spinach': {'fresh spinach'},
    'Chicken thighs': {'chicken thigh', 'chicken drumsticks', 'chicken breast'},
    'Beef sirloin': {'beef', 'sirloin'},
    'Carrot': {'carrots'},
    'Green beans': {'green bean'},
    'Sweetcorn': {'corn', 'sweet corn'},
    'Garlic': {'garlic cloves'},
    'Ginger': {'fresh ginger', 'ginger root'},
    'Yam': {'white yam', 'punched yam', 'yam tuber'},
    'Ripe plantain': {'plantain', 'dodo', 'ripe plantain', 'plantains'},
    'Black-eyed beans': {'beans', 'black eyed beans', 'brown beans'},
    'Honey beans': {'ere'},
    'Palm oil': {'palm oil', 'red palm oil'},
    'Red palm oil': {'red palm oil'},
    'Egusi seeds': {'egusi', 'melon seeds', 'egusi seeds'},
    'Ogbono seeds': {'ogbono', 'wild mango seeds'},
    'Crayfish': {'crayfish powder', 'ground crayfish'},
    'Stockfish': {'dry stockfish', 'dried stockfish'},
    'Dried fish': {'dry fish'},
    'Smoked fish': {'smoked mackerel'},
    'Catfish': {'fish', 'fresh fish', 'catfish'},
    'Assorted meats': {'assorted meat', 'chicken', 'gizzard'},
    'Goat meat or catfish': {'goat meat', 'goat'},
    'Mackerel or corned beef': {'mackerel', 'corned beef'},
    'Prawns': {'prawn', 'shrimp', 'shrimps'},
    'Periwinkle': {'periwinkles'},
    'Bitterleaf': {'bitter leaf', 'bitter leaves'},
    'Ugu leaves': {'ugu', 'pumpkin leaves'},
    'Waterleaf': {'water leaves'},
    'Scent leaves': {'scent leaf', 'nchanwu'},
    'Oha leaves': {'oha', 'oha leaf'},
    'Okazi leaves': {'okazi', 'okazi leaf', 'ukazi'},
    'Locust beans (Iru)': {'iru', 'locust beans'},
    'Palm nut concentrate': {'palm nut', 'banga'},
    'Cocoyam': {'taro', 'ede', 'malanga'},
    'Pepper soup spice': {'pepper soup', 'pepper soup mix'},
    'Suya pepper (Yaji)': {'suya pepper', 'suya spice', 'yaji'},
    'Groundnut oil': {'peanut oil'},
    'Coconut milk': {'coconut cream', 'coconut'},
    'Yam flour (Elubo)': {'yam flour', 'elubo', 'amala flour'},
    'Rice': {'long grain rice', 'basmati rice'},
    'Ofada rice': {'ofada', 'local rice'},
  };

  bool _have(String ingredient, Set<String> available) {
    final name = ingredient.toLowerCase();
    if (available.contains(name)) return true;
    final aliases = _aliases[ingredient];
    if (aliases == null) return false;
    return aliases.any(available.contains);
  }

  List<RecipeMatch> _matchRecipes({
    required Iterable<Recipe> pool,
    required Set<String> available,
    required Set<String> blocked,
    required List<DietTag> diets,
  }) {
    final matches = <RecipeMatch>[];
    for (final recipe in pool) {
      if (!diets.every(recipe.diets.contains)) continue;
      // Never suggest a recipe that contains an allergen. Hiding the allergen
      // line but keeping the dish would be unsafe.
      final containsAllergen = recipe.ingredients.any(
        (ingredient) => blocked.any(
          (allergen) => ingredient.name.toLowerCase().contains(allergen),
        ),
      );
      if (containsAllergen) continue;
      final matched = recipe.ingredients
          .where((i) => _have(i.name, available))
          .map((i) => i.name)
          .toList();
      final missing = recipe.ingredients
          .where((i) => !_have(i.name, available))
          .map((i) => i.name)
          .toList();
      final match = RecipeMatch(
        recipe: recipe,
        matched: matched,
        missing: missing,
        reason: _reason(matched.length, missing.length + matched.length),
      );
      if (!match.isRelevant) continue;
      matches.add(match);
    }
    return matches;
  }

  @override
  Future<List<RecipeMatch>> suggestRecipes({
    required List<String> ingredients,
    required List<DietTag> diets,
    required List<String> allergies,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final available = ingredients.map((e) => e.toLowerCase().trim()).toSet();
    final blocked = allergies
        .map((e) => e.toLowerCase().trim())
        .where((e) => e.isNotEmpty)
        .toSet();

    final matches = _matchRecipes(
      pool: kCatalog,
      available: available,
      blocked: blocked,
      diets: diets,
    );

    matches.sort(compareSuggestions);
    return matches;
  }

  @override
  Future<List<RecipeMatch>> suggestNigerian({
    required List<String> ingredients,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final available = ingredients.map((e) => e.toLowerCase()).toSet();
    final matches = _matchRecipes(
      pool: kCatalog.where((r) => r.isNigerian),
      available: available,
      blocked: const {},
      diets: const [],
    );
    matches.sort(compareSuggestions);
    return matches;
  }

  String _reason(int matched, int considered) {
    if (considered == 0) return 'Built around your scan';
    final percent = (matched / considered * 100).round();
    final missing = considered - matched;
    if (missing == 0) return 'You have everything for this';
    if (percent >= 70) {
      return '$percent% match — only $missing to buy';
    }
    if (percent >= 50) return '$percent% match with what you scanned';
    return 'Uses $matched of the ingredients you scanned';
  }
}
