import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A reason a photo is unsuitable for ingredient detection.
enum ImageQualityIssue { blurry, tooDark, overexposed, empty }

/// The outcome of analysing a single photo before any ingredient detection is
/// attempted.
class ImageQualityReport {
  const ImageQualityReport({
    required this.issues,
    required this.sharpness,
    required this.meanLuma,
  });

  final List<ImageQualityIssue> issues;

  /// Variance of the Laplacian response — higher is sharper.
  final double sharpness;

  /// Average brightness, 0–255.
  final double meanLuma;

  bool get isAcceptable => issues.isEmpty;

  String get summary => issues.isEmpty
      ? 'Good'
      : issues.map(_label).join(', ');

  static String _label(ImageQualityIssue issue) => switch (issue) {
    ImageQualityIssue.blurry => 'blurry',
    ImageQualityIssue.tooDark => 'too dark',
    ImageQualityIssue.overexposed => 'overexposed',
    ImageQualityIssue.empty => 'empty',
  };
}

/// Detects blur, darkness, overexposure and empty frames from raw image bytes.
///
/// The photo is decoded down to a small greyscale buffer and scored with cheap
/// statistics, so it can sit in front of every detection call. It errs towards
/// rejecting genuinely unusable photos rather than risk reading ingredients
/// from noise.
class ImageQualityAnalyzer {
  const ImageQualityAnalyzer();

  static const int _decodeWidth = 224;

  /// Below this Laplacian variance the frame is treated as blurred.
  static const double blurThreshold = 45;

  /// Average brightness below this is too dark to trust.
  static const double darkThreshold = 45;

  /// Average brightness above this (or this share of blown pixels) is
  /// overexposed.
  static const double brightThreshold = 235;
  static const double blownFraction = 0.40;

  /// Luma standard deviation below this means a flat, detail-free frame.
  static const double flatStdDev = 6;

  static const ImageQualityReport _empty = ImageQualityReport(
    issues: [ImageQualityIssue.empty],
    sharpness: 0,
    meanLuma: 0,
  );

  Future<ImageQualityReport> analyze(Uint8List bytes) async {
    if (bytes.isEmpty) return _empty;

    ui.Codec codec;
    try {
      codec = await ui.instantiateImageCodec(bytes, targetWidth: _decodeWidth);
    } catch (_) {
      return _empty;
    }

    ByteData? data;
    int width;
    int height;
    try {
      final frame = await codec.getNextFrame();
      final image = frame.image;
      width = image.width;
      height = image.height;
      data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
    } finally {
      codec.dispose();
    }

    if (data == null || width < 8 || height < 8) return _empty;

    final rgba = data.buffer.asUint8List();
    final pixels = width * height;
    final luma = Float64List(pixels);
    var sum = 0.0;
    var blown = 0;
    for (var i = 0; i < pixels; i++) {
      final l = 0.299 * rgba[i * 4] +
          0.587 * rgba[i * 4 + 1] +
          0.114 * rgba[i * 4 + 2];
      luma[i] = l;
      sum += l;
      if (l >= 250) blown++;
    }
    final mean = sum / pixels;

    var variance = 0.0;
    for (final value in luma) {
      final d = value - mean;
      variance += d * d;
    }
    final stdDev = math.sqrt(variance / pixels);

    var lapSum = 0.0;
    var lapSqSum = 0.0;
    var count = 0;
    for (var y = 1; y < height - 1; y++) {
      final row = y * width;
      final up = row - width;
      final down = row + width;
      for (var x = 1; x < width - 1; x++) {
        final value = 4 * luma[row + x] -
            luma[up + x] -
            luma[down + x] -
            luma[row + x - 1] -
            luma[row + x + 1];
        lapSum += value;
        lapSqSum += value * value;
        count++;
      }
    }
    final sharpness = count == 0
        ? 0.0
        : lapSqSum / count - math.pow(lapSum / count, 2).toDouble();

    final issues = <ImageQualityIssue>[];
    if (stdDev < flatStdDev) issues.add(ImageQualityIssue.empty);
    if (mean < darkThreshold) issues.add(ImageQualityIssue.tooDark);
    if (mean > brightThreshold || blown / pixels > blownFraction) {
      issues.add(ImageQualityIssue.overexposed);
    }
    if (sharpness < blurThreshold) issues.add(ImageQualityIssue.blurry);

    return ImageQualityReport(
      issues: issues,
      sharpness: sharpness,
      meanLuma: mean,
    );
  }
}
