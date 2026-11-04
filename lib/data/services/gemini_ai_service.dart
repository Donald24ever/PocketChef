import '../../core/net/connectivity.dart';
import '../models/recipe.dart';
import '../models/scan.dart';
import 'ai_service.dart';
import 'gemini_service.dart';
import 'image_input.dart';
import 'image_quality.dart';
import 'ingredient_detection.dart';

/// [AiService] backed by the Gemini API for image ingredient detection.
///
/// Recipe recommendation stays on the deterministic local matcher (fast,
/// offline, and impossible to hallucinate a dish). Only detection calls the
/// network, and only for images that actually carry bytes — seeded/demo
/// images fall back to the local pipeline, so the app never regresses when a
/// key is absent or the network is down.
///
/// Every real photo passes through [ImageInputValidator] (corrupt, unsupported
/// and oversized photos are rejected before any request) and
/// [ImageQualityAnalyzer] (blurry, dark and empty frames are rejected), then
/// the detections are filtered against [kMinIngredientConfidence], so a
/// low-score guess can never become an ingredient — or a recipe. When the
/// device has no connection, the scan fails immediately rather than after a
/// 90-second timeout.
class GeminiAiService implements AiService {
  GeminiAiService({
    GeminiService? client,
    DemoAiService? matcher,
    ImageQualityAnalyzer? quality,
    ImageInputValidator? input,
    ConnectivityProbe? connectivity,
  }) : _client = client ?? GeminiService(),
       _matcher = matcher ?? DemoAiService(),
       _quality = quality ?? const ImageQualityAnalyzer(),
       _input = input ?? const ImageInputValidator(),
       _connectivity = connectivity ?? const ConnectivityProbe();

  final GeminiService _client;
  final DemoAiService _matcher;
  final ImageQualityAnalyzer _quality;
  final ImageInputValidator _input;
  final ConnectivityProbe _connectivity;

  @override
  Future<IngredientDetections> detectIngredients(
    List<ScanImage> images,
  ) async {
    final hasRealPhotos = images.any((image) => image.hasBytes);
    if (!hasRealPhotos) return _matcher.detectIngredients(images);

    // Offline fast-path: if there is no interface at all, don't wait for the
    // HTTP stack to time out. The real request re-checks anyway, because the
    // probe can only tell whether an interface exists, not whether the service
    // is actually reachable.
    if (!await _connectivity.isOnline) {
      return const IngredientDetections(rejection: ScanIssue.networkUnavailable);
    }

    final accepted = <String, DetectedIngredient>{};
    final rejected = <String, DetectedIngredient>{};
    var usedRemote = false;

    for (final image in images) {
      if (!image.hasBytes) continue;

      final (prepared, failure) = await _input.prepare(image.bytes!);
      if (failure != null) {
        return IngredientDetections(rejection: failure);
      }

      final report = await _quality.analyze(prepared!.bytes);
      if (!report.isAcceptable) {
        return const IngredientDetections(
          qualityError: 'Image quality is too low for ingredient detection.',
        );
      }

      usedRemote = true;
      final detections = await _client.detectIngredients(
        imageBytes: prepared.bytes,
        mimeType: prepared.mimeType,
      );
      for (final detection in detections) {
        final ingredient = DetectedIngredient(
          name: detection.name.trim().toLowerCase(),
          confidence: detection.confidence,
          sourceSeed: image.seed,
          box: detection.box,
        );
        if (ingredient.confidence >= kMinIngredientConfidence) {
          final key = ingredient.name;
          final existing = accepted[key];
          if (existing == null || ingredient.confidence > existing.confidence) {
            accepted[key] = ingredient;
          }
        } else {
          rejected.putIfAbsent(ingredient.name, () => ingredient);
        }
      }
    }

    if (!usedRemote) return _matcher.detectIngredients(images);
    rejected.removeWhere((key, _) => accepted.containsKey(key));
    return IngredientDetections(
      ingredients: accepted.values.toList(growable: false),
      lowConfidence: rejected.values.toList(growable: false),
    );
  }

  @override
  Future<List<RecipeMatch>> suggestRecipes({
    required List<String> ingredients,
    required List<DietTag> diets,
    required List<String> allergies,
  }) {
    return _matcher.suggestRecipes(
      ingredients: ingredients,
      diets: diets,
      allergies: allergies,
    );
  }

  @override
  Future<List<RecipeMatch>> suggestNigerian({
    required List<String> ingredients,
  }) => _matcher.suggestNigerian(ingredients: ingredients);
}