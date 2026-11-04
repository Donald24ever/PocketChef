import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pocketchef_ai/data/services/gemini_service.dart';

void main() {
  Future<List<GeminiDetection>> generate(
    GeminiService service, {
    String reply = '{"ingredients":[{"name":"egg","confidence":0.9}]}',
  }) {
    return service.detectIngredients(imageBytes: const [1, 2, 3], mimeType: 'image/jpeg');
  }

  GeminiService serviceWith(
    MockClient client, {
    Duration timeout = const Duration(seconds: 90),
  }) {
    return GeminiService(client: client, configured: true, timeout: timeout);
  }

  GeminiService okService(String reply) {
    return serviceWith(
      MockClient((request) async {
        expect(request.url.host, 'generativelanguage.googleapis.com');
        expect(request.headers['x-goog-api-key'], isNotNull);
        expect(jsonDecode(request.body)['contents'], isA<List<Object?>>());
        final envelope = {
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': reply},
                ],
              },
            },
          ],
        };
        return http.Response(
          jsonEncode(envelope),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  }

  test('a 200 with a valid JSON body parses detections', () async {
    final service = okService('{"ingredients":[{"name":"egg","confidence":0.9}]}');
    final reply = await generate(service);
    expect(reply, contains(predicate((GeminiDetection d) => d.name == 'egg')));
  });

  test('a 200 whose model reply is not JSON yields no detections', () async {
    final service = okService('not json at all');
    final reply = await generate(service);
    expect(reply, isEmpty);
  });

  test('a 200 with a malformed HTTP body is an invalid response', () async {
    final service = serviceWith(
      MockClient((_) async => http.Response('definitely not json', 200)),
    );
    expect(
      () => generate(service),
      throwsA(isA<GeminiException>()
          .having((e) => e.kind, 'kind', GeminiFailureKind.invalidResponse)),
    );
  });

  test('when the key is missing the failure is notConfigured', () async {
    final service = GeminiService(client: MockClient((_) async => http.Response('', 200)));
    expect(
      () => generate(service),
      throwsA(isA<GeminiException>()
          .having((e) => e.kind, 'kind', GeminiFailureKind.notConfigured)),
    );
  });

  for (final (status, kind) in [
    (403, GeminiFailureKind.auth),
    (401, GeminiFailureKind.auth),
    (429, GeminiFailureKind.rateLimited),
    (500, GeminiFailureKind.server),
    (503, GeminiFailureKind.server),
    (400, GeminiFailureKind.badRequest),
    (404, GeminiFailureKind.badRequest),
    (302, GeminiFailureKind.invalidResponse),
  ]) {
    test('HTTP $status maps to ${kind.name}', () async {
      final service = serviceWith(
        MockClient((_) async => http.Response('nope', status)),
      );
      expect(
        () => generate(service),
        throwsA(isA<GeminiException>()
            .having((e) => e.kind, 'kind', kind)),
      );
    });
  }

  test('a transport failure maps to network', () async {
    final service = serviceWith(
      MockClient(
        (_) async => throw http.ClientException('Connection refused'),
      ),
    );
    expect(
      () => generate(service),
      throwsA(isA<GeminiException>()
          .having((e) => e.kind, 'kind', GeminiFailureKind.network)),
    );
  });

  test('a request that outlives the timeout maps to timeout', () async {
    final service = serviceWith(
      MockClient(
        (_) async {
          await Future<void>.delayed(const Duration(seconds: 2));
          return http.Response('slow', 200);
        },
      ),
      timeout: const Duration(milliseconds: 50),
    );
    expect(
      () => generate(service),
      throwsA(isA<GeminiException>()
          .having((e) => e.kind, 'kind', GeminiFailureKind.timeout)),
    );
  });
}