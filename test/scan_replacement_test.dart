import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';
import 'package:pocketchef_ai/core/widgets/chips.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  Future<void> boot(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'onboarded': true, 'authed': true});
    await tester.pumpWidget(ProviderScope(child: PocketChefApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  void mockCamera(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/camera'),
      (call) async => <Object?>[],
    );
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

  Set<String> pantryNames(ProviderContainer container) =>
      container.read(pantryProvider).map((e) => e.name).toSet();

  /// Home → scanner → run a demo scan → ingredient review.
  Future<void> runDemoScan(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.camera_alt_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('We found these ingredients'), findsOneWidget);
  }

  /// Review → Find recipes → recipe suggestions.
  Future<void> findRecipes(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Find recipes'));
    await tester.pump();
    await tester.tap(find.text('Find recipes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('freshStart wipes scanned state, pantry and checklists',
      (tester) async {
    await boot(tester);
    final c = containerOf(tester);

    c.read(pantryProvider.notifier).addFromDetected(const [
      DetectedIngredient(name: 'Onions', confidence: 0.98, sourceSeed: 1),
      DetectedIngredient(name: 'Pepper', confidence: 0.97, sourceSeed: 2),
    ]);
    c.read(recentScanProvider.notifier).announce(const ['Onions']);
    c.read(ingredientChecklistProvider.notifier).seed('r1', const ['Onions']);
    c.read(scanProvider.notifier).addManual('Carrots');

    expect(c.read(pantryProvider).length, 2);
    expect(c.read(recentScanProvider), isNotNull);

    c.read(scanProvider.notifier).freshStart();

    expect(c.read(scanProvider).detected, isEmpty);
    expect(c.read(pantryProvider), isEmpty);
    expect(c.read(recentScanProvider), isNull);
    expect(c.read(ingredientChecklistProvider), isEmpty);
  });

  testWidgets('a new scan fully replaces the previous scan ingredients',
      (tester) async {
    await boot(tester);
    mockCamera(tester);
    final c = containerOf(tester);

    await runDemoScan(tester);
    await findRecipes(tester);

    expect(
      pantryNames(c),
      {'Cherry tomatoes', 'Bell peppers', 'Butter', 'Spinach'},
    );

    // Back home: the first scan owns the pantry.
    await tester.tap(find.text('Home').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('FROM YOUR SCANS'), findsOneWidget);
    expect(find.text('Butter'), findsOneWidget);

    // A brand-new scan clears everything derived from the previous one.
    await tester.tap(find.byIcon(Icons.camera_alt_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(pantryNames(c), isEmpty);

    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('We found these ingredients'), findsOneWidget);

    // Simulate a differently-shaped second scan: drop one ingredient.
    final butterChip = find.ancestor(
      of: find.text('Butter'),
      matching: find.byType(IngredientChip),
    );
    await tester.ensureVisible(butterChip);
    await tester.pump();
    await tester.tap(
      find.descendant(of: butterChip, matching: find.byIcon(Icons.close)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Butter'), findsNothing);

    await findRecipes(tester);

    // The second scan replaces the first: no old ingredient comes back.
    expect(
      pantryNames(c),
      {'Cherry tomatoes', 'Bell peppers', 'Spinach'},
    );
  });

  testWidgets('old scan never reappears on the homepage after a new scan starts',
      (tester) async {
    await boot(tester);
    mockCamera(tester);
    final c = containerOf(tester);

    await runDemoScan(tester);
    await findRecipes(tester);

    await tester.tap(find.text('Home').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Butter'), findsOneWidget);

    // Starting the scan is enough to retire the old results.
    await tester.tap(find.byIcon(Icons.camera_alt_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(pantryNames(c), isEmpty);

    // Leave without scanning.
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('FROM YOUR SCANS'), findsNothing);
    expect(find.text('Butter'), findsNothing);
    expect(find.textContaining('Nothing scanned yet'), findsOneWidget);
  });

  testWidgets('scan history is stored per user and visible from Profile',
      (tester) async {
    await boot(tester);
    mockCamera(tester);
    final c = containerOf(tester);

    expect(c.read(scanHistoryProvider), isEmpty);

    await runDemoScan(tester);
    expect(c.read(scanHistoryProvider).length, 1);

    await tester.ensureVisible(find.text('Start a new scan'));
    await tester.pump();
    await tester.tap(find.text('Start a new scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    expect(c.read(scanHistoryProvider).length, 2);

    // Leave the review screen, then open Profile from the bottom bar.
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Profile').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.dragUntilVisible(
      find.text('Scan history'),
      find.byType(ListView),
      const Offset(0, -240),
    );
    await tester.pump();
    await tester.tap(find.text('Scan history'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Old scans live here — never on the homepage.
    expect(
      find.text('Everything you scanned, newest first. '
          'New scans never bring old results to your home.'),
      findsOneWidget,
    );
    expect(find.text('Cherry tomatoes'), findsWidgets);
    expect(c.read(scanHistoryProvider).length, 2);
  });
}