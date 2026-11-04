import '../models/scan.dart';

/// Minimum confidence a detected ingredient must reach before it is shown to
/// the cook. Anything below this is treated as an uncertain guess and is never
/// turned into a recipe.
///
/// This is the single, configurable bar for the whole pipeline: the demo
/// pipeline, the Gemini pipeline and [partitionDetections] all read it. Raise
/// it for stricter scanning, lower it to surface more borderline items — but
/// nothing below it is ever drawn as a bounding box or used in a recipe.
const double kMinIngredientConfidence = 0.85;

/// The structured outcome of a single detection pass.
///
/// Detection is deliberately conservative: only ingredients that are clearly
/// visible and confidently recognised end up in [ingredients]. Everything the
/// model merely glimpsed lands in [lowConfidence] and is only used to nudge the
/// cook into another scan. When the photo itself is unusable, [qualityError] is
/// set and no ingredients are reported at all.
class IngredientDetections {
  const IngredientDetections({
    this.ingredients = const [],
    this.lowConfidence = const [],
    this.qualityError,
    this.unavailable = false,
    this.rejection,
  });

  /// Ingredients visible in the image(s) at or above
  /// [kMinIngredientConfidence].
  final List<DetectedIngredient> ingredients;

  /// Ingredients the model noticed but was not confident enough to stand
  /// behind. Never surfaced as results.
  final List<DetectedIngredient> lowConfidence;

  /// Set when the image(s) are unusable (blurry, dark, empty …). When non-null
  /// the caller must not surface any ingredients.
  final String? qualityError;

  /// Set when a real photo was submitted but no detection backend is available
  /// (for example the demo pipeline being asked to read an actual camera
  /// capture). Distinct from [qualityError]: the photo may be fine, we simply
  /// cannot read it here.
  final bool unavailable;

  /// Set when a real photo could not enter the pipeline at all — corrupt,
  /// unsupported or too large, or no network to reach the detector. When
  /// non-null the caller must surface [rejection.failureMessage] and stop.
  final ScanIssue? rejection;

  bool get hasQualityProblem => qualityError != null;

  bool get hasIngredients => ingredients.isNotEmpty;

  /// The model saw possible food but none of it cleared the confidence bar.
  bool get onlyLowConfidence =>
      ingredients.isEmpty && lowConfidence.isNotEmpty;
}

/// Splits a raw detection list into accepted and rejected buckets, dropping
/// blanks and collapsing duplicate names (highest confidence wins).
///
/// Malformed bounding boxes are stripped here rather than at paint time: an
/// accepted ingredient with an out-of-frame box keeps its name but loses the
/// box, so the review screen never draws a rectangle that isn't real.
IngredientDetections partitionDetections(
  Iterable<DetectedIngredient> raw, {
  double threshold = kMinIngredientConfidence,
}) {
  final accepted = <String, DetectedIngredient>{};
  final rejected = <String, DetectedIngredient>{};
  for (final item in raw) {
    final key = item.name.trim().toLowerCase();
    if (key.isEmpty) continue;
    final clean = (item.box != null && !item.box!.isValid)
        ? item.copyWith(clearBox: true)
        : item;
    if (clean.confidence >= threshold) {
      final existing = accepted[key];
      if (existing == null || clean.confidence > existing.confidence) {
        accepted[key] = clean;
      }
    } else {
      final existing = rejected[key];
      if (existing == null || clean.confidence > existing.confidence) {
        rejected[key] = clean;
      }
    }
  }
  rejected.removeWhere((key, _) => accepted.containsKey(key));
  return IngredientDetections(
    ingredients: accepted.values.toList(growable: false),
    lowConfidence: rejected.values.toList(growable: false),
  );
}
