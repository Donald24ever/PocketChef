import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

enum ScanPhase { idle, capturing, analyzing, ready, failed }

/// Why a scan ended without ingredients. Drives the recovery copy on the
/// scanner so the cook is told exactly what to fix — and never blamed for a
/// problem that is not theirs.
enum ScanIssue {
  none,
  cameraUnavailable,
  photoInvalid,
  photoTooLarge,
  lowImageQuality,
  noFoodIngredients,
  networkUnavailable,
  apiUnavailable,
  rateLimited,
  authenticationFailed,
  detectionUnavailable,
}

/// The message shown to the cook for each failure. One truthful sentence that
/// names the real cause; never a raw error string, never a default blame on
/// the network.
extension ScanIssueCopy on ScanIssue {
  String get failureMessage => switch (this) {
    ScanIssue.none => 'Something went wrong processing this photo.',
    ScanIssue.cameraUnavailable =>
      'The camera could not take the photo. Please try again.',
    ScanIssue.photoInvalid =>
      'This photo could not be processed. Please try taking another photo.',
    ScanIssue.photoTooLarge => 'Photo is too large to process. Take a closer photo or pick a smaller one.',
    ScanIssue.lowImageQuality =>
      'Image quality is too low. Please retake the photo.',
    ScanIssue.noFoodIngredients =>
      'No cooking ingredients were detected in this photo.',
    ScanIssue.networkUnavailable =>
      'No internet connection detected. Check your connection and try again.',
    ScanIssue.apiUnavailable => 'Ingredient detection service is temporarily unavailable. Please try again.',
    ScanIssue.rateLimited =>
      'Ingredient detection is busy right now. Try again in a moment.',
    ScanIssue.authenticationFailed =>
      'Ingredient detection is not set up on this device.',
    ScanIssue.detectionUnavailable =>
      'Live ingredient detection is not available on this device.',
  };
}

/// A bounding box in normalised image coordinates.
///
/// Every value is a fraction of the frame (0 → 1) measured from the top-left,
/// so a box stays correct no matter how large the photo is rendered. Detection
/// backends return boxes this way (see [NormalizedBox.fromLtrb] and the Gemini
/// `box_2d` convention), which lets the review screen draw them over any
/// resolution without knowing the on-disk pixel size.
class NormalizedBox {
  const NormalizedBox({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// Builds a box from two corners, tolerating a swapped pair.
  factory NormalizedBox.fromLtrb(
    double left,
    double top,
    double right,
    double bottom,
  ) {
    return NormalizedBox(
      left: left < right ? left : right,
      top: top < bottom ? top : bottom,
      right: left < right ? right : left,
      bottom: top < bottom ? bottom : top,
    );
  }

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => (right - left).abs();
  double get height => (bottom - top).abs();

  /// A box is drawable when it has real area and sits within the frame. Boxes
  /// that fail this are never rendered — a malformed detection must not put a
  /// random rectangle on the photo.
  bool get isValid =>
      width > 0.01 &&
      height > 0.01 &&
      left >= -0.02 &&
      top >= -0.02 &&
      right <= 1.02 &&
      bottom <= 1.02;

  /// The box as pixel coordinates within a rendered frame of [size].
  Rect toRect(Size size) => Rect.fromLTRB(
    left * size.width,
    top * size.height,
    right * size.width,
    bottom * size.height,
  );

  @override
  bool operator ==(Object other) =>
      other is NormalizedBox &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);
}

/// Collision-free identities for real photos.
///
/// [ScanImage.seed] doubles as the demo scene selector in `DemoAiService` and
/// as the photo identity used by `removeImage`, overlay matching and detection
/// source mapping. Real photos must never reuse a small demo seed or wrap around
/// modulo a small number, or removing one photo can remove or relabel another.
abstract final class ScanImageId {
  static int _last = 0;

  /// A strictly increasing positive id, unique within this process.
  static int next() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _last = now > _last ? now : _last + 1;
    return _last;
  }
}

class ScanImage {
  const ScanImage({this.bytes, required this.seed, this.label = ''});

  final Uint8List? bytes;
  final int seed;
  final String label;

  bool get hasBytes => bytes != null && bytes!.isNotEmpty;
}

class DetectedIngredient {
  const DetectedIngredient({
    required this.name,
    required this.confidence,
    required this.sourceSeed,
    this.box,
  });

  final String name;
  final double confidence;

  /// Seed of the [ScanImage] this ingredient was seen in, or `-1` when the
  /// cook added it by hand.
  final int sourceSeed;

  /// Where the ingredient sits in its source photo, when the detector could
  /// localise it. `null` means the ingredient is real but was not pinned to a
  /// bounding box, so nothing is drawn for it.
  final NormalizedBox? box;

  bool get isManual => sourceSeed == -1;

  DetectedIngredient copyWith({NormalizedBox? box, bool clearBox = false}) {
    return DetectedIngredient(
      name: name,
      confidence: confidence,
      sourceSeed: sourceSeed,
      box: clearBox ? null : (box ?? this.box),
    );
  }
}

class ScanSession {
  const ScanSession({
    this.images = const [],
    this.detected = const [],
    this.lowConfidence = const [],
    this.phase = ScanPhase.idle,
    this.issue = ScanIssue.none,
    this.error,
  });

  final List<ScanImage> images;
  final List<DetectedIngredient> detected;

  /// Names the model saw but could not stand behind. Kept only to encourage a
  /// better scan; never shown as results.
  final List<String> lowConfidence;
  final ScanPhase phase;
  final ScanIssue issue;
  final String? error;

  ScanSession copyWith({
    List<ScanImage>? images,
    List<DetectedIngredient>? detected,
    List<String>? lowConfidence,
    ScanPhase? phase,
    ScanIssue? issue,
    String? error,
    bool clearError = false,
    bool clearLowConfidence = false,
  }) {
    return ScanSession(
      images: images ?? this.images,
      detected: detected ?? this.detected,
      lowConfidence: clearLowConfidence
          ? const []
          : (lowConfidence ?? this.lowConfidence),
      phase: phase ?? this.phase,
      issue: issue ?? this.issue,
      error: clearError ? null : (error ?? this.error),
    );
  }
}
