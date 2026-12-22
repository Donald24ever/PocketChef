import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../models/scan.dart';

/// A real photo that entered the pipeline, normalised enough for the detector.
///
/// [mimeType] is the detected (never assumed) format of [bytes], so the vision
/// API is always told the truth about the payload it is receiving.
class PreparedImage {
  const PreparedImage({
    required this.bytes,
    required this.mimeType,
    this.width = 0,
    this.height = 0,
  });

  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;
}

class _ResizedImage {
  const _ResizedImage(this.bytes, this.width, this.height);

  final Uint8List bytes;
  final int width;
  final int height;
}

/// Validates a capture before any vision request and normalises it.
///
/// Every source (camera shutter, photo library) funnels through here so the
/// pipeline behaves the same everywhere:
///
/// * empty bytes and files that are not a real, decodable image are rejected as
///   [ScanIssue.photoInvalid] — never mislabelled as bad quality or a network
///   fault;
/// * files that are simply too big to ship to the API are rejected as
///   [ScanIssue.photoTooLarge];
/// * HEIC (and any format the magic-byte sniffer cannot name) is transcoded to
///   PNG so the detector always receives an image it can actually read.
class ImageInputValidator {
  const ImageInputValidator({this.maxBytes = kMaxImageBytes});

  /// Hard ceiling on the raw byte size we will send to the API. Images above
  /// this are pointless to upload (base64 inflates ~33%) and can be rejected
  /// by the model.
  static const int kMaxImageBytes = 12 * 1024 * 1024;

  final int maxBytes;

  /// Returns a validated, normalised image, or the reason the photo cannot be
  /// processed at all.
  Future<(PreparedImage?, ScanIssue?)> prepare(Uint8List bytes) async {
    if (bytes.isEmpty) return (null, ScanIssue.photoInvalid);

    var payload = bytes;
    var mimeType = _detectMimeType(bytes);

    // Normalise anything exotic to PNG. This is also the safety net for a
    // format the sniffer cannot name but the platform can still decode.
    if (mimeType == null || mimeType == 'image/heic') {
      final png = await _transcodeToPng(bytes);
      if (png == null) return (null, ScanIssue.photoInvalid);
      payload = png;
      mimeType = 'image/png';
    }

    var dimensions = await _decodeDimensions(payload);
    if (dimensions == null) return (null, ScanIssue.photoInvalid);

    // Re-check AFTER transcoding: HEIC→PNG can grow well past the original
    // size and therefore past the proxy's base64/JSON limit. Shrink instead of
    // falsely blaming the network with a 413 later.
    if (payload.length > maxBytes) {
      final resized = await _shrinkToLimit(payload, dimensions);
      if (resized == null) return (null, ScanIssue.photoTooLarge);
      payload = resized.bytes;
      dimensions = (resized.width, resized.height);
      mimeType = 'image/png';
    }

    return (
      PreparedImage(
        bytes: payload,
        mimeType: mimeType,
        width: dimensions.$1,
        height: dimensions.$2,
      ),
      null,
    );
  }

  /// Re-encodes a large photo progressively smaller until it fits [maxBytes].
  /// Ingredient detection does not need full-resolution pixels; a 2048px
  /// longest edge is ample and keeps the base64 payload inside the proxy cap.
  Future<_ResizedImage?> _shrinkToLimit(
    Uint8List bytes,
    (int, int) dimensions,
  ) async {
    for (final limit in [2048, 512, 128, 1]) {
      final scale = math.min(
        1.0,
        limit / math.max(dimensions.$1, dimensions.$2),
      );
      final width = math.max(1, (dimensions.$1 * scale).round());
      final height = math.max(1, (dimensions.$2 * scale).round());
      final resized = await _resize(bytes, width, height);
      if (resized == null) continue;
      if (resized.length <= maxBytes) {
        return _ResizedImage(resized, width, height);
      }
    }
    return null;
  }

  Future<Uint8List?> _resize(Uint8List bytes, int width, int height) async {
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: width,
        targetHeight: height,
      );
      try {
        final frame = await codec.getNextFrame();
        final byteData = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        return byteData?.buffer.asUint8List();
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Magic-byte sniffing. Returns `null` when the format is unknown.
  String? _detectMimeType(Uint8List bytes) {
    if (bytes.length < 16) return null;

    if (bytes[0] == 0xFF && bytes[1] == 0xD8) return 'image/jpeg';
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46) {
      // RIFF — could be WEBP (or WAV; a WAV will simply fail to decode next).
      final fourCc = String.fromCharCodes(bytes.sublist(8, 12));
      if (fourCc == 'WEBP') return 'image/webp';
    }
    if (bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      // ISO BMFF container — HEIC/HEIF family.
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (const {'heic', 'heix', 'hevc', 'mif1', 'msf1'}.contains(brand)) {
        return 'image/heic';
      }
    }
    return null;
  }

  /// Decodes [bytes] and re-encodes as PNG. Returns `null` when the payload is
  /// not a decodable image at all (i.e. it is corrupt or unsupported).
  Future<Uint8List?> _transcodeToPng(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final byteData = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        return byteData?.buffer.asUint8List();
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Confirms the payload is a real, decodable image and reports its size, or
  /// returns `null` when it is corrupt/unreadable.
  Future<(int, int)?> _decodeDimensions(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final size = (frame.image.width, frame.image.height);
        frame.image.dispose();
        return size;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }
}
