import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  test('pantry items start ticked but unticking makes them unavailable', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(ingredientChecklistProvider.notifier);

    notifier.seed('r1', const ['eggs', 'butter']);
    expect(availableIngredients(notifier.checkedFor('r1')), {'eggs', 'butter'});

    notifier.toggle('r1', 'eggs');
    expect(availableIngredients(notifier.checkedFor('r1')), {'butter'});

    notifier.toggle('r1', 'eggs');
    expect(availableIngredients(notifier.checkedFor('r1')), {'eggs', 'butter'});
  });

  test('newly scanned pantry items are seeded without overriding unticks', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(ingredientChecklistProvider.notifier);

    notifier.seed('r1', const ['eggs']);
    notifier.toggle('r1', 'eggs');
    notifier.seed('r1', const ['eggs', 'milk']);

    expect(availableIngredients(notifier.checkedFor('r1')), {'milk'});
  });

  test('clearing a recipe forgets its deliberate unticks', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(ingredientChecklistProvider.notifier);

    notifier.seed('r1', const ['eggs']);
    notifier.toggle('r1', 'eggs');
    notifier.clear('r1');
    notifier.seed('r1', const ['eggs']);

    expect(availableIngredients(notifier.checkedFor('r1')), {'eggs'});
  });
}
