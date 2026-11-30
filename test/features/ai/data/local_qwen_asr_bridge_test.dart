import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:enjoy_player/features/ai/data/local_qwen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_request.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/asr/domain/asr_timeline_builder.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

class _Store extends ComponentStore {
  _Store() : super(rootOverride: 'qwen-bridge-fixture');
  final installed = <ComponentKind, bool>{
    ComponentKind.qwenAsrRuntime: true,
    ComponentKind.qwenAsrModel: true,
    ComponentKind.qwenAlignerModel: true,
  };
  final verified = <ComponentKind>[];
  @override
  bool isInstalled(ComponentSpec spec) => installed[spec.kind] == true;
  @override
  String? installedEntryPath(ComponentSpec spec) => 'sp-qwen-asr-server.exe';
  @override
  Future<bool> verifyInstalled(ComponentSpec spec) async {
    verified.add(spec.kind);
    installed[spec.kind] = true;
    return true;
  }
}

Map<String, dynamic> _response() => {
  'engine': kQwenAsrEngine,
  'alignment': kQwenAlignmentEngine,
  'text': 'Hello world.',
  'transcriptionInfo': {'duration': 30.0, 'language': 'en'},
  'segments': [
    {
      'start': 28.1,
      'end': 29.7,
      'text': 'Hello world.',
      'words': [
        {'word': 'Hello', 'start': 28.1, 'end': 28.4},
        {'word': 'world.', 'start': 28.6, 'end': 29.7},
      ],
    },
  ],
};

