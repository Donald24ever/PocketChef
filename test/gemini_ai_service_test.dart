import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pocketchef_ai/core/net/connectivity.dart';
import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/data/services/gemini_ai_service.dart';
import 'package:pocketchef_ai/data/services/gemini_service.dart';
import 'package:pocketchef_ai/data/services/image_input.dart';
import 'package:pocketchef_ai/data/services/image_quality.dart';

class _Probe extends ConnectivityProbe {
  const _Probe(this.online);

  final bool online;

  @override
  Future<bool> get isOnline async => online;
}

class _AcceptQuality extends ImageQualityAnalyzer {
  const _AcceptQuality();

  @override
  Future<ImageQualityReport> analyze(Uint8List bytes) async =>
      const ImageQualityReport(issues: [], sharpness: 250, meanLuma: 120);
}

class _RejectQuality extends ImageQualityAnalyzer {
  const _RejectQuality();

  @override
  Future<ImageQualityReport> analyze(Uint8List bytes) async =>
      const ImageQualityReport(
        issues: [ImageQualityIssue.blurry],
        sharpness: 10,
        meanLuma: 120,
      );
}

class _StubGemini extends GeminiService {
  _StubGemini(this.detections)
    : super(
        configured: true,
        client: MockClient((_) async => http.Response('unused', 500)),
      );

  final List<GeminiDetection> detections;

  /// The mime type and payload the pipeline handed over for the API call.
  String? lastMimeType;
  List<int>? lastBytes;

  @override
  Future<List<GeminiDetection>> detectIngredients({
    required List<int> imageBytes,
    required String mimeType,
  }) async {
    lastBytes = imageBytes;
    lastMimeType = mimeType;
    return detections;
  }
}

class _BatchStubGemini extends GeminiService {
  _BatchStubGemini(this.detections)
    : super(
        configured: true,
        client: MockClient((_) async => http.Response('unused', 500)),
      );

  final List<GeminiDetection> detections;
  List<({List<int> bytes, String mimeType})>? lastImages;

  @override
  Future<List<GeminiDetection>> detectIngredientsBatch({
    required List<({List<int> bytes, String mimeType})> images,
  }) async {
    lastImages = images;
    return detections;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Uint8List> realPng() async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 16, 16),
      ui.Paint()..color = const ui.Color(0xFF6B9E6B),
    );
    final image = await recorder.endRecording().toImage(16, 16);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  test(
    'an offline device fails immediately with a network rejection',
    () async {
      final service = GeminiAiService(
        client: _StubGemini(const [
          GeminiDetection(name: 'egg', confidence: 0.97),
        ]),
        quality: const _AcceptQuality(),
        connectivity: const _Probe(false),
      );

      final result = await service.detectIngredients([
        ScanImage(bytes: await realPng(), seed: 1),
      ]);

      expect(result.rejection, ScanIssue.networkUnavailable);
      expect(result.ingredients, isEmpty);
    },
  );

  test('a valid photo passes through with its real mime type', () async {
    final png = await realPng();
    final client = _StubGemini(const [
      GeminiDetection(name: 'egg', confidence: 0.97),
      GeminiDetection(name: 'spinach', confidence: 0.92),
    ]);
    final service = GeminiAiService(
      client: client,
      quality: const _AcceptQuality(),
      connectivity: const _Probe(true),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: png, seed: 1),
    ]);

    expect(result.rejection, isNull);
    expect(
      result.ingredients.map((i) => i.name),
      containsAll(['egg', 'spinach']),
    );
    expect(client.lastMimeType, 'image/png');
    expect(client.lastBytes, same(png));
  });

  test('a corrupt photo is rejected before any API call', () async {
    final png = await realPng();
    final broken = Uint8List.fromList(png)..[12] ^= 0xFF;
    final client = _StubGemini(const []);
    final service = GeminiAiService(
      client: client,
      quality: const _AcceptQuality(),
      connectivity: const _Probe(true),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: broken, seed: 1),
    ]);

    expect(result.rejection, ScanIssue.photoInvalid);
    expect(client.lastMimeType, isNull, reason: 'no API call for a bad photo');
  });

  test('an oversized photo is rejected before any API call', () async {
    final png = await realPng();
    final client = _StubGemini(const []);
    final service = GeminiAiService(
      client: client,
      quality: const _AcceptQuality(),
      connectivity: const _Probe(true),
      input: const ImageInputValidator(maxBytes: 10),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: png, seed: 1),
    ]);

    expect(result.rejection, ScanIssue.photoTooLarge);
    expect(client.lastMimeType, isNull);
  });

  test('one bad photo in a batch does not discard the good photos', () async {
    final png = await realPng();
    final broken = Uint8List.fromList(png)..[12] ^= 0xFF;
    final client = _StubGemini(const [
      GeminiDetection(name: 'egg', confidence: 0.97),
    ]);
    final service = GeminiAiService(
      client: client,
      quality: const _AcceptQuality(),
      connectivity: const _Probe(true),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: broken, seed: 1),
      ScanImage(bytes: png, seed: 2),
    ]);

    expect(result.rejection, isNull);
    expect(result.qualityError, isNull);
    expect(result.ingredients.map((i) => i.name), contains('egg'));
    expect(client.lastMimeType, 'image/png');
  });

  test('a low-quality photo in a batch is skipped, not fatal', () async {
    final png = await realPng();
    final client = _StubGemini(const [
      GeminiDetection(name: 'spinach', confidence: 0.93),
    ]);
    final service = GeminiAiService(
      client: client,
      quality: const _RejectQuality(),
      connectivity: const _Probe(true),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: png, seed: 1),
    ]);

    expect(result.rejection, isNull);
    expect(result.qualityError, contains('quality'));
    expect(result.ingredients, isEmpty);
  });

  test('seeded demo images never hit the network', () async {
    final service = GeminiAiService(
      client: _StubGemini(const []),
      connectivity: const _Probe(false),
    );

    final result = await service.detectIngredients([const ScanImage(seed: 42)]);

    expect(result.rejection, isNull);
    expect(result.unavailable, isFalse);
    expect(result.ingredients, isNotEmpty);
  });

  test('a batch detection stays attached to its source photo', () async {
    final png = await realPng();
    final client = _BatchStubGemini(const [
      GeminiDetection(name: 'egg', confidence: 0.97, imageIndex: 2),
    ]);
    final service = GeminiAiService(
      client: client,
      quality: const _AcceptQuality(),
      connectivity: const _Probe(true),
    );

    final result = await service.detectIngredients([
      ScanImage(bytes: png, seed: 11),
      ScanImage(bytes: png, seed: 22),
    ]);

    expect(client.lastImages, hasLength(2));
    expect(result.ingredients.single.name, 'egg');
    expect(result.ingredients.single.sourceSeed, 22);
  });
}
