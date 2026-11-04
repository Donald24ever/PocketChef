import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/data/services/image_input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Builds a real, decodable 16×16 PNG.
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

  Uint8List corruptPng(Uint8List png) {
    final broken = Uint8List.fromList(png);
    broken[12] ^= 0xFF; // Keep the PNG magic, break the frame data.
    return broken;
  }

  group('ImageInputValidator.prepare', () {
    const validator = ImageInputValidator();

    test('rejects an empty file as an unprocessable photo', () async {
      final (prepared, failure) = await validator.prepare(Uint8List(0));
      expect(prepared, isNull);
      expect(failure, ScanIssue.photoInvalid);
    });

    test('rejects a corrupt file as an unprocessable photo', () async {
      final png = await realPng();
      final (prepared, failure) = await validator.prepare(corruptPng(png));
      expect(prepared, isNull);
      expect(failure, ScanIssue.photoInvalid);
    });

    test('rejects a payload that is not an image at all', () async {
      final notAnImage = Uint8List.fromList(
        List<int>.generate(64, (i) => i + 33),
      );
      final (prepared, failure) = await validator.prepare(notAnImage);
      expect(prepared, isNull);
      expect(failure, ScanIssue.photoInvalid);
    });

    test('rejects a file above the size ceiling as too large', () async {
      final png = await realPng();
      const tiny = ImageInputValidator(maxBytes: 10);
      final (prepared, failure) = await tiny.prepare(png);
      expect(prepared, isNull);
      expect(failure, ScanIssue.photoTooLarge);
    });

    test('a valid PNG passes through with its real mime type', () async {
      final png = await realPng();
      final (prepared, failure) = await validator.prepare(png);
      expect(failure, isNull);
      expect(prepared, isNotNull);
      expect(prepared!.mimeType, 'image/png');
      expect(prepared.bytes, same(png));
    });

    test('a valid PNG reports usable dimensions', () async {
      final png = await realPng();
      final (prepared, _) = await validator.prepare(png);
      expect(prepared!.width, greaterThan(0));
      expect(prepared.height, greaterThan(0));
    });
  });
}