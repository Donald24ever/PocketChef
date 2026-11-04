import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  Future<ProviderContainer> boot(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    SharedPreferences.setMockInitialValues({'onboarded': true, 'authed': true});
    await tester.pumpWidget(
      ProviderScope(overrides: overrides, child: const PocketChefApp()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/camera'),
      (call) async => <Object?>[],
    );

    await tester.tap(find.byIcon(Icons.camera_alt_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    return ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
  }

  Future<void> runScene(
    WidgetTester tester,
    ProviderContainer container,
    int seed,
  ) async {
    unawaited(
      container
          .read(scanProvider.notifier)
          .addAndAnalyze(ScanImage(seed: seed)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('a non-food scan offers guidance and a fresh scan', (tester) async {
    final container = await boot(tester);
    await runScene(tester, container, 5);

    expect(container.read(scanProvider).issue, ScanIssue.noFoodIngredients);
    expect(find.text('No cooking ingredients detected'), findsOneWidget);
    expect(find.textContaining('fridge'), findsOneWidget);
    expect(find.text('Scan again'), findsOneWidget);

    await tester.tap(find.text('Scan again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(container.read(scanProvider).phase, ScanPhase.idle);
    expect(find.text('No cooking ingredients detected'), findsNothing);
  });

  testWidgets('a blurry scan reports low image quality', (tester) async {
    final container = await boot(tester);
    await runScene(tester, container, 8);

    expect(container.read(scanProvider).issue, ScanIssue.lowImageQuality);
    expect(find.text('Image quality is too low'), findsOneWidget);
    expect(find.text('Scan again'), findsOneWidget);
  });

  testWidgets('the success message only appears once ingredients are found', (
    tester,
  ) async {
    final container = await boot(tester);

    await tester.tap(find.text('Run a demo scan'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));

    // Still analysing — the scanner must not claim success yet.
    expect(container.read(scanProvider).phase, ScanPhase.analyzing);
    expect(find.text('Ingredients found.'), findsNothing);

    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();

    expect(container.read(scanProvider).detected, isNotEmpty);
    expect(find.text('Ingredients found.'), findsOneWidget);

    // The confirmation is a short beat — let it hand off to the review screen.
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('We found these ingredients'), findsOneWidget);
  });

  testWidgets('a real photo with no backend offers a truthful fallback', (
    tester,
  ) async {
    final container = await boot(tester);
    unawaited(
      container.read(scanProvider.notifier).addAndAnalyze(
        ScanImage(bytes: Uint8List.fromList(const [1, 2, 3, 4]), seed: 42),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(container.read(scanProvider).issue, ScanIssue.detectionUnavailable);
    expect(container.read(scanProvider).detected, isEmpty);
    expect(find.text('Live scanning is not available'), findsOneWidget);
    expect(find.text('Add ingredients manually'), findsOneWidget);

    await tester.tap(find.text('Add ingredients manually'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Live scanning is not available'), findsNothing);
  });

  testWidgets('a connectivity failure offers an honest retry', (tester) async {
    final container = await boot(tester);
    container
        .read(scanProvider.notifier)
        .failScan(ScanIssue.networkUnavailable);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('No internet connection detected'), findsOneWidget);
    expect(find.text('Retry Scan'), findsOneWidget);
  });

  testWidgets('an unprocessable photo offers a fresh scan', (tester) async {
    final container = await boot(tester);
    container.read(scanProvider.notifier).failScan(ScanIssue.photoInvalid);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('This photo could not be processed'), findsOneWidget);
    await tester.tap(find.text('Scan again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(scanProvider).phase, ScanPhase.idle);
  });

  testWidgets('a camera failure offers a fresh scan', (tester) async {
    final container = await boot(tester);
    container.read(scanProvider.notifier).failScan(ScanIssue.cameraUnavailable);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('The camera could not take the photo'), findsOneWidget);
    await tester.tap(find.text('Scan again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(scanProvider).phase, ScanPhase.idle);
  });

  testWidgets('a service outage is retried, not blamed on the network', (
    tester,
  ) async {
    final container = await boot(tester);
    container.read(scanProvider.notifier).failScan(ScanIssue.apiUnavailable);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.text('Ingredient detection is temporarily unavailable'),
      findsOneWidget,
    );
    expect(find.text('Retry Scan'), findsOneWidget);
    expect(find.textContaining('internet'), findsNothing);
  });

  testWidgets('rate limiting offers a moment to breathe and retry', (
    tester,
  ) async {
    final container = await boot(tester);
    container.read(scanProvider.notifier).failScan(ScanIssue.rateLimited);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Ingredient detection is busy right now'), findsOneWidget);
    expect(find.text('Retry Scan'), findsOneWidget);
  });

  testWidgets('an unconfigured build routes to manual entry', (tester) async {
    final container = await boot(tester);
    container.read(scanProvider.notifier).failScan(
      ScanIssue.authenticationFailed,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Ingredient detection is not set up'), findsOneWidget);
    await tester.tap(find.text('Add ingredients manually'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Ingredient detection is not set up'), findsNothing);
  });
}