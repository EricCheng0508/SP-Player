import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

class _Store extends ComponentStore {
  _Store(String root) : super(rootOverride: root, bundledRootOverride: root);
  final installed = {
    ComponentKind.qwenAsrRuntime: true,
    ComponentKind.qwenAsrModel: true,
    ComponentKind.qwenAlignerModel: true,
  };
  final verified = <ComponentKind>[];
  @override
  bool isInstalled(ComponentSpec spec) => installed[spec.kind] == true;
  @override
  String? installedEntryPath(ComponentSpec spec) =>
      '$root/sp-qwen-asr-server.exe';
  @override
  Future<bool> verifyInstalled(ComponentSpec spec) async {
    verified.add(spec.kind);
    return isInstalled(spec);
  }
}

void main() {
  late Directory temporary;
  late _Store store;
  late QwenAsrService service;
  late MockClient client;
  late Future<http.Response> Function(http.Request) handler;
  var port = 19120;
  var aligned = false;
  var running = true;
  String? alignerError;
  var spawns = 0;
  var promotions = 0;
  final requests = <String>[];
  Map<String, dynamic> health() => {
    'engine': kQwenAsrEngine,
    'protocol': 1,
    'status': 'ok',
    'model_loaded': true,
    'model_dir': service.modelDir,
    'aligner_loaded': aligned,
    'aligner_loading': false,
    'aligner_dir': aligned ? service.alignerDir : null,
    'aligner_error': alignerError,
    'error': null,
  };
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('qwen-alignment-');
    store = _Store(temporary.path);
    spawns = promotions = 0;
    aligned = false;
    running = true;
    alignerError = null;
    requests.clear();
    client = MockClient((request) async {
      requests.add(request.url.path);
      return handler(request);
    });
    handler = (request) async {
      if (request.url.path == '/health') {
        return http.Response(jsonEncode(health()), running ? 200 : 404);
      }
      if (request.url.path == '/v1/models/aligner/ensure') {
        promotions++;
        aligned = true;
        return http.Response('{}', 202);
      }
      return http.Response('{}', 200);
    };
    service = QwenAsrService(
      store: store,
      client: client,
      port: port++,
      pollInterval: const Duration(milliseconds: 1),
      readinessTimeout: const Duration(seconds: 1),
      spawn: (exe, args, {workingDirectory}) async {
        expect(args, isNot(contains('--align-model')));
        spawns++;
        running = true;
        return true;
      },
    );
    service.activate();
  });
  tearDown(() async {
    client.close();
    await temporary.delete(recursive: true);
  });
  Matcher failure(String key) =>
      isA<QwenAsrFailure>().having((e) => e.messageKey, 'messageKey', key);

  test(
    'live readiness ignores missing aligner and independent load error',
    () async {
      store.installed[ComponentKind.qwenAlignerModel] = false;
      alignerError = 'bad aligner';
      final ready = await service.ensure(requireAlignment: false);
      expect(
        qwenAsrHealthIsReady(
          ready,
          modelDir: service.modelDir,
          alignerDir: 'other',
          requireAlignment: false,
        ),
        isTrue,
      );
      expect(qwenAsrHealthIsReady(ready), isFalse);
      expect(store.verified, isEmpty);
      expect(promotions, 0);
      await expectLater(
        service.ensure(),
        throwsA(failure('asrErrorQwenAlignerMissing')),
      );
      expect(await service.ensure(requireAlignment: false), isNotNull);
    },
  );

  test(
    'cold ASR-only startup is single-flight and never loads aligner',
    () async {
      running = false;
      final first = service.ensure(requireAlignment: false);
      final second = service.ensure(requireAlignment: false);
      expect(identical(first, second), isTrue);
      final result = await Future.wait([first, second]);
      expect(result.every((h) => h['model_loaded'] == true), isTrue);
      expect(spawns, 1);
      expect(promotions, 0);
      expect(requests, isNot(contains('/v1/shutdown')));
    },
  );

  test(
    'live-first promotion is same-process and weak calls do not wait on strong calls',
    () async {
      await service.ensure(requireAlignment: false);
      final gate = Completer<void>();
      final started = Completer<void>();
      handler = (request) async {
        if (request.url.path == '/health') {
          return http.Response(jsonEncode(health()), 200);
        }
        expect(request.url.path, '/v1/models/aligner/ensure');
        expect(request.headers['authorization'], 'Bearer ${service.token}');
        expect(jsonDecode(request.body)['model_dir'], service.alignerDir);
        promotions++;
        started.complete();
        await gate.future;
        aligned = true;
        return http.Response('{}', 202);
      };
      final first = service.ensure();
      final second = service.ensure();
      expect(identical(first, second), isTrue);
      await started.future;
      final live = await service
          .ensure(requireAlignment: false)
          .timeout(const Duration(milliseconds: 200));
      expect(live['aligner_loaded'], isFalse);
      gate.complete();
      expect((await first)['aligner_loaded'], isTrue);
      await second;
      expect(promotions, 1);
      expect(spawns, 0);
      expect(requests, isNot(contains('/v1/shutdown')));
    },
  );

  test('bad aligner reports strong failure while ASR stays ready', () async {
    handler = (request) async {
      if (request.url.path == '/health') {
        return http.Response(jsonEncode(health()), 200);
      }
      promotions++;
      alignerError = 'qwen_aligner_load_failed';
      return http.Response('{}', 202);
    };
    await expectLater(
      service.ensure(),
      throwsA(failure('asrErrorQwenLoadFailed')),
    );
    final live = await service.ensure(requireAlignment: false);
    expect(qwenAsrHealthIsReady(live, requireAlignment: false), isTrue);
    expect(spawns, 0);
  });

  test(
    'unsupported promotion fails explicitly without restart or fallback',
    () async {
      handler = (request) async => request.url.path == '/health'
          ? http.Response(jsonEncode(health()), 200)
          : http.Response('{}', 404);
      await expectLater(
        service.ensure(),
        throwsA(failure('asrErrorQwenLoadFailed')),
      );
      expect(
        qwenAsrHealthIsReady(
          await service.ensure(requireAlignment: false),
          requireAlignment: false,
        ),
        isTrue,
      );
      expect(spawns, 0);
    },
  );
}
