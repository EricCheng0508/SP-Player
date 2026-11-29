import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_engine.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

void main() {
  test('all saved values resolve to the sole Nemotron without migration', () {
    expect(LiveCaptionEngine.values, [LiveCaptionEngine.nemotron]);
    for (final value in ['nemotron', 'whisper', 'unknown', '']) {
      expect(LiveCaptionEngine.fromSetting(value), LiveCaptionEngine.nemotron);
    }
    expect(LiveCaptionEngine.nemotron.components, [ComponentKind.liveAsr]);
  });

  test('missing Nemotron never attempts native loading', () async {
    var loaded = false;
    final result = await LiveEngineProbe(
      isInstalled: (_) => false,
      loadNemotron: () => loaded = true,
    ).check(LiveCaptionEngine.nemotron);
    expect(result.status, LiveEngineStatus.missingComponents);
    expect(result.missing, [ComponentKind.liveAsr]);
    expect(loaded, isFalse);
  });

  test('native load failure is not ready and has no fallback', () async {
    final result = await LiveEngineProbe(
      isInstalled: (_) => true,
      loadNemotron: () => throw StateError('native load failed'),
    ).check(LiveCaptionEngine.nemotron);
    expect(result.engine, LiveCaptionEngine.nemotron);
    expect(result.status, LiveEngineStatus.loadFailed);
    expect(result.detail, contains('native load failed'));
  });

  test('files alone are not ready until Nemotron loads', () async {
    final result = await LiveEngineProbe(
      isInstalled: (_) => true,
      loadNemotron: () => false,
    ).check(LiveCaptionEngine.nemotron);
    expect(result.ready, isFalse);
  });

  test('loaded Nemotron needs no non-live dependencies', () async {
    final result = await LiveEngineProbe(
      isInstalled: (kind) => kind == ComponentKind.liveAsr,
      loadNemotron: () => true,
    ).check(LiveCaptionEngine.nemotron);
    expect(result.ready, isTrue);
  });

  test('Whisper and Qwen components cannot satisfy Nemotron', () async {
    final result = await LiveEngineProbe(
      isInstalled: (kind) => kind != ComponentKind.liveAsr,
      loadNemotron: () => throw StateError('unexpected load'),
    ).check(LiveCaptionEngine.nemotron);
    expect(result.missing, [ComponentKind.liveAsr]);
    expect(result.ready, isFalse);
  });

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
}
