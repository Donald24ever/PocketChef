import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../../core/utils/pipeline_log.dart';
import '../models/scan.dart';

/// Why a Gemini request could not complete — the scanner maps each kind to an
/// accurate, user-safe message.
enum GeminiFailureKind {
  /// No API key was baked into the build.
  notConfigured,

  /// The request never reached Gemini (DNS, TLS, socket, proxy, …).
  network,

  /// Gemini accepted the connection but took too long.
  timeout,

  /// The key was rejected (401/403).
  auth,

  /// The request itself was invalid (400/404) — e.g. an unreadable image.
  badRequest,

  /// The quota is exhausted for now (429).
  rateLimited,

  /// Gemini is down or degraded (5xx).
  server,

  /// A reply came back but could not be read.
  invalidResponse,
}

/// Thrown when the Gemini backend cannot satisfy a request. The [kind] lets the
/// caller pick an honest user message instead of blaming the network blindly.
class GeminiException implements Exception {
  const GeminiException(this.kind, this.message);

  final GeminiFailureKind kind;
  final String message;

  @override
  String toString() => 'GeminiException(${kind.name}): $message';
}

/// One ingredient the model believes it can see, with a confidence score and
/// (when it could localise it) a bounding box.
class GeminiDetection {
  const GeminiDetection({
    required this.name,
    required this.confidence,
    this.box,
  });

  final String name;
  final double confidence;
  final NormalizedBox? box;
}

/// Thin client over the Gemini REST API.
///
/// When [AppConfig.geminiProxyUrl] is set, requests go through that backend,
/// authenticated with a Firebase ID token from [idToken]; the Gemini key lives
/// server-side. Otherwise the key is read from [AppConfig] (a `--dart-define`
/// value) and sent in the `x-goog-api-key` header, so it never appears in a URL
/// or a log line.
class GeminiService {
  GeminiService({
    http.Client? client,
    bool? configured,
    this.idToken,
    this.timeout = _defaultTimeout,
  }) : _client = client ?? http.Client(),
       configured = configured ?? AppConfig.hasGeminiBackend;

  final http.Client _client;

  /// Supplies the Firebase ID token when calls are routed through the proxy.
  /// Ignored on the direct path, where the key itself authenticates.
  final Future<String?> Function()? idToken;

  /// Whether this build carries a usable key. Injectably false in tests.
  final bool configured;

  /// How long to wait for Gemini before treating the request as failed.
  final Duration timeout;

  static const Duration _defaultTimeout = Duration(seconds: 90);

  static const String _host = 'https://generativelanguage.googleapis.com';

  static const String _detectPrompt = '''
You are a careful kitchen assistant performing visual ingredient detection on a
photo of a fridge, cupboard, shelf, shopping basket or kitchen counter.

Rules:
- List every edible cooking ingredient you can actually see. Find them all, not
  just the biggest or most obvious one.
- Only list ingredients that are visibly present in this image.
- Never guess or invent ingredients that are not there.
- Never infer ingredients that are hidden inside closed containers, packets,
  cartons, jars or drawers. If you cannot see the food itself, do not list it.
- Furniture, electronics, people, pets, text and packaging are not ingredients.
- confidence is your certainty the ingredient is genuinely present, from 0.0 (a
  guess) to 1.0 (certain). Be honest: if you are unsure, use a low value.
- If no cooking ingredient is clearly visible, return an empty list.

For each ingredient also return its bounding box as "box": [ymin, xmin, ymax,
xmax], with each value normalised between 0 and 1 relative to the whole image
(0,0 is the top-left corner).

Reply with JSON only, matching exactly:
{"ingredients":[{"name":"<lowercase ingredient name>","confidence":<0.0-1.0>,"box":[<ymin>,<xmin>,<ymax>,<xmax>]}]}''';

  bool get isConfigured => configured;

  /// Detects the ingredients visible in an image with a per-ingredient
  /// confidence score. Returns an empty list when nothing is clearly visible,
  /// so a bad photo can never invent ingredients.
  Future<List<GeminiDetection>> detectIngredients({
    required List<int> imageBytes,
    required String mimeType,
  }) async {
    final text = await _generate([
      {'text': _detectPrompt},
      {
        'inline_data': {
          'mime_type': mimeType,
          'data': base64Encode(imageBytes),
        },
      },
    ], json: true);

    return parseDetections(text);
  }

  /// Parses the model's JSON reply into detections.
  ///
  /// Tolerant by design: it accepts the documented `{"ingredients": [...]}`
  /// shape or a bare list, reads a `box`/`box_2d` array whether the model gave
  /// normalised fractions or Gemini's 0–1000 integers, and silently drops
  /// anything that does not resolve to a real ingredient name.
  @visibleForTesting
  List<GeminiDetection> parseDetections(String text) {
    if (text.isEmpty) return const [];
    final dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const [];
    }

    final List<dynamic> raw = switch (decoded) {
      {'ingredients': final List<dynamic> list} => list,
      final List<dynamic> list => list,
      _ => const [],
    };

