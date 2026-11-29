import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:enjoy_player/features/ai/data/local_subgen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_engine.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

void main() {
  test('default and persisted engine values are explicit', () {
    expect(
      LiveCaptionEngine.fromSetting('nemotron'),
      LiveCaptionEngine.nemotron,
    );
    expect(LiveCaptionEngine.fromSetting('whisper'), LiveCaptionEngine.whisper);
    expect(
      LiveCaptionEngine.fromSetting('unknown'),
      LiveCaptionEngine.nemotron,
    );
    expect(LiveCaptionEngine.nemotron.components, [ComponentKind.liveAsr]);
    expect(LiveCaptionEngine.whisper.components, [
      ComponentKind.asrRuntime,
      ComponentKind.asrModel,
    ]);
  });

  test('Nemotron missing files never probe or start Whisper', () async {
    var loaded = false;
    final probe = LiveEngineProbe(
      isInstalled: (_) => false,
      loadNemotron: () => loaded = true,
      whisperHealth: () async => throw StateError('unexpected Whisper probe'),
      startWhisper: () async => throw StateError('unexpected Whisper start'),
    );
    final result = await probe.check(
      LiveCaptionEngine.nemotron,
      activate: true,
    );
    expect(result.ready, isFalse);
    expect(result.missing, [ComponentKind.liveAsr]);
    expect(loaded, isFalse);
  });

  test('Nemotron load failure never falls back to ready Whisper', () async {
    var whisperCalls = 0;
    final probe = LiveEngineProbe(
      isInstalled: (_) => true,
      loadNemotron: () => throw StateError('native load failed'),
      whisperHealth: () async {
        whisperCalls++;
        return true;
      },
      startWhisper: () async {
        whisperCalls++;
      },
    );
    final result = await probe.check(LiveCaptionEngine.nemotron);
    expect(result.engine, LiveCaptionEngine.nemotron);
    expect(result.status, LiveEngineStatus.loadFailed);
    expect(result.detail, contains('native load failed'));
    expect(whisperCalls, 0);
  });

  test('loaded Nemotron needs neither Whisper component', () async {
    final result = await LiveEngineProbe(
      isInstalled: (kind) => kind == ComponentKind.liveAsr,
      loadNemotron: () => true,
      whisperHealth: () async => throw StateError('unexpected Whisper probe'),
      startWhisper: () async => throw StateError('unexpected Whisper start'),
    ).check(LiveCaptionEngine.nemotron);
    expect(result.ready, isTrue);
  });

  test('Qwen components do not satisfy missing Whisper dependencies', () async {
    var starts = 0;
    final result = await LiveEngineProbe(
      isInstalled: (kind) =>
          kind == ComponentKind.qwenAsrRuntime ||
          kind == ComponentKind.qwenAsrModel,
      loadNemotron: () => false,
      whisperHealth: () async => false,
      startWhisper: () async {
        starts++;
      },
    ).check(LiveCaptionEngine.whisper, activate: true);
    expect(result.status, LiveEngineStatus.missingComponents);
    expect(result.missing, [ComponentKind.asrRuntime, ComponentKind.asrModel]);
    expect(starts, 0);
  });

  test(
    'compatible running Whisper is reused without managed components',
    () async {
      final result = await LiveEngineProbe(
        isInstalled: (_) => throw StateError('unnecessary component lookup'),
        loadNemotron: () => throw StateError('unexpected Nemotron load'),
        whisperHealth: () async => true,
        startWhisper: () async => throw StateError('duplicate server start'),
      ).check(LiveCaptionEngine.whisper, activate: true);
      expect(result.ready, isTrue);
    },
  );

  test(
    'managed Whisper waits for explicit start and confirmed health',
    () async {
      var up = false;
      var starts = 0;
      final probe = LiveEngineProbe(
        isInstalled: (kind) =>
            LiveCaptionEngine.whisper.components.contains(kind),
        loadNemotron: () => false,
        whisperHealth: () async => up,
        startWhisper: () async {
          starts++;
          up = true;
        },
      );
      expect(
        (await probe.check(LiveCaptionEngine.whisper)).status,
        LiveEngineStatus.needsStart,
      );
      expect(starts, 0);
      expect(
        (await probe.check(LiveCaptionEngine.whisper, activate: true)).ready,
        isTrue,
      );
      expect(starts, 1);
      expect(
        (await probe.check(LiveCaptionEngine.whisper, activate: true)).ready,
        isTrue,
      );
      expect(starts, 1);
    },
  );

  test('Whisper startup failure is not ready', () async {
    final result = await LiveEngineProbe(
      isInstalled: (_) => true,
      loadNemotron: () => true,
      whisperHealth: () async => false,
      startWhisper: () async => throw StateError('model load failed'),
    ).check(LiveCaptionEngine.whisper, activate: true);
    expect(result.ready, isFalse);
    expect(result.status, LiveEngineStatus.loadFailed);
  });

  test(
    'engine switch waits for capture and recognizer release before persistence',
    () async {
      final events = <String>[];
      await switchLiveEngine(
        stop: () async {
          events.add('capture stopped');
          events.add('recognizer freed');
        },
        persist: () async {
          events.add('selection persisted');
        },
      );
      expect(events, [
        'capture stopped',
        'recognizer freed',
        'selection persisted',
      ]);
    },
  );

  test(
    'custom root uses the catalog completeness and minimum size checks',
    () async {
      final root = await Directory.systemTemp.createTemp('live-engine-root-');
      final store = ComponentStore(rootOverride: root.path);
      final spec = specOf(ComponentKind.liveAsr);
      final dir = store.installDir(spec);
      try {
        await dir.create(recursive: true);
        await File(
          '${dir.path}${Platform.pathSeparator}tokens.txt',
        ).writeAsString('token');
        expect(streamingModelDir(store: store), isNull);
        expect(SherpaStreamingAsr.tryCreate(store: store), isNull);
        for (final file in spec.files) {
          await File(
            '${dir.path}\\${file.relativePath}',
          ).writeAsString('incomplete');
        }
        expect(store.isInstalled(spec), isFalse);
        expect(streamingModelDir(store: store), isNull);
        expect(dir.path, contains(root.path));
      } finally {
        for (final file in spec.files) {
          final f = File('${dir.path}\\${file.relativePath}');
          if (await f.exists()) await f.delete();
        }
        if (await dir.exists()) await dir.delete(recursive: true);
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );

  test('health requires a loaded Whisper model, not merely HTTP 200', () async {
    for (final body in [
      '{"ok":true,"model":"large-v3-turbo","device":"cpu"}',
      '{"ok":true,"model":"D:/models/faster-whisper-large-v3-turbo"}',
    ]) {
      final client = MockClient((_) async => http.Response(body, 200));
      addTearDown(client.close);
      expect(await isLocalWhisperReady(client: client), isTrue);
    }
    for (final body in [
      '{"ok":true,"model":"qwen3-asr"}',
      '{"ok":true,"model":"large-v3-turbo","ready":false}',
      '{"ok":false,"model":"large-v3-turbo"}',
      '{"ok":true}',
      'not JSON',
    ]) {
      final client = MockClient((_) async => http.Response(body, 200));
      addTearDown(client.close);
      expect(await isLocalWhisperReady(client: client), isFalse);
    }
  });
}
