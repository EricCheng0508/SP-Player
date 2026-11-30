import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';

import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/data/qwen_live_asr.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';

/// Drives the real client against a scripted sidecar: verifies the PCM push,
/// state polling, line commit and stop flush without native weights.
void main() {
  late HttpServer server;
  late QwenAsrService service;
  late Directory root;
  var audioBytes = 0;
  var stopRequests = 0;
  var stable = '';
  var finalText = '';

  setUp(() async {
    audioBytes = 0;
    stopRequests = 0;
    stable = '';
    finalText = '';
    root = await Directory.systemTemp.createTemp('qwen-live-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      switch (path) {
        case '/v1/live/start':
          await utf8.decoder.bind(request).join();
          request.response
            ..statusCode = 200
            ..write(jsonEncode({'active': true}));
        case '/v1/live/audio':
          final body = await request.fold<BytesBuilder>(
            BytesBuilder(),
            (builder, chunk) => builder..add(chunk),
          );
          audioBytes += body.length;
          request.response
            ..statusCode = 202
            ..write(jsonEncode({'queued': true}));
        case '/v1/live/state':
          request.response
            ..statusCode = 200
            ..write(
              jsonEncode({
                'active': true,
                'revision': 1,
                'stable': stable,
                'partial': '',
                'error': null,
              }),
            );
        case '/v1/live/stop':
          stopRequests++;
          request.response
            ..statusCode = 200
            ..write(
              jsonEncode({'active': false, 'text': finalText, 'error': null}),
            );
        default:
          request.response.statusCode = 404;
      }
      await request.response.close();
    });
    service = QwenAsrService(
      store: ComponentStore(rootOverride: root.path),
      client: IOClient(HttpClient()),
      port: server.port,
      spawn: (exe, args, {workingDirectory}) async => true,
    );
  });

  tearDown(() async {
    server.close(force: true);
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Uint8List silence(int millis) => Uint8List(16000 * 2 * millis ~/ 1000);

  test(
    'pushes PCM, commits a sentence and flushes the tail on finish',
    () async {
      final partials = <String>[];
      final finals = <String>[];
      final engine = await QwenLiveAsr.tryCreate(
        service: service,
        langTag: 'en',
        onPartial: partials.add,
        onFinal: finals.add,
        onFatal: (error) => fail('unexpected fatal: $error'),
      );
      expect(engine, isNotNull);

      engine!.feedPcm(silence(200));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(audioBytes, greaterThan(0));

      stable = 'Hello there.';
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(finals, ['Hello there.']);

      stable = 'Hello there.A new sentence';
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(partials.last, 'A new sentence');

      engine.finish();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(finals, ['Hello there.', 'A new sentence']);
      expect(stopRequests, 1);

      engine.close();
    },
  );

  test(
    'an unavailable session start returns null instead of throwing',
    () async {
      server.close(force: true);
      final engine = await QwenLiveAsr.tryCreate(
        service: service,
        onPartial: (_) {},
        onFinal: (_) {},
        onFatal: (_) {},
      );
      expect(engine, isNull);
    },
  );
}
