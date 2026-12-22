import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/data/models/recipe.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/data/services/ai_service.dart';
import 'package:pocketchef_ai/data/services/gemini_service.dart';
import 'package:pocketchef_ai/data/services/ingredient_detection.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

/// An [AiService] that returns (or throws) exactly what a test asks for, so the
/// scan-state classifier can be driven without any real network or pixels.
class _ScriptedService implements AiService {
  _ScriptedService.returning(this._result) : _error = null;

  _ScriptedService.throwing(this._error) : _result = null;

  final IngredientDetections? _result;
  final Object? _error;

  int calls = 0;
  List<ScanImage>? lastImages;

  @override
  Future<IngredientDetections> detectIngredients(List<ScanImage> images) async {
    calls++;
    lastImages = images;
    final error = _error;
    if (error != null) throw error;
    return _result!;
  }

  @override
  Future<List<RecipeMatch>> suggestRecipes({
    required List<String> ingredients,
    required List<DietTag> diets,
    required List<String> allergies,
  }) async => const [];

  @override
  Future<List<RecipeMatch>> suggestNigerian({
    required List<String> ingredients,
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  Future<ScanSession> run(AiService service) async {
    final container = ProviderContainer(
      overrides: [aiServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);
    await container
        .read(scanProvider.notifier)
        .addAndAnalyze(
          ScanImage(bytes: Uint8List.fromList(const [1, 2, 3, 4]), seed: 1),
        );
    return container.read(scanProvider);
  }

  test('a photo batch is analysed once, not once per photo', () async {
    final service = _ScriptedService.returning(
      const IngredientDetections(
        ingredients: [
          DetectedIngredient(name: 'egg', confidence: 0.95, sourceSeed: 1),
        ],
      ),
    );
    final container = ProviderContainer(
      overrides: [aiServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);

    await container.read(scanProvider.notifier).addAndAnalyzeMany([
      ScanImage(bytes: Uint8List.fromList(const [1, 2, 3, 4]), seed: 1),
      ScanImage(bytes: Uint8List.fromList(const [5, 6, 7, 8]), seed: 2),
    ]);

    expect(service.calls, 1);
    expect(service.lastImages, hasLength(2));
    expect(container.read(scanProvider).images, hasLength(2));
  });

  test('an offline rejection shows the connectivity message', () async {
    final session = await run(
      _ScriptedService.returning(
        const IngredientDetections(rejection: ScanIssue.networkUnavailable),
      ),
    );
    expect(session.phase, ScanPhase.failed);
    expect(session.issue, ScanIssue.networkUnavailable);
    expect(
      session.error,
      'No internet connection detected. Check your connection and try again.',
    );
  });

  test('a corrupt-photo rejection shows the photo message', () async {
    final session = await run(
      _ScriptedService.returning(
        const IngredientDetections(rejection: ScanIssue.photoInvalid),
      ),
    );
    expect(session.issue, ScanIssue.photoInvalid);
    expect(session.error, contains('could not be processed'));
  });

  test('a quality problem shows the quality message', () async {
    final session = await run(
      _ScriptedService.returning(
        const IngredientDetections(qualityError: 'too blurry'),
      ),
    );
    expect(session.issue, ScanIssue.lowImageQuality);
    expect(session.error, contains('quality'));
  });

  test('a missing backend shows the unavailable message', () async {
    final session = await run(
      _ScriptedService.returning(const IngredientDetections(unavailable: true)),
    );
    expect(session.issue, ScanIssue.detectionUnavailable);
    expect(session.error, contains('not available'));
  });

  test('an empty result shows the no-ingredients message', () async {
    final session = await run(
      _ScriptedService.returning(const IngredientDetections()),
    );
    expect(session.issue, ScanIssue.noFoodIngredients);
  });

  for (final (kind, issue, snippet) in [
    (GeminiFailureKind.server, ScanIssue.apiUnavailable, 'temporarily'),
    (
      GeminiFailureKind.invalidResponse,
      ScanIssue.apiUnavailable,
      'temporarily',
    ),
    (GeminiFailureKind.rateLimited, ScanIssue.rateLimited, 'busy'),
    (GeminiFailureKind.auth, ScanIssue.authenticationFailed, 'not set up'),
    (GeminiFailureKind.badRequest, ScanIssue.photoInvalid, 'could not be'),
    (GeminiFailureKind.payloadTooLarge, ScanIssue.photoTooLarge, 'too large'),
  ]) {
    test('Gemini ${kind.name} maps to ${issue.name}', () async {
      final session = await run(
        _ScriptedService.throwing(GeminiException(kind, 'boom')),
      );
      expect(session.issue, issue);
      expect(session.error, contains(snippet));
    });
  }

  test('a transport failure never falsely blames the internet', () async {
    // The connectivity probe has no platform implementation in tests; it
    // reports "online" by design, so a transport failure must surface as a
    // service problem — not a network one.
    final session = await run(
      _ScriptedService.throwing(
        const GeminiException(GeminiFailureKind.network, 'socket'),
      ),
    );
    expect(session.issue, ScanIssue.apiUnavailable);
    expect(session.error, isNot(contains('internet')));
  });

  test('an unknown failure shows a neutral message', () async {
    final session = await run(_ScriptedService.throwing(StateError('boom')));
    expect(session.issue, ScanIssue.none);
    expect(session.error, 'Something went wrong processing this photo.');
    expect(session.error, isNot(contains('internet')));
  });

  test('a good scan becomes ready and never shows an error', () async {
    final session = await run(
      _ScriptedService.returning(
        const IngredientDetections(
          ingredients: [
            DetectedIngredient(name: 'egg', confidence: 0.95, sourceSeed: 1),
          ],
        ),
      ),
    );
    expect(session.phase, ScanPhase.ready);
    expect(session.issue, ScanIssue.none);
    expect(session.error, isNull);
    expect(session.detected.map((d) => d.name), contains('egg'));
  });
}