void main() {
  late _Store store;
  late QwenAsrService service;
  late MockClient client;
  late Future<http.Response> Function(http.Request) handler;
  Map<String, dynamic> health() => {
    'engine': kQwenAsrEngine,
    'protocol': 1,
    'status': 'ok',
    'model_loaded': true,
    'aligner_loaded': true,
    'model_dir': service.modelDir,
    'aligner_dir': service.alignerDir,
    'asr_device': 'GPU',
    'aligner_device': 'GPU',
    'error': null,
  };
  setUp(() {
    store = _Store();
    client = MockClient((request) => handler(request));
    service = QwenAsrService(store: store, client: client);
    service.activate();
    handler = (request) async => http.Response(
      jsonEncode(request.url.path == '/health' ? health() : _response()),
      200,
    );
  });
  tearDown(() => client.close());
  LocalQwenAsrCapability capability() =>
      LocalQwenAsrCapability(resolveService: () async => service);
  Matcher failure(String key) => isA<QwenAsrFailure>().having(
    (error) => error.messageKey,
    'messageKey',
    key,
  );
  final request = AsrRequest(
    filename: 'test.wav',
    audioBytes: Uint8List.fromList([1, 2, 3]),
  );

  test(
    'requires actual engine, protocol, both loaded models and exact directories',
    () {
      final ready = health();
      expect(
        qwenAsrHealthIsReady(
          ready,
          modelDir: service.modelDir,
          alignerDir: service.alignerDir,
        ),
        isTrue,
      );
      for (final key in [
        'engine',
        'protocol',
        'model_loaded',
        'aligner_loaded',
      ]) {
        expect(qwenAsrHealthIsReady({...ready, key: null}), isFalse);
      }
      expect(qwenAsrHealthIsReady(ready, modelDir: 'other-model'), isFalse);
      expect(qwenAsrHealthIsReady(ready, alignerDir: 'other-aligner'), isFalse);
      expect(qwenAsrHealthIsReady({...ready, 'error': 'failed'}), isFalse);
    },
  );

  test(
    'authenticates transcription and preserves real nonuniform word spans with offsets',
    () async {
      String? requestId;
      handler = (req) async {
        expect(req.headers['authorization'], 'Bearer ${service.token}');
        if (req.url.path == '/health')
          return http.Response(jsonEncode(health()), 200);
        expect(req.url.path, '/v1/audio/transcriptions');
        requestId = req.headers['x-sp-request-id'];
        expect(requestId, matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(req.body, contains('qwen3-asr-1.7b'));
        return http.Response(jsonEncode(_response()), 200);
      };
      final result = await capability().transcribe(request);
      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 30000,
      );
      expect(requestId, isNotNull);
      expect(lines.single.startMs, 28100);
      expect(lines.single.durationMs, 1600);
      expect(lines.single.timeline!.map((w) => w.startMs), [0, 500]);
      expect(lines.single.timeline!.map((w) => w.durationMs), [300, 1100]);
    },
  );

  test(
    'rejects pure text, wrong identity and malformed native words',
    () async {
      final invalid = [
        {..._response(), 'segments': null},
        {..._response(), 'alignment': 'other'},
        {..._response(), 'engine': 'whisper'},
        {..._response(), 'segments': 'malformed'},
      ];
      for (final response in invalid) {
        handler = (req) async => http.Response(
          jsonEncode(req.url.path == '/health' ? health() : response),
          200,
        );
        await expectLater(
          capability().transcribe(request),
          throwsA(failure('asrErrorQwenAlignment')),
        );
      }
    },
  );

  test(
    'rejects invalid times before timeline persistence and never invents Qwen timings',
    () {
      for (final span in [
        (-0.1, 0.2),
        (1.0, 1.0),
        (2.0, 1.0),
        (double.nan, 2.0),
        (0.0, double.infinity),
        (0.0, 0.0001),
      ]) {
        final result = AsrResult(
          text: 'word',
          engine: kQwenAsrEngine,
          alignment: kQwenAlignmentEngine,
          segments: [
            AsrSegment(
              start: 0,
              end: 3,
              text: 'word',
              words: [AsrWord(word: 'word', start: span.$1, end: span.$2)],
            ),
          ],
        );
        expect(
          () => buildAsrTranscriptLines(result: result, mediaDurationMs: 3000),
          throwsFormatException,
        );
      }
      expect(
        () => buildAsrTranscriptLines(
          result: const AsrResult(
            text: 'word',
            engine: kQwenAsrEngine,
            alignment: kQwenAlignmentEngine,
          ),
          mediaDurationMs: 3000,
        ),
        throwsFormatException,
      );
      expect(
        buildAsrTranscriptLines(
          result: const AsrResult(text: 'cloud text'),
          mediaDurationMs: 3000,
        ).single.timeline,
        isNull,
      );
    },
  );

  test('maps native concurrent protection without switching engines', () async {
    handler = (req) async => req.url.path == '/health'
        ? http.Response(jsonEncode(health()), 200)
        : http.Response('{"error":"busy"}', 409);
    await expectLater(
      capability().transcribe(request),
      throwsA(failure('asrErrorQwenBusy')),
    );
  });

  test(
    'reports only matching task progress and cancellation uses the same ID',
    () async {
      final response = Completer<http.Response>();
      String? requestId;
      String? cancelledId;
      var cancelled = false;
      final phases = <(String, int)>[];
      final progressSeen = Completer<void>();
      handler = (req) async {
        if (req.url.path == '/health')
          return http.Response(jsonEncode(health()), 200);
        if (req.url.path == '/v1/audio/transcriptions') {
          requestId = req.headers['x-sp-request-id'];
          return response.future;
        }
        if (req.url.path == '/v1/cancel') {
          cancelledId = req.headers['x-sp-request-id'];
          return http.Response('{}', 200);
        }
        return http.Response(
          jsonEncode({
            'job_id': requestId,
            'busy': true,
            'stage': 'align',
            'percent': 43,
          }),
          200,
        );
      };
      final operation = capability().transcribe(
        AsrRequest(
          filename: 'test.wav',
          audioBytes: Uint8List.fromList([1]),
          shouldCancel: () => cancelled,
          onLocalProgress: (stage, percent) {
            phases.add((stage, percent));
            if (!progressSeen.isCompleted) progressSeen.complete();
          },
        ),
      );
      await progressSeen.future.timeout(const Duration(seconds: 3));
      expect(phases, contains(('align', 43)));
      cancelled = true;
      await expectLater(operation, throwsA(failure('asrStatusCancelled')));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cancelledId, requestId);
      response.complete(http.Response(jsonEncode(_response()), 200));
    },
  );

  test('native invalid word timing maps to alignment failure', () async {
    handler = (req) async => req.url.path == '/health'
        ? http.Response(jsonEncode(health()), 200)
        : http.Response('{"error":{"message":"invalid_word_duration"}}', 422);
    await expectLater(
      capability().transcribe(request),
      throwsA(failure('asrErrorQwenAlignment')),
    );
  });

  test('progress ignores a stale task ID and nonfinite percentages', () async {
    handler = (_) async => http.Response(
      jsonEncode({
        'job_id': 'older-job',
        'busy': true,
        'stage': 'asr',
        'percent': 90,
      }),
      200,
    );
    expect(await service.progress('current-job'), isNull);
    expect(
      parseQwenAsrProgressEvent({'stage': 'asr', 'percent': double.nan}),
      isNull,
    );
    expect(
      parseQwenAsrProgressEvent({'stage': 'asr', 'percent': double.infinity}),
      isNull,
    );
  });

  test(
    'configured directory changes invalidate an old service instead of fallback',
    () async {
      final next = QwenAsrService(
        store: ComponentStore(rootOverride: 'new-root'),
        client: client,
      );
      next.activate();
      await expectLater(
        service.ensure(),
        throwsA(failure('asrErrorQwenChanged')),
      );
    },
  );

  test(
    'verified existing files refresh the cached component installation state',
    () async {
      store.installed[ComponentKind.qwenAsrModel] = false;
      store.installed[ComponentKind.qwenAlignerModel] = false;
      final container = ProviderContainer(
        overrides: [
          componentStoreProvider.overrideWithValue(store),
          qwenAsrServiceProvider.overrideWith((_) async => service),
        ],
      );
      addTearDown(container.dispose);
      expect(
        container.read(componentInstalledProvider)[ComponentKind.qwenAsrModel],
        isFalse,
      );
      final subscription = container.listen(
        qwenAsrReadinessProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (container.read(qwenAsrReadinessProvider).asData?.value.isReady !=
              true &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        container.read(componentInstalledProvider)[ComponentKind.qwenAsrModel],
        isTrue,
      );
      expect(
        container.read(
          componentInstalledProvider,
        )[ComponentKind.qwenAlignerModel],
        isTrue,
      );
      expect(
        container.read(qwenAsrReadinessProvider).asData?.value.isReady,
        isTrue,
      );
      expect(store.verified, [
        ComponentKind.qwenAsrModel,
        ComponentKind.qwenAlignerModel,
      ]);
    },
  );
  test(
    'repairs a zero-length native word instead of failing the job',
    () async {
      handler = (req) async => http.Response(
        jsonEncode(
          req.url.path == '/health'
              ? health()
              : {
                  ..._response(),
                  'segments': [
                    {
                      'start': 0,
                      'end': 1,
                      'text': 'word',
                      'words': [
                        {'word': 'word', 'start': 0, 'end': 0},
                      ],
                    },
                  ],
                },
        ),
        200,
      );

      final result = await capability().transcribe(request);
      final words = result.segments!.single.words!;
      expect(words, hasLength(1));
      expect(words.single.end, greaterThan(words.single.start));
    },
  );
}
