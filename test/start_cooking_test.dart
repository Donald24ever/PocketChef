import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';
import 'package:pocketchef_ai/features/recipes/widgets/checkable_ingredient_tile.dart';
import 'package:pocketchef_ai/features/recipes/widgets/recipe_widgets.dart';

void main() {
  Future<void> boot(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'onboarded': true, 'authed': true});
    await tester.pumpWidget(const ProviderScope(child: PocketChefApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openFirstRecipe(WidgetTester tester) async {
    await tester.tap(find.text('Recipes').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byType(RecipeRow).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// The onstage ingredient checklist labels for the open recipe, in display
  /// order, taken straight from the detail page so the test never depends on
  /// catalog order.
  List<String> ingredientLabels(WidgetTester tester) => tester
      .widgetList<CheckableIngredientTile>(find.byType(CheckableIngredientTile))
      .map((tile) => tile.label)
      .toList(growable: false);

  Future<void> tickLabel(WidgetTester tester, String label) async {
    final tile = find.widgetWithText(CheckableIngredientTile, label);
    await tester.ensureVisible(tile);
    await tester.pump();
    await tester.tap(tile);
    // One frame rebuilds the tile (starting the animation), then the clock
    // advances it to completion — otherwise the tween would sit at 0.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
  }

  testWidgets(
      'Start Cooking lists ONLY unchecked ingredients when some are ticked',
      (tester) async {
    await boot(tester);
    await openFirstRecipe(tester);

    final labels = ingredientLabels(tester);
    expect(labels, isNotEmpty);

    final ticked = labels.sublist(0, labels.length - 1);
    final expectedMissing = labels.last;

    for (final label in ticked) {
      await tickLabel(tester, label);
    }
    expect(tester.takeException(), isNull);

    await tester.tap(find.textContaining('Start Cooking'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.textContaining(expectedMissing)),
      findsOneWidget,
      reason: 'the unchecked ingredient must be listed as missing',
    );
    for (final label in ticked) {
      expect(
        find.descendant(of: dialog, matching: find.textContaining(label)),
        findsNothing,
        reason: '$label was ticked and must not be reported as missing',
      );
    }

    // Enter cooking mode and verify the active checklist shows ONLY the
    // still-missing ingredient — completed ones have been removed.
    await tester.tap(find.text('Cook anyway'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      find.widgetWithText(CheckableIngredientTile, expectedMissing),
      findsOneWidget,
      reason: 'the missing ingredient stays on the cooking checklist',
    );
    for (final label in ticked) {
      expect(
        find.widgetWithText(CheckableIngredientTile, label),
        findsNothing,
        reason: 'ticked ingredients are removed from the active checklist',
      );
    }

    // Gathered the last one -> it slides away and the panel celebrates.
    final lastTile = find.widgetWithText(CheckableIngredientTile, expectedMissing);
    await tester.ensureVisible(lastTile);
    await tester.pump();
    await tester.tap(lastTile);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(
      find.text('Ready to Cook!'),
      findsOneWidget,
      reason: 'the final tick completes the checklist',
    );
  });

  testWidgets(
      'Start Cooking skips the dialog and enters cooking mode when every '
      'ingredient is ticked', (tester) async {
    await boot(tester);
    await openFirstRecipe(tester);

    final labels = ingredientLabels(tester);
    expect(labels, isNotEmpty);

    for (final label in labels) {
      await tickLabel(tester, label);
    }
    expect(tester.takeException(), isNull);

    await tester.tap(find.textContaining('Start Cooking'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.text('Ready to Cook!'),
      findsOneWidget,
      reason: 'all ingredients ticked ⇒ straight into cooking mode',
    );
    expect(
      find.byType(CheckableIngredientTile),
      findsNothing,
      reason: 'no checklist rows remain — every ingredient is gathered',
    );
  });

  testWidgets('strikethrough line ends at the last character of the text',
      (tester) async {
    await boot(tester);
    await openFirstRecipe(tester);

    final labels = ingredientLabels(tester);
    expect(labels, isNotEmpty);

    // Shortest label: the line must stop exactly at its rendered width, well
    // before the empty space to the right edge of the row.
    final shortest = labels.reduce(
      (a, b) => a.length <= b.length ? a : b,
    );
    final tile = find.widgetWithText(CheckableIngredientTile, shortest);
    await tester.ensureVisible(tile);
    await tester.pump();
    final tileRect = tester.getRect(tile);

    await tickLabel(tester, shortest);

    final strike = find.byKey(ValueKey('strike-line-$shortest'));
    expect(strike, findsOneWidget);
    final strikeRect = tester.getRect(strike);

    // The strike is a real, drawn line…
    expect(strikeRect.width, greaterThan(0));
    // …that never runs past the end of the rendered text…
    expect(strikeRect.right, lessThanOrEqualTo(tileRect.right));
    // …and clearly does not stretch across the empty row space (the old bug).
    expect(strikeRect.width, lessThan(tileRect.width * 0.65));

    // Tight check: the line ends exactly at the rendered label's width.
    final labelText = find.descendant(
      of: tile,
      matching: find.text(shortest),
    );
    expect(labelText, findsOneWidget);
    final labelRect = tester.getRect(labelText);
    expect(
      (strikeRect.width - labelRect.width).abs(),
      lessThan(2.0),
      reason: 'strike must match the rendered text width',
    );
  });
}