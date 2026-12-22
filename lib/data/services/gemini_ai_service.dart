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

  /// One text part plus one image part per photo fits the proxy's 20-part
  /// validation cap. Keeping batches small also keeps the base64 body well
  /// under the backend size limit.
  static const int maxRemoteImagesPerScan = 19;

  @override
  Future<IngredientDetections> detectIngredients(List<ScanImage> images) async {
    final hasRealPhotos = images.any((image) => image.hasBytes);
    if (!hasRealPhotos) return _matcher.detectIngredients(images);

    // Offline fast-path: if there is no interface at all, don't wait for the
    // HTTP stack to time out. The real request re-checks anyway, because the
    // probe can only tell whether an interface exists, not whether the service
    // is actually reachable.
    if (!await _connectivity.isOnline) {
      return const IngredientDetections(
        rejection: ScanIssue.networkUnavailable,
      );
    }

    final accepted = <String, DetectedIngredient>{};
    final rejected = <String, DetectedIngredient>{};
    final usable = <({PreparedImage image, int seed})>[];
    ScanIssue? skippedRejection;
    var skippedQuality = false;

    for (final image in images) {
      if (!image.hasBytes) continue;

      // A multi-photo scan is only as useful as its usable photos. Skip a
      // corrupt/blurry frame instead of throwing away the good photos in the
      // same batch; remember the first problem so an all-bad batch still gets
      // an honest reason.
      final (prepared, failure) = await _input.prepare(image.bytes!);
      if (failure != null) {
        skippedRejection ??= failure;
        continue;
      }

      final report = await _quality.analyze(prepared!.bytes);
      if (!report.isAcceptable) {
        skippedQuality = true;
        continue;
      }

      if (usable.length < maxRemoteImagesPerScan) {
        usable.add((image: prepared, seed: image.seed));
      }
    }

    if (usable.isEmpty) {
      // Every real photo was rejected, so there is nothing for the remote
      // detector to work with. Report the first concrete reason rather than
      // falling back to a fabricated demo result.
      if (skippedRejection != null) {
        return IngredientDetections(rejection: skippedRejection);
      }
      if (skippedQuality) {
        return const IngredientDetections(
          qualityError: 'Image quality is too low for ingredient detection.',
        );
      }
      return _matcher.detectIngredients(images);
    }

    // ONE call for the whole batch. A failed fourth photo can no longer throw
    // away the results from the first three or burn four proxy quota slots.
    final detections = await _client.detectIngredientsBatch(
      images: [
        for (final entry in usable)
          (bytes: entry.image.bytes, mimeType: entry.image.mimeType),
      ],
    );
    for (final detection in detections) {
      final rawIndex = detection.imageIndex - 1;
      final source = rawIndex >= 0 && rawIndex < usable.length
          ? usable[rawIndex]
          : usable.first;
      final ingredient = DetectedIngredient(
        name: detection.name.trim().toLowerCase(),
        confidence: detection.confidence,
        sourceSeed: source.seed,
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
