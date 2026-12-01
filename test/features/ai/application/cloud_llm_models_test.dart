import 'dart:convert';

import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'OpenAI lists models with bearer auth at the canonical proxy path',
    () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.toString(), 'http://127.0.0.1:3425/proxy/v1/models');
        expect(request.headers['Authorization'], 'Bearer fixture-key');
        expect(request.headers['x-api-key'], isNull);
        expect(request.headers['x-goog-api-key'], isNull);
        return http.Response(
          '{"data":[{"id":"z-model"},{"id":"a-model"},{"id":"z-model"}]}',
          200,
        );
      });
      final models = await fetchCloudLlmModels(
        client: client,
        endpoint: '127.0.0.1:3425/proxy/v1/',
        apiSpec: LlmApiSpec.openAiCompatible,
        apiKey: ' fixture-key ',
      );
      expect(models, ['a-model', 'z-model']);
    },
  );

  test('proxy query parameters survive model-path joining', () async {
    await fetchCloudLlmModels(
      client: MockClient((request) async {
        expect(request.url.path, '/proxy/v1/models');
        expect(request.url.queryParameters, {'tenant': 'fixture'});
        return http.Response('{"data":[{"id":"proxy-model"}]}', 200);
      }),
      endpoint: 'https://proxy.invalid/proxy/v1/?tenant=fixture',
      apiSpec: LlmApiSpec.openAiCompatible,
      apiKey: 'fixture-key',
    );
  });

  test(
    'Anthropic lists and paginates models with API key and version',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.url.path, '/proxy/v1/models');
        expect(request.url.host, 'anthropic.invalid');
        expect(request.headers['x-api-key'], 'fixture-key');
        expect(request.headers['anthropic-version'], '2023-06-01');
        expect(request.headers['Authorization'], isNull);
        if (requests == 1) {
          expect(request.url.query, isEmpty);
          return http.Response(
            '{"data":[{"id":"claude-b"}],"has_more":true,"last_id":"claude-b"}',
            200,
          );
        }
        expect(request.url.queryParameters['after_id'], 'claude-b');
        return http.Response(
          '{"data":[{"id":"claude-a"}],"has_more":false}',
          200,
        );
      });
      expect(
        await fetchCloudLlmModels(
          client: client,
          endpoint: 'https://anthropic.invalid/proxy/v1',
          apiSpec: LlmApiSpec.anthropicCompatible,
          apiKey: 'fixture-key',
        ),
        ['claude-a', 'claude-b'],
      );
      expect(requests, 2);
    },
  );

  test(
    'Google lists chat models with Google auth and strips resource prefixes',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.url.host, 'generativelanguage.googleapis.com');
        expect(request.url.path, '/v1beta/models');
        expect(request.headers['x-goog-api-key'], 'fixture-key');
        expect(request.headers['Authorization'], isNull);
        expect(request.headers['x-api-key'], isNull);
        expect(request.url.queryParameters['key'], isNull);
        if (requests == 1) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-b',
                  'supportedGenerationMethods': ['generateContent'],
                },
                {
                  'name': 'models/embedding',
                  'supportedGenerationMethods': ['embedContent'],
                },
              ],
              'nextPageToken': 'page-two',
            }),
            200,
          );
        }
        expect(request.url.queryParameters['pageToken'], 'page-two');
        return http.Response(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-a',
                'supportedGenerationMethods': ['generateContent'],
              },
            ],
          }),
          200,
        );
      });
      expect(
        await fetchCloudLlmModels(
          client: client,
          endpoint: 'https://generativelanguage.googleapis.com/v1beta/',
          apiSpec: LlmApiSpec.googleCompatible,
          apiKey: 'fixture-key',
        ),
        ['gemini-a', 'gemini-b'],
      );
      expect(requests, 2);
    },
  );

  for (final spec in LlmApiSpec.values) {
    test(
      '${spec.name} unsupported listing never falls back to another protocol',
      () async {
        var requests = 0;
        await expectLater(
          fetchCloudLlmModels(
            client: MockClient((_) async {
              requests++;
              return http.Response('unsupported', 404);
            }),
            endpoint: 'https://proxy.invalid/v1',
            apiSpec: spec,
            apiKey: 'fixture-key',
          ),
          throwsUnsupportedError,
        );
        expect(requests, 1);
      },
    );
  }

  test(
    'deployment endpoints explicitly reject listing without any request',
    () async {
      await expectLater(
        fetchCloudLlmModels(
          client: MockClient((_) async => fail('must not request models')),
          endpoint: 'https://azure.invalid/openai/deployments/fixture',
          apiSpec: LlmApiSpec.openAiCompatible,
          apiKey: 'fixture-key',
        ),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'HTTP errors expose only the status code, not response secrets',
    () async {
      await expectLater(
        fetchCloudLlmModels(
          client: MockClient(
            (_) async => http.Response('fixture-sensitive-response', 401),
          ),
          endpoint: 'https://proxy.invalid/v1',
          apiSpec: LlmApiSpec.anthropicCompatible,
          apiKey: 'fixture-key',
        ),
        throwsA(
          isA<CloudLlmModelHttpException>().having(
            (error) => error.statusCode,
            'statusCode',
            401,
          ),
        ),
      );
    },
  );

  test('malformed model payloads are rejected', () async {
    await expectLater(
      fetchCloudLlmModels(
        client: MockClient(
          (_) async => http.Response('{"error":"unexpected"}', 200),
        ),
        endpoint: 'https://proxy.invalid/v1',
        apiSpec: LlmApiSpec.openAiCompatible,
        apiKey: 'fixture-key',
      ),
      throwsFormatException,
    );
  });

  test('cancelled pagination makes no additional request', () async {
    var current = true;
    var requests = 0;
    final models = await fetchCloudLlmModels(
      client: MockClient((_) async {
        requests++;
        current = false;
        return http.Response(
          '{"data":[{"id":"old-model"}],"has_more":true,"last_id":"old-model"}',
          200,
        );
      }),
      endpoint: 'https://proxy.invalid/v1',
      apiSpec: LlmApiSpec.anthropicCompatible,
      apiKey: 'fixture-key',
      isCurrent: () => current,
    );
    expect(models, isEmpty);
    expect(requests, 1);
  });
}
