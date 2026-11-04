import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/features/scan/widgets/detection_overlay.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> boot(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'onboarded': true, 'authed': true});
    await tester.pumpWidget(const ProviderScope(child: PocketChefApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byIcon(Icons.camera_alt_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    return ProviderScope.containerOf(
      tester.element(find.byType(Scaffold).first),
    );
  }

  testWidgets('demo fridge scan walks to recipes with the visible ingredients',
      (tester) async {
    final container = await boot(tester);

    expect(find.text('Run a demo scan'), findsOneWidget);
    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2600));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('We found these ingredients'), findsOneWidget);
    for (final name in const [
      'Cherry tomatoes',
      'Bell peppers',
      'Butter',
      'Spinach',
    ]) {
      expect(find.text(name), findsOneWidget);
    }

    await tester.ensureVisible(find.text('Find recipes'));
    await tester.pump();
    await tester.tap(find.text('Find recipes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2200));
    await tester.pump(const Duration(milliseconds: 600));

    final pantry = container.read(pantryProvider);
    expect(
      pantry.map((p) => p.name),
      containsAll(const ['Cherry tomatoes', 'Bell peppers', 'Butter', 'Spinach']),
    );
  });

  testWidgets('a non-food scan shows the recovery card and writes no pantry',
      (tester) async {
    final container = await boot(tester);

    unawaited(
      container.read(scanProvider.notifier).addAndAnalyze(const ScanImage(seed: 5)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(container.read(scanProvider).issue, ScanIssue.noFoodIngredients);
    expect(find.text('No cooking ingredients detected'), findsOneWidget);
    expect(find.text('Scan again'), findsOneWidget);
    expect(container.read(pantryProvider), isEmpty);

    await tester.tap(find.text('Scan again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('No cooking ingredients detected'), findsNothing);
  });

  testWidgets('a food scan draws a bounding box per ingredient and can remove one',
      (tester) async {
    final container = await boot(tester);

    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2600));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('We found these ingredients'), findsOneWidget);
    expect(find.byType(DetectedBoxOverlay), findsOneWidget);
    expect(find.textContaining('Cherry tomatoes ('), findsOneWidget);

    await tester.ensureVisible(find.textContaining('Cherry tomatoes ('));
    await tester.pump();
    await tester.tap(find.textContaining('Cherry tomatoes ('));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Keep'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);

    await tester.ensureVisible(find.text('Remove'));
    await tester.pump();
    await tester.tap(find.text('Remove'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('Cherry tomatoes ('), findsNothing);
    expect(
      container.read(scanProvider).detected
          .map((d) => d.name)
          .contains('Cherry tomatoes'),
      isFalse,
    );
  });
}
