import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/data/services/ai_service.dart';
import 'package:pocketchef_ai/data/services/gemini_service.dart';
import 'package:pocketchef_ai/features/scan/widgets/detection_overlay.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Gemini box parsing', () {
    test('reads a normalised box as ymin, xmin, ymax, xmax', () {
      final detections = GeminiService().parseDetections(
        '{"ingredients":[{"name":"Tomato","confidence":0.97,'
        '"box":[0.1,0.2,0.5,0.6]}]}',
      );

      expect(detections.single.name, 'tomato');
      expect(detections.single.confidence, 0.97);
      expect(
        detections.single.box,
        NormalizedBox.fromLtrb(0.2, 0.1, 0.6, 0.5),
      );
    });

    test('scales 0-1000 integer boxes down to fractions', () {
      final detections = GeminiService().parseDetections(
        '{"ingredients":[{"name":"eggs","confidence":0.9,'
        '"box":[100,200,500,600]}]}',
      );

      expect(
        detections.single.box,
        NormalizedBox.fromLtrb(0.2, 0.1, 0.6, 0.5),
      );
    });

    test('tolerates a missing or malformed box', () {
      final detections = GeminiService().parseDetections(
        '{"ingredients":['
        '{"name":"milk","confidence":0.9},'
        '{"name":"onion","confidence":0.9,"box":[0.1,0.2]},'
        '{"name":"rice","confidence":0.9,"box":["a","b","c","d"]}'
        ']}',
      );

      expect(detections.map((d) => d.name), ['milk', 'onion', 'rice']);
      expect(detections.every((d) => d.box == null), isTrue);
    });

    test('a malformed confidence is rejected, never throws', () {
      // The model occasionally sends the box array where the score belongs.
      final detections = GeminiService().parseDetections(
        '{"ingredients":['
        '{"name":"egg","confidence":[335,810,405,880]},'
        '{"name":"onion","confidence":0.9}'
        ']}',
      );

      expect(detections.map((d) => d.name), ['egg', 'onion']);
      expect(detections.first.confidence, 0);
      expect(detections.last.confidence, 0.9);
    });

    test('returns nothing for an empty or broken reply', () {
      final service = GeminiService();
      expect(service.parseDetections(''), isEmpty);
      expect(service.parseDetections('not json'), isEmpty);
      expect(service.parseDetections('{"ingredients":[]}'), isEmpty);
    });
  });

  group('demo bounding boxes', () {
    final service = DemoAiService();

    test('every detected ingredient has a valid, non-overlapping box', () async {
      final result = await service.detectIngredients([
        const ScanImage(seed: 42),
      ]);

      expect(result.ingredients, isNotEmpty);
      final boxes = <NormalizedBox>[];
      for (final item in result.ingredients) {
        expect(item.box, isNotNull, reason: '${item.name} needs a box');
        expect(item.box!.isValid, isTrue);
        boxes.add(item.box!);
      }

      for (var i = 0; i < boxes.length; i++) {
        for (var j = i + 1; j < boxes.length; j++) {
          final a = boxes[i];
          final b = boxes[j];
          final overlapX = a.left < b.right && b.left < a.right;
          final overlapY = a.top < b.bottom && b.top < a.bottom;
          expect(
            overlapX && overlapY,
            isFalse,
            reason: 'boxes $i and $j must not overlap',
          );
        }
      }
    });

    test('a non-food scene produces no boxes at all', () async {
      final result = await service.detectIngredients([
        const ScanImage(seed: 5),
      ]);
      expect(result.ingredients, isEmpty);
    });
  });

  group('bounding-box review flow', () {
    Future<void> boot(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'onboarded': true, 'authed': true});
      await tester.pumpWidget(const ProviderScope(child: PocketChefApp()));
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
    }

    Future<void> demoScan(WidgetTester tester) async {
      await tester.tap(find.text('Run a demo scan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2400));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump(const Duration(milliseconds: 500));
    }

    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

    testWidgets('a food scan draws labelled boxes and can remove one',
        (tester) async {
      await boot(tester);
      await demoScan(tester);
      final container = containerOf(tester);

      expect(find.text('We found these ingredients'), findsOneWidget);
      expect(find.byType(DetectedBoxOverlay), findsOneWidget);
      expect(find.textContaining('Cherry tomatoes ('), findsOneWidget);
      expect(find.textContaining('(94%)'), findsWidgets);

      // Tap the box to open the Keep/Remove card.
      await tester.ensureVisible(find.textContaining('Cherry tomatoes ('));
      await tester.pump();
      await tester.tap(find.textContaining('Cherry tomatoes ('));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Keep'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);

      await tester.ensureVisible(find.text('Remove'));
      await tester.pump();
      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Gone from the list, the boxes and the underlying session.
      expect(find.text('Cherry tomatoes'), findsNothing);
      expect(find.textContaining('Cherry tomatoes ('), findsNothing);
      expect(
        container.read(scanProvider).detected
            .map((d) => d.name)
            .contains('Cherry tomatoes'),
        isFalse,
      );
    });

    testWidgets('a non-food scan never draws a box', (tester) async {
      await boot(tester);
      final container = containerOf(tester);

      unawaited(
        container
            .read(scanProvider.notifier)
            .addAndAnalyze(const ScanImage(seed: 5)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DetectedBoxOverlay), findsNothing);
      expect(find.text('No cooking ingredients detected'), findsOneWidget);
    });
  });
}
