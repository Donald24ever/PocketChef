import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pocketchef_ai/data/models/recipe.dart';
import 'package:pocketchef_ai/data/services/ai_service.dart';
import 'package:pocketchef_ai/features/recipes/recipes_screen.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

Recipe _recipe({
  required String id,
  required int minutes,
  List<String> ingredients = const ['Rice'],
  Difficulty difficulty = Difficulty.easy,
  double rating = 4.5,
}) {
  return Recipe(
    id: id,
    title: id,
    blurb: '$id blurb',
    artSeed: id,
    imageUrl: '',
    cuisine: 'Test',
    minutes: minutes,
    calories: 400,
    servings: 2,
    difficulty: difficulty,
    rating: rating,
    ratingCount: 10,
    meals: const [MealType.dinner],
    diets: const [],
    ingredients: [
      for (final name in ingredients)
        RecipeIngredient(name: name, aisle: Aisles.pantry),
    ],
    steps: const [RecipeStep(text: 'Cook', minutes: 5)],
    chefNote: '',
  );
}

RecipeMatch _match({
  required Recipe recipe,
  required List<String> matched,
  required List<String> missing,
}) => RecipeMatch(
  recipe: recipe,
  matched: matched,
  missing: missing,
  reason: 'test',
);

void main() {
  group('compareSuggestions', () {
    test('Test case 1: the highest ingredient match wins over speed', () {
      // Everything on hand but a long cook vs. half the dish in minutes.
      final full = _match(
        recipe: _recipe(id: 'full', minutes: 45),
        matched: const ['Eggs', 'Spinach', 'Onion'],
        missing: const [],
      );
      final partial = _match(
        recipe: _recipe(id: 'partial', minutes: 5),
        matched: const ['Eggs', 'Spinach'],
        missing: const ['Onion', 'Garlic'],
      );

      expect(full.matchPercent, 100);
      expect(partial.matchPercent, 50);
      expect(compareSuggestions(full, partial), lessThan(0));
    });

    test('Test case 2: on equal match, fewer missing ingredients wins', () {
      final twoMissing = _match(
        recipe: _recipe(id: 'a', minutes: 20),
        matched: const ['Eggs', 'Spinach'],
        missing: const ['Onion', 'Garlic'],
      );
      final threeMissing = _match(
        recipe: _recipe(id: 'b', minutes: 20),
        matched: const ['Eggs', 'Milk', 'Flour'],
        missing: const ['Butter', 'Sugar', 'Cream'],
      );

      expect(twoMissing.matchRatio, threeMissing.matchRatio);
      expect(twoMissing.missingCount, 2);
      expect(threeMissing.missingCount, 3);
      expect(compareSuggestions(twoMissing, threeMissing), lessThan(0));
    });

    test('Test case 3: on equal match and missing, the quicker meal wins', () {
      final slow = _match(
        recipe: _recipe(id: 'slow', minutes: 40),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      final quick = _match(
        recipe: _recipe(id: 'quick', minutes: 8),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      expect(compareSuggestions(quick, slow), lessThan(0));
    });

    test('Test case 3b: then the easier technique wins', () {
      final hard = _match(
        recipe: _recipe(id: 'hard', minutes: 20, difficulty: Difficulty.hard),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      final easy = _match(
        recipe: _recipe(id: 'easy', minutes: 20, difficulty: Difficulty.easy),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      expect(compareSuggestions(easy, hard), lessThan(0));
    });

    test('Test case 4: then the better rating wins', () {
      final low = _match(
        recipe: _recipe(id: 'low', minutes: 20, rating: 3.9),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      final high = _match(
        recipe: _recipe(id: 'high', minutes: 20, rating: 4.8),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      expect(compareSuggestions(high, low), lessThan(0));
    });
  });

  group('relevance threshold', () {
    test('a single staple on a long recipe is not relevant', () {
      final weak = _match(
        recipe: _recipe(id: 'weak', minutes: 20),
        matched: const ['Salt'],
        missing: const ['A', 'B', 'C'],
      );
      expect(weak.isRelevant, isFalse);
    });

    test('covering half of a short recipe is relevant', () {
      final half = _match(
        recipe: _recipe(id: 'half', minutes: 20),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      expect(half.matchRatio, 0.5);
      expect(half.isRelevant, isTrue);
    });

    test('two shared ingredients are relevant even on a long recipe', () {
      final overlap = _match(
        recipe: _recipe(id: 'overlap', minutes: 20),
        matched: const ['Eggs', 'Spinach'],
        missing: const ['A', 'B', 'C', 'D', 'E'],
      );
      expect(overlap.matchRatio, lessThan(kMinRecipeMatch));
      expect(overlap.isRelevant, isTrue);
    });
  });

  group('DemoAiService.suggestRecipes', () {
    final service = DemoAiService();

    test('results are all relevant and sorted best-match-first', () async {
      final matches = await service.suggestRecipes(
        ingredients: const ['Eggs', 'Spinach', 'Onion', 'Garlic'],
        diets: const [],
        allergies: const [],
      );
      expect(matches, isNotEmpty);
      for (final match in matches) {
        expect(match.isRelevant, isTrue, reason: '${match.recipe.id} leaked');
      }
      for (var i = 1; i < matches.length; i++) {
        expect(
          compareSuggestions(matches[i - 1], matches[i]),
          lessThanOrEqualTo(0),
          reason: 'results must be in compareSuggestions order',
        );
      }
    });

    test('ingredients that match nothing yield no suggestions', () async {
      final matches = await service.suggestRecipes(
        ingredients: const ['Sofa', 'Television', 'Laptop'],
        diets: const [],
        allergies: const [],
      );
      expect(matches, isEmpty);
    });

    test('a recipe containing an allergen is never suggested', () async {
      final ingredients = const [
        'Eggs',
        'Tomato',
        'Onion',
        'Garlic',
        'Pasta',
        'Rice',
        'Pepper',
      ];
      final withoutAllergy = await service.suggestRecipes(
        ingredients: ingredients,
        diets: const [],
        allergies: const [],
      );
      final withAllergy = await service.suggestRecipes(
        ingredients: ingredients,
        diets: const [],
        allergies: const ['egg'],
      );

      expect(
        withoutAllergy.any(
          (m) => m.recipe.ingredients.any(
            (i) => i.name.toLowerCase().contains('egg'),
          ),
        ),
        isTrue,
        reason: 'control: egg recipes should be matchable without an allergy',
      );
      for (final match in withAllergy) {
        final hasEgg = match.recipe.ingredients.any(
          (i) => i.name.toLowerCase().contains('egg'),
        );
        expect(
          hasEgg,
          isFalse,
          reason: '${match.recipe.title} should not be suggested',
        );
      }
    });

    test(
      'Nigerian staples surface Nigerian dishes, ranked the same way',
      () async {
        final matches = await service.suggestNigerian(
          ingredients: const ['Yam', 'Palm oil', 'Pepper', 'Onion', 'Tomatoes'],
        );
        expect(matches, isNotEmpty);
        for (final match in matches) {
          expect(match.recipe.isNigerian, isTrue);
        }
        for (var i = 1; i < matches.length; i++) {
          expect(
            compareSuggestions(matches[i - 1], matches[i]),
            lessThanOrEqualTo(0),
          );
        }
      },
    );
  });

  group('scan results UI', () {
    Future<void> pumpScanRecipes(
      WidgetTester tester,
      ScanSuggestion suggestion,
    ) async {
      final router = GoRouter(
        initialLocation: '/recipes?source=scan',
        routes: [
          GoRoute(
            path: '/recipes',
            builder: (_, _) => const RecipesScreen(source: 'scan'),
          ),
          GoRoute(
            path: '/scan',
            builder: (_, _) => const Scaffold(body: Text('SCAN')),
          ),
          GoRoute(
            path: '/scan/review',
            builder: (_, _) => const Scaffold(body: Text('REVIEW')),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            scanSuggestionsProvider.overrideWith((ref) async => suggestion),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('empty results show guidance and both next steps', (
      tester,
    ) async {
      await pumpScanRecipes(
        tester,
        const ScanSuggestion(matches: [], ingredientCount: 4),
      );

      expect(find.text('No suitable meals found'), findsOneWidget);
      expect(
        find.textContaining(
          'No suitable meals found using the detected ingredients.',
        ),
        findsOneWidget,
      );
      expect(find.text('Scan More Ingredients'), findsOneWidget);
      expect(find.text('Add Ingredients Manually'), findsOneWidget);

      await tester.tap(find.text('Scan More Ingredients'));
      await tester.pumpAndSettle();
      expect(find.text('SCAN'), findsOneWidget);
    });

    testWidgets('a match shows its missing ingredients', (tester) async {
      final match = _match(
        recipe: _recipe(
          id: 'omelette',
          minutes: 8,
          ingredients: const ['Eggs', 'Butter', 'Salt'],
        ),
        matched: const ['Eggs'],
        missing: const ['Butter', 'Salt'],
      );
      await pumpScanRecipes(
        tester,
        ScanSuggestion(matches: [match], ingredientCount: 1),
      );

      expect(find.textContaining('Missing: Butter, Salt'), findsOneWidget);
      expect(find.textContaining('Best match first'), findsOneWidget);
    });
  });
}
