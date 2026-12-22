import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/theme_extensions.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/route_guard.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/recipe_image.dart';
import '../../core/widgets/state_views.dart';
import '../../state/quick_meals_provider.dart';
import 'widgets/recipe_widgets.dart';

/// "Dinner in 20" — only meals ready within the 20-minute window, fastest
/// first, ranked by what the shopper already has in the pantry and their most
/// recent scan.
class DinnerIn20Screen extends ConsumerWidget {
  const DinnerIn20Screen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final meals = ref.watch(dinnerIn20Provider);
    // When pantry items are available the list is ranked by fewest missing
    // first, so index 0 is not necessarily the fastest meal. Only badge the
    // earliest row that actually holds the minimum time.
    var fastestIndex = -1;
    for (var i = 0; i < meals.length; i++) {
      if (fastestIndex < 0 ||
          meals[i].recipe.totalMinutes <
              meals[fastestIndex].recipe.totalMinutes) {
        fastestIndex = i;
      }
    }

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: [
            SliverAppBar(
              pinned: true,
              backgroundColor: c.background,
              surfaceTintColor: Colors.transparent,
              foregroundColor: c.ink,
              elevation: 0,
              scrolledUnderElevation: 0,
              title: Text('Dinner in 20', style: context.serif(26)),
              actions: [
                RoundIconButton(
                  icon: Icons.search_rounded,
                  onTap: () {
                    Haptics.light();
                    context.push('/search');
                  },
                  tooltip: 'Search recipes',
                ),
                const SizedBox(width: 12),
              ],
            ),
            if (meals.isEmpty)
              SliverToBoxAdapter(
                child: EmptyStateView(
                  icon: Icons.timer_off_outlined,
                  title: 'No 20-minute meals',
                  message: 'No meals under 20 minutes were found with your current preferences.',
                  actionLabel: 'View All Recipes',
                  onAction: () {
                    Haptics.light();
                    context.go('/recipes');
                  },
                ),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    context.hPad,
                    10,
                    context.hPad,
                    4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${meals.length} '
                        '${meals.length == 1 ? 'meal' : 'meals'} ready in up to 20 minutes',
                        style: context.serif(23, height: 1.2),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.speed_rounded,
                            size: 15,
                            color: c.inkTertiary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Meals you can make right now on top, then the '
                              'quickest prep and cook times.',
                              style: context.ui(
                                13,
                                height: 1.4,
                                color: c.inkSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              SliverList.separated(
                itemCount: meals.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) => _QuickMealRow(
                  meal: meals[index],
                  highlightFastest: index == fastestIndex,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ],
        ),
      ),
    );
  }
}

class _QuickMealRow extends StatelessWidget {
  const _QuickMealRow({required this.meal, this.highlightFastest = false});

  final QuickMeal meal;
  final bool highlightFastest;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final recipe = meal.recipe;
    final subtitle = meal.matched.isEmpty
        ? recipe.blurb
        : 'You have ${meal.matched.length} of ${recipe.ingredients.length} '
              '${recipe.ingredients.length == 1 ? 'ingredient' : 'ingredients'}';
    return PressScale(
      onTap: () {
        Haptics.light();
        RouteGuard.push(context, '/recipe/${recipe.id}');
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 104,
              height: 104,
              child: RecipeImage(
                imageUrl: recipe.imageUrl,
                borderRadius: 20,
                artSeed: recipe.artSeed,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (highlightFastest)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        'FASTEST',
                        style: context.ui(
                          10.5,
                          weight: FontWeight.w800,
                          color: c.olive,
                          letterSpacing: 1.3,
                        ),
                      ),
                    ),
                  Text(
                    recipe.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.ui(
                      16.5,
                      weight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.ui(13.5, color: c.inkSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _metaPill(
                        context,
                        icon: Icons.schedule_rounded,
                        label: '${recipe.totalMinutes} min',
                      ),
                      DifficultyBadge(difficulty: recipe.difficulty),
                      _metaPill(
                        context,
                        icon: Icons.people_outline_rounded,
                        label: 'Serves ${recipe.servings}',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            BookmarkButton(recipeId: recipe.id),
          ],
        ),
      ),
    );
  }

  Widget _metaPill(
    BuildContext context, {
    required IconData icon,
    required String label,
  }) {
    final c = context.c;
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: c.inkTertiary),
          const SizedBox(width: 4),
          Text(
            label,
            style: context.ui(
              11.5,
              weight: FontWeight.w600,
              color: c.inkSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
