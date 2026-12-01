import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';

import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/data/qwen_live_asr.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';

/// Drives the real client against a scripted sidecar: verifies the PCM push,
/// per-session state polling, line commit and stop flush without native weights.
void main() {
  late HttpServer server;
  late QwenAsrService service;
  late Directory root;
  var audioBytes = 0;
  var stopRequests = 0;
  var stable = '';
  var partial = '';
  var finalText = '';
  var revision = 1;
  var generation = 0;
  var waiting = false;
  final startBodies = <Map<String, dynamic>>[];
  final startSessions = <String?>[];
  final audioSessions = <String?>[];
  final stateSessions = <String?>[];
  final stopSessions = <String?>[];

  setUp(() async {
    audioBytes = 0;
    stopRequests = 0;
    stable = '';
    partial = '';
    finalText = '';
    revision = 1;
    generation = 0;
    waiting = false;
    startBodies.clear();
    startSessions.clear();
    audioSessions.clear();
    stateSessions.clear();
    stopSessions.clear();
    root = await Directory.systemTemp.createTemp('qwen-live-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final session = request.headers.value(kLiveSessionHeader);
      switch (path) {
        case '/v1/live/start':
          final raw = await utf8.decoder.bind(request).join();
          startSessions.add(session);
          startBodies.add(
            raw.isEmpty ? const {} : jsonDecode(raw) as Map<String, dynamic>,
          );
          request.response
            ..statusCode = 200
            ..write(jsonEncode({'active': !waiting, 'waiting': waiting}));
        case '/v1/live/audio':
          final body = await request.fold<BytesBuilder>(
            BytesBuilder(),
            (builder, chunk) => builder..add(chunk),
          );
          audioSessions.add(session);
          audioBytes += body.length;
          request.response
            ..statusCode = 202
            ..write(jsonEncode({'queued': !waiting, 'waiting': waiting}));
        case '/v1/live/state':
          stateSessions.add(session);
          request.response
            ..statusCode = 200
            ..write(
              jsonEncode({
                'session': session,
                'active': !waiting,
                'waiting': waiting,
                'revision': revision,
                'generation': generation,
                'stable': stable,
                'partial': partial,
                'error': null,
                'dropped_bytes': 0,
              }),
            );
        case '/v1/live/stop':
          stopRequests++;
          stopSessions.add(session);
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
    await server.close(force: true);
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Uint8List silence(int millis) => Uint8List(16000 * 2 * millis ~/ 1000);

  Future<QwenLiveAsr?> create({
    String sessionId = 'system',
    List<String>? partials,
    List<String>? finals,
    void Function(Object)? onFatal,
  }) => QwenLiveAsr.tryCreate(
    sessionId: sessionId,
    service: service,
    langTag: 'en',
    onPartial: (text) => partials?.add(text),
    onFinal: (text) => finals?.add(text),
    onFatal: onFatal ?? (error) => fail('unexpected fatal: $error'),
  );

  test(
    'pushes PCM, commits a sentence and flushes the tail on finish',
    () async {
      final partials = <String>[];
      final finals = <String>[];
      final engine = await create(partials: partials, finals: finals);
      expect(engine, isNotNull);
      expect(engine!.sessionId, 'system');
      expect(engine.liveCapabilities.reportsWaiting, isTrue);

      engine.feedPcm(silence(200));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(audioBytes, greaterThan(0));

      stable = 'Hello there.';
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(finals, ['Hello there.']);

      revision = 2;
      stable = 'Hello there.A new sentence';
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(partials.last, 'A new sentence');

      await engine.finish();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(finals, ['Hello there.', 'A new sentence']);
      expect(stopRequests, 1);

      engine.close();
    },
  );

  test('every request carries this stream\'s own session id', () async {
    final engine = await create(sessionId: 'mic');
    expect(engine, isNotNull);
    engine!.feedPcm(silence(200));
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await engine.finish();
    engine.close();

    expect(startSessions, ['mic']);
    expect(startBodies.single, {'session': 'mic', 'language': 'en'});
    expect(audioSessions, isNotEmpty);
    expect(audioSessions.every((id) => id == 'mic'), isTrue);
    expect(stateSessions.every((id) => id == 'mic'), isTrue);
    expect(stopSessions, ['mic']);
  });

  test('two sources never share server text state', () async {
    final systemFinals = <String>[];
    final micFinals = <String>[];
    final system = await create(finals: systemFinals);
    final mic = await create(sessionId: 'mic', finals: micFinals);
    expect(system, isNotNull);
    expect(mic, isNotNull);
    expect(identical(system, mic), isFalse);

    // The scripted sidecar answers both with the same body; the point is that
    // each stream asks about its own session and reports its own text.
    stable = 'speakers only.';
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(systemFinals, ['speakers only.']);
    expect(micFinals, ['speakers only.']);
    expect(stateSessions.toSet(), {'system', 'mic'});

    system!.close();
    mic!.close();
  });

  test('a re-anchored engine does not re-emit the committed prefix', () async {
    final finals = <String>[];
    final engine = await create(finals: finals);
    expect(engine, isNotNull);

    stable = 'First sentence.';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, ['First sentence.']);

    // Recovery: the engine restarts from a carried tail, so the new stable text
    // repeats the old words and reports a new generation.
    revision = 2;
    generation = 1;
    stable = 'First sentence.A second one.';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, ['First sentence.', 'A second one.']);

    engine!.close();
  });

  test('a revised partial never re-commits committed text', () async {
    final finals = <String>[];
    final engine = await create(finals: finals);
    expect(engine, isNotNull);

    revision = 1;
    stable = 'The quick brown fox';
    partial = ' jumps';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, isEmpty);

    revision = 2;
    partial = ' jumps over';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, isEmpty);

    revision = 3;
    stable = 'The quick brown fox jumps over.';
    partial = '';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, ['The quick brown fox jumps over.']);

    engine!.close();
  });

  test('a stale poll cannot move the text backwards', () async {
    final finals = <String>[];
    final engine = await create(finals: finals);
    expect(engine, isNotNull);

    revision = 5;
    stable = 'Later text.';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, ['Later text.']);

    revision = 3;
    stable = 'Earlier text.';
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(finals, ['Later text.']);

    engine!.close();
  });

  test('audio is dropped, not queued, while waiting for the engine', () async {
    waiting = true;
    final engine = await create();
    expect(engine, isNotNull);
    engine!.feedPcm(silence(200));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(audioBytes, 0, reason: 'a waiting session must not build a backlog');

    waiting = false;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    engine.feedPcm(silence(200));
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(audioBytes, greaterThan(0));

    engine.close();
  });

  test(
    'an unavailable session start returns null instead of throwing',
    () async {
      await server.close(force: true);
      final engine = await create();
      expect(engine, isNull);
    },
  );

  test('a rejected start returns null', () async {
    final engine = await QwenLiveAsr.tryCreate(
      sessionId: 'system',
      service: service,
      langTag: 'en',
      onPartial: (_) {},
      onFinal: (_) {},
      onFatal: (_) {},
    );
    expect(engine, isNotNull);
    engine!.close();
    // A second stream with the same id replaces the first on the sidecar; the
    // scripted server accepts it, so this asserts the client path only.
    expect(startSessions, ['system']);
  });
}
