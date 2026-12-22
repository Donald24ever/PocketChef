import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pocketchef_ai/data/models/recipe.dart';
import 'package:pocketchef_ai/features/recipes/dinner_in_20_screen.dart';
import 'package:pocketchef_ai/state/quick_meals_provider.dart';

Recipe fake({
  required String id,
  required String title,
  required int minutes,
  List<String> ingredients = const ['Rice'],
  List<DietTag> diets = const [],
  double rating = 4.5,
}) {
  return Recipe(
    id: id,
    title: title,
    blurb: '$title blurb',
    artSeed: id,
    imageUrl: '',
    cuisine: 'Test',
    minutes: minutes,
    calories: 400,
    servings: 2,
    difficulty: Difficulty.easy,
    rating: rating,
    ratingCount: 100,
    meals: const [MealType.dinner],
    diets: diets,
    ingredients: [
      for (final name in ingredients)
        RecipeIngredient(name: name, aisle: Aisles.pantry),
    ],
    steps: const [RecipeStep(text: 'Cook', minutes: 5)],
    chefNote: '',
  );
}

void main() {
  group('rankDinnerIn20', () {
    test('only meals ready within 20 minutes are returned', () {
      final pool = [
        fake(id: 'a', title: 'Fast', minutes: 8),
        fake(id: 'bsc', title: 'Boundary', minutes: 20),
        fake(id: 'c', title: 'Slow', minutes: 25),
        fake(id: 'd', title: 'Slower', minutes: 45),
      ];
      final result = rankDinnerIn20(recipes: pool);
      expect(result.map((m) => m.recipe.id), isNot(contains('c')));
      expect(result.map((m) => m.recipe.id), isNot(contains('d')));
      expect(
        result.every((m) => m.recipe.totalMinutes <= kDinnerIn20MaxMinutes),
        isTrue,
      );
    });

    test('fastest meals come first when nothing is available', () {
      final pool = [
        fake(id: 'twenty', title: 'Twenty', minutes: 20),
        fake(id: 'twelve', title: 'Twelve', minutes: 12),
        fake(id: 'eight', title: 'Eight', minutes: 8),
        fake(id: 'fifteen', title: 'Fifteen', minutes: 15),
      ];
      final result = rankDinnerIn20(recipes: pool);
      final times = result.map((m) => m.recipe.totalMinutes).toList();
      expect(times, [8, 12, 15, 20]);
    });

    test('meals made from available ingredients are ranked first', () {
      final pool = [
        fake(
          id: 'egg-toast',
          title: 'Egg Toast',
          minutes: 12,
          ingredients: const ['Eggs', 'Bread'],
        ),
        fake(
          id: 'tomato-pasta',
          title: 'Tomato Pasta',
          minutes: 10,
          ingredients: const ['Pasta', 'Tomatoes'],
        ),
        fake(
          id: 'shrimp-rice',
          title: 'Shrimp Rice',
          minutes: 15,
          ingredients: const ['Prawns', 'Rice'],
        ),
      ];
      final result = rankDinnerIn20(
        recipes: pool,
        available: const {'eggs', 'bread'},
      );
      expect(result.first.recipe.id, 'egg-toast');
      expect(result.first.missingCount, 0);
      expect(result.first.matched, isNotEmpty);
      expect(result.map((m) => m.recipe.id), [
        'egg-toast',
        'tomato-pasta',
        'shrimp-rice',
      ]);
    });

    test('diets and allergies are filtered out', () {
      final pool = [
        fake(
          id: 'meaty',
          title: 'Meaty',
          minutes: 10,
          ingredients: const ['Beef'],
        ),
        fake(
          id: 'nutty',
          title: 'Nutty',
          minutes: 10,
          diets: const [DietTag.vegetarian],
          ingredients: const ['Peanut butter', 'Banana'],
        ),
        fake(
          id: 'safe',
          title: 'Safe',
          minutes: 15,
          diets: const [DietTag.vegetarian],
          ingredients: const ['Zucchini'],
        ),
      ];
      final result = rankDinnerIn20(
        recipes: pool,
        diets: const [DietTag.vegetarian],
        allergies: const ['peanut'],
      );
      expect(result.map((m) => m.recipe.id), ['safe']);
    });

    test('duplicate ids and titles are dropped', () {
      final pool = [
        fake(id: 'dup', title: 'Same Dish', minutes: 10),
        fake(id: 'dup', title: 'Same Dish Clone', minutes: 12),
        fake(id: 'other', title: 'Same Dish', minutes: 14),
        fake(id: 'real', title: 'Real Meal', minutes: 16),
      ];
      final result = rankDinnerIn20(recipes: pool);
      expect(result.map((m) => m.recipe.id), ['dup', 'real']);
    });

    test('saved meals only break time ties, never overtake faster meals', () {
      final pool = [
        fake(id: 'fast', title: 'Fastest', minutes: 8),
        fake(id: 'saved-slow', title: 'Saved Tie', minutes: 12, rating: 3.5),
        fake(id: 'unsaved-tie', title: 'Unsaved Tie', minutes: 12, rating: 4.9),
        fake(id: 'later', title: 'Later', minutes: 16),
      ];
      final result = rankDinnerIn20(
        recipes: pool,
        favoriteIds: const {'saved-slow'},
      );
      final times = result.map((m) => m.recipe.totalMinutes).toList();
      expect(times, [8, 12, 12, 16]);
      expect(result[1].recipe.id, 'saved-slow');
    });
  });

  group('DinnerIn20Screen', () {
    Future<void> pumpRouted(
      WidgetTester tester, {
      required List<QuickMeal> meals,
    }) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const DinnerIn20Screen()),
          GoRoute(
            path: '/recipes',
            builder: (_, _) => const Scaffold(body: Text('RECIPES')),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dinnerIn20Provider.overrideWithValue(meals)],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows the empty state with a view-all action', (tester) async {
      await pumpRouted(tester, meals: const []);

      expect(find.text('Dinner in 20'), findsOneWidget);
      expect(
        find.text(
          'No meals under 20 minutes were found with your current preferences.',
        ),
        findsOneWidget,
      );
      expect(find.text('View All Recipes'), findsOneWidget);

      await tester.tap(find.text('View All Recipes'));
      await tester.pumpAndSettle();
      expect(find.text('RECIPES'), findsOneWidget);
    });

    testWidgets('renders time, difficulty and servings for each meal', (
      tester,
    ) async {
      final meal = QuickMeal(
        recipe: fake(
          id: 'omelette',
          title: 'Classic French Omelette',
          minutes: 8,
          ingredients: const ['Eggs', 'Butter'],
        ),
        matched: const ['Eggs'],
        missing: const ['Butter'],
      );
      await pumpRouted(tester, meals: [meal]);

      expect(find.text('Dinner in 20'), findsOneWidget);
      expect(find.text('Classic French Omelette'), findsOneWidget);
      expect(find.text('8 min'), findsOneWidget);
      expect(find.text('Serves 2'), findsOneWidget);
      expect(find.text('Easy'), findsOneWidget);
      expect(find.text('FASTEST'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the FASTEST badge never marks a slower meal', (tester) async {
      final slowFirst = QuickMeal(
        recipe: fake(
          id: 'pantry-only',
          title: 'Pantry Omelette',
          minutes: 16,
          ingredients: const ['Eggs', 'Butter'],
        ),
        matched: const ['Eggs', 'Butter'],
        missing: const [],
      );
      final quickest = QuickMeal(
        recipe: fake(
          id: 'quickest',
          title: 'Five Minute Toast',
          minutes: 5,
          ingredients: const ['Bread'],
        ),
        matched: const [],
        missing: const ['Bread'],
      );
      await pumpRouted(tester, meals: [slowFirst, quickest]);

      expect(find.text('FASTEST'), findsOneWidget);
      // The badge sits on the 5-minute row, not on the 16-minute row above it.
      expect(
        tester.getCenter(find.text('FASTEST')).dy,
        greaterThan(tester.getCenter(find.text('Pantry Omelette')).dy),
      );
    });
  });
}