    final detections = <GeminiDetection>[];
    for (final item in raw) {
      if (item is Map) {
        final name = (item['name'] ?? '').toString().trim().toLowerCase();
        if (name.isEmpty) continue;
        detections.add(
          GeminiDetection(
            name: name,
            confidence: _readConfidence(item['confidence']),
            box: _parseBox(item['box'] ?? item['box_2d']),
          ),
        );
      }
    }
    return detections;
  }

  /// Reads a confidence score, tolerating a non-numeric value. The model
  /// occasionally misaligns a field and sends the box array where the score
  /// belongs; treating that as 0 rejects the one bad item instead of throwing
  /// and aborting the entire detection pass.
  double _readConfidence(Object? raw) =>
      raw is num ? raw.toDouble().clamp(0.0, 1.0) : 0;

  /// Reads a `[ymin, xmin, ymax, xmax]` box, scaling it to 0–1 when the model
  /// replied with integer coordinates (Gemini's 0–1000 convention).
  NormalizedBox? _parseBox(Object? raw) {
    if (raw is! List || raw.length < 4) return null;
    final values = <double>[];
    for (final value in raw.take(4)) {
      if (value is! num) return null;
      values.add(value.toDouble());
    }
    final largest = values.reduce(math.max);
    final scale = largest > 1.001 ? 1000.0 : 1.0;
    final ymin = values[0] / scale;
    final xmin = values[1] / scale;
    final ymax = values[2] / scale;
    final xmax = values[3] / scale;
    final box = NormalizedBox.fromLtrb(
      xmin.clamp(0.0, 1.0),
      ymin.clamp(0.0, 1.0),
      xmax.clamp(0.0, 1.0),
      ymax.clamp(0.0, 1.0),
    );
    return box.isValid ? box : null;
  }

  /// Generates recipe text from a free-form prompt.
  Future<String> generateRecipe({required String prompt}) {
    return _generate([
      {'text': prompt},
    ]);
  }

  /// Generates a structured meal-plan answer (JSON) from [prompt].
  Future<String> generateMealPlan({required String prompt}) {
    return _generate([
      {'text': prompt},
    ]);
  }

  Future<String> _generate(
    List<Map<String, Object>> parts, {
    bool json = false,
  }) async {
    if (!isConfigured) {
      throw const GeminiException(
        GeminiFailureKind.notConfigured,
        'Gemini API key is not configured.',
      );
    }

    final useProxy = AppConfig.hasGeminiProxy;
    final uri = useProxy
        ? Uri.parse(
            AppConfig.geminiProxyUrl,
          ).replace(queryParameters: {'model': AppConfig.geminiModel})
        : Uri.parse(
            '$_host/v1beta/models/${AppConfig.geminiModel}:generateContent',
          );

    final headers = <String, String>{'Content-Type': 'application/json'};
    if (useProxy) {
      // The proxy authenticates the caller with a Firebase ID token and holds
      // the Gemini key server-side.
      final token = await idToken?.call();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    } else {
      headers['x-goog-api-key'] = AppConfig.geminiApiKey;
    }

    final http.Response response;
    final stopwatch = Stopwatch()..start();
    try {
      response = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'contents': [
                {'parts': parts},
              ],
              if (json)
                'generationConfig': {
                  'response_mime_type': 'application/json',
                  'temperature': 0,
                },
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      stopwatch.stop();
      PipelineLog.failure('api.request', 'timeout',
          fields: {'ms': stopwatch.elapsedMilliseconds});
      throw const GeminiException(
        GeminiFailureKind.timeout,
        'Ingredient detection took too long. Please try again.',
      );
    } on SocketException catch (error, stack) {
      stopwatch.stop();
      PipelineLog.failure('api.request', error, stack: stack,
          fields: {'ms': stopwatch.elapsedMilliseconds}, reported: true);
      throw const GeminiException(
        GeminiFailureKind.network,
        'Could not reach the ingredient detection service.',
      );
    } on http.ClientException catch (error, stack) {
      stopwatch.stop();
      PipelineLog.failure('api.request', error, stack: stack,
          fields: {'ms': stopwatch.elapsedMilliseconds}, reported: true);
      throw const GeminiException(
        GeminiFailureKind.network,
        'Could not reach the ingredient detection service.',
      );
    }
    stopwatch.stop();

    if (response.statusCode != 200) {
      final kind = _kindForStatus(response.statusCode);
      PipelineLog.failure(
        'api.response',
        'unexpected status ${response.statusCode} (${kind.name})',
        fields: {'bytes': response.bodyBytes.length},
      );
      throw GeminiException(
        kind,
        'Gemini request failed with status ${response.statusCode}.',
      );
    }

    PipelineLog.step('api.response', 'ok', {
      'bytes': response.bodyBytes.length,
      'ms': stopwatch.elapsedMilliseconds,
    });

    try {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      return _extractText(decoded);
    } catch (error, stack) {
PipelineLog.failure('api.parse', error, stack: stack,
        fields: {'bytes': response.bodyBytes.length}, reported: true);
      throw const GeminiException(
        GeminiFailureKind.invalidResponse,
        'The ingredient detection reply could not be read.',
      );
    }
  }

  /// Maps an HTTP status to the failure kind the scanner can act on.
  GeminiFailureKind _kindForStatus(int status) => switch (status) {
    401 || 403 => GeminiFailureKind.auth,
    429 => GeminiFailureKind.rateLimited,
    >= 500 && <= 599 => GeminiFailureKind.server,
    400 || 404 => GeminiFailureKind.badRequest,
    _ => GeminiFailureKind.invalidResponse,
  };

  String _extractText(Map<String, dynamic> json) {
    final candidates = json['candidates'];
    if (candidates is! List || candidates.isEmpty) return '';

    final content = (candidates.first as Map<String, dynamic>)['content'];
    if (content is! Map<String, dynamic>) return '';

    final parts = content['parts'];
    if (parts is! List || parts.isEmpty) return '';

    final text = (parts.first as Map<String, dynamic>)['text'];
    return text is String ? text.trim() : '';
  }

  void dispose() => _client.close();
}