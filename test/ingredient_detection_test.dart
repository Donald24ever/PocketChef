import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';

import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/data/services/ai_service.dart';
import 'package:pocketchef_ai/data/services/image_quality.dart';
import 'package:pocketchef_ai/data/services/ingredient_detection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('partitionDetections', () {
    DetectedIngredient item(
      String name,
      double confidence, {
      NormalizedBox? box,
    }) => DetectedIngredient(
      name: name,
      confidence: confidence,
      sourceSeed: 1,
      box: box,
    );

    test('keeps only ingredients at or above the 0.85 threshold', () {
      final result = partitionDetections([
        item('Eggs', 0.95),
        item('Spinach', 0.85),
        item('Maybe cheese', 0.84),
        item('A guess', 0.10),
      ]);

      expect(
        result.ingredients.map((e) => e.name),
        containsAll(['Eggs', 'Spinach']),
      );
      expect(result.ingredients.length, 2);
      expect(
        result.lowConfidence.map((e) => e.name),
        containsAll(['Maybe cheese', 'A guess']),
      );
      expect(result.hasIngredients, isTrue);
    });

    test('drops blank names and de-duplicates by name', () {
      final result = partitionDetections([
        item('  ', 0.99),
        item('Eggs', 0.86),
        item('eggs', 0.97),
      ]);

      expect(result.ingredients.length, 1);
      expect(result.ingredients.single.confidence, 0.97);
    });

    test('keeps a valid bounding box and strips an invalid one', () {
      final result = partitionDetections([
        item(
          'Tomatoes',
          0.97,
          box: NormalizedBox.fromLtrb(0.1, 0.2, 0.5, 0.6),
        ),
        item(
          'Onion',
          0.92,
          box: NormalizedBox.fromLtrb(2.0, 2.0, 3.0, 3.0),
        ),
      ]);

      final tomato = result.ingredients.firstWhere((e) => e.name == 'Tomatoes');
      final onion = result.ingredients.firstWhere((e) => e.name == 'Onion');
      expect(tomato.box, isNotNull);
      expect(onion.box, isNull);
    });

    test('flags onlyLowConfidence when nothing clears the bar', () {
      final result = partitionDetections([
        item('Fog', 0.4),
        item('Mystery', 0.6),
      ]);

      expect(result.hasIngredients, isFalse);
      expect(result.onlyLowConfidence, isTrue);
    });
  });

  group('NormalizedBox', () {
    test('orders a swapped corner pair', () {
      final box = NormalizedBox.fromLtrb(0.8, 0.9, 0.2, 0.1);
      expect(box.left, 0.2);
      expect(box.top, 0.1);
      expect(box.right, 0.8);
      expect(box.bottom, 0.9);
    });

    test('maps to pixels within the rendered frame', () {
      final box = NormalizedBox.fromLtrb(0.25, 0.5, 0.5, 1.0);
      final rect = box.toRect(const Size(200, 100));
      expect(rect.left, 50);
      expect(rect.top, 50);
      expect(rect.right, 100);
      expect(rect.bottom, 100);
    });

    test('rejects an out-of-frame box', () {
      expect(
        NormalizedBox.fromLtrb(0.0, 0.0, 0.0, 0.0).isValid,
        isFalse,
      );
      expect(
        NormalizedBox.fromLtrb(-0.5, 0.1, 0.5, 0.6).isValid,
        isFalse,
      );
    });
  });

  group('ImageQualityAnalyzer', () {
    const analyzer = ImageQualityAnalyzer();

    test('accepts a detailed, well-exposed frame', () async {
      final bytes = await _png(120, 120, (rgba) {
        final rng = math.Random(7);
        for (var i = 0; i < rgba.length; i += 4) {
          final v = 60 + rng.nextInt(180);
          rgba[i] = v;
          rgba[i + 1] = v;
          rgba[i + 2] = v;
          rgba[i + 3] = 255;
        }
      });

      final report = await analyzer.analyze(bytes);
      expect(report.isAcceptable, isTrue);
    });

    test('rejects a dark frame', () async {
      final bytes = await _solid(100, 100, 18);
      final report = await analyzer.analyze(bytes);
      expect(report.issues, contains(ImageQualityIssue.tooDark));
      expect(report.isAcceptable, isFalse);
    });

    test('rejects an overexposed frame', () async {
      final bytes = await _solid(100, 100, 255);
      final report = await analyzer.analyze(bytes);
      expect(report.issues, contains(ImageQualityIssue.overexposed));
    });

    test('rejects a featureless gradient as blurry/empty', () async {
      final bytes = await _png(120, 120, (rgba) {
        for (var y = 0; y < 120; y++) {
          for (var x = 0; x < 120; x++) {
            final v = (x * 255 / 119).round();
            final i = (y * 120 + x) * 4;
            rgba[i] = v;
            rgba[i + 1] = v;
            rgba[i + 2] = v;
            rgba[i + 3] = 255;
          }
        }
      });

      final report = await analyzer.analyze(bytes);
      expect(
        report.issues.any(
          (i) => i == ImageQualityIssue.blurry || i == ImageQualityIssue.empty,
        ),
        isTrue,
      );
    });
  });

  group('DemoAiService detection scenes', () {
    // Seeds stand in for camera frames: 42 and 0-4 are kitchen scenes, 5-6 an
    // empty room / living room, 7 a too-uncertain shot, 8-9 unusable photos.
    final service = DemoAiService();

    test('seed 42 (fridge) returns only confidently visible ingredients',
        () async {
      final result = await service.detectIngredients([const ScanImage(seed: 42)]);

      expect(result.hasQualityProblem, isFalse);
      expect(
        result.ingredients.map((e) => e.name).toSet(),
        {'Cherry tomatoes', 'Bell peppers', 'Butter', 'Spinach'},
      );
      expect(
        result.ingredients.every((e) => e.confidence >= kMinIngredientConfidence),
        isTrue,
      );
    });

    test('an empty room (seed 5) detects no ingredients', () async {
      final result = await service.detectIngredients([const ScanImage(seed: 5)]);
      expect(result.ingredients, isEmpty);
      expect(result.hasQualityProblem, isFalse);
    });

    test('a living-room photo (seed 6) detects no ingredients', () async {
      final result = await service.detectIngredients([const ScanImage(seed: 6)]);
      expect(result.ingredients, isEmpty);
    });

    test('a too-uncertain shot (seed 7) yields no accepted ingredients',
        () async {
      final result = await service.detectIngredients([const ScanImage(seed: 7)]);
      expect(result.ingredients, isEmpty);
      expect(result.onlyLowConfidence, isTrue);
    });

    test('blurry (seed 8) and dark (seed 9) photos report a quality error',
        () async {
      final blurry = await service.detectIngredients([const ScanImage(seed: 8)]);
      final dark = await service.detectIngredients([const ScanImage(seed: 9)]);
      expect(blurry.hasQualityProblem, isTrue);
      expect(dark.hasQualityProblem, isTrue);
    });
  });

  group('recipe generation uses only the provided ingredients', () {
    final service = DemoAiService();

    test('no ingredients means no recipes', () async {
      final matches = await service.suggestRecipes(
        ingredients: const [],
        diets: const [],
        allergies: const [],
      );
      expect(matches, isEmpty);
    });

    test('non-food objects never become recipes', () async {
      final matches = await service.suggestRecipes(
        ingredients: const ['Sofa', 'Television', 'Laptop'],
        diets: const [],
        allergies: const [],
      );
      expect(matches, isEmpty);
    });

    test('every match is built from a scanned ingredient', () async {
      final matches = await service.suggestRecipes(
        ingredients: const ['Eggs', 'Spinach'],
        diets: const [],
        allergies: const [],
      );
      expect(matches, isNotEmpty);
      for (final match in matches) {
        expect(match.matched, isNotEmpty);
      }
    });
  });

  group('real captures never become fabricated demo results', () {
    final service = DemoAiService();

    test('a photo with bytes reports detection as unavailable', () async {
      final result = await service.detectIngredients([
        ScanImage(bytes: Uint8List.fromList(const [1, 2, 3, 4]), seed: 42),
      ]);

      expect(result.unavailable, isTrue);
      expect(result.ingredients, isEmpty);
      expect(result.hasQualityProblem, isFalse);
    });

    test('a seeded demo image still replays its scene', () async {
      final result = await service.detectIngredients([
        const ScanImage(seed: 42),
      ]);

      expect(result.unavailable, isFalse);
      expect(result.ingredients, isNotEmpty);
    });
  });
}

Future<Uint8List> _solid(int width, int height, int value) => _png(
  width,
  height,
  (rgba) {
    for (var i = 0; i < rgba.length; i += 4) {
      rgba[i] = value;
      rgba[i + 1] = value;
      rgba[i + 2] = value;
      rgba[i + 3] = 255;
    }
  },
);

Future<Uint8List> _png(
  int width,
  int height,
  void Function(Uint8List rgba) fill,
) async {
  final rgba = Uint8List(width * height * 4);
  fill(rgba);
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}
