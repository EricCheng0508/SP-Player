import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/live_captions/domain/live_engine.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

void main() {
  test('all saved values resolve to the sole Qwen engine', () {
    expect(LiveCaptionEngine.values, [LiveCaptionEngine.qwen]);
    for (final value in ['qwen', 'nemotron', 'whisper', 'unknown', '']) {
      expect(LiveCaptionEngine.fromSetting(value), LiveCaptionEngine.qwen);
    }
    expect(LiveCaptionEngine.qwen.components, [
      ComponentKind.qwenAsrRuntime,
      ComponentKind.qwenAsrModel,
    ]);
  });

  test('missing Qwen components never attempt native loading', () async {
    var loaded = false;
    final result = await LiveEngineProbe(
      isInstalled: (_) => false,
      loadEngine: () => loaded = true,
    ).check(LiveCaptionEngine.qwen);
    expect(result.status, LiveEngineStatus.missingComponents);
    expect(result.missing, [
      ComponentKind.qwenAsrRuntime,
      ComponentKind.qwenAsrModel,
    ]);
    expect(loaded, isFalse);
  });

  test('runtime load failure is not ready and has no fallback', () async {
    final result = await LiveEngineProbe(
      isInstalled: (_) => true,
      loadEngine: () => throw StateError('native load failed'),
    ).check(LiveCaptionEngine.qwen);
    expect(result.engine, LiveCaptionEngine.qwen);
    expect(result.status, LiveEngineStatus.loadFailed);
    expect(result.detail, contains('native load failed'));
  });

  test('files alone are not ready until the engine reports ready', () async {
    final result = await LiveEngineProbe(
      isInstalled: (_) => true,
      loadEngine: () => false,
    ).check(LiveCaptionEngine.qwen);
    expect(result.ready, isFalse);
  });

  test('the aligner is not required for live captions', () async {
    final result = await LiveEngineProbe(
      isInstalled: (kind) =>
          kind == ComponentKind.qwenAsrRuntime ||
          kind == ComponentKind.qwenAsrModel,
      loadEngine: () => true,
    ).check(LiveCaptionEngine.qwen);
    expect(result.ready, isTrue);
  });

  test('retired engines cannot satisfy the Qwen engine', () async {
    final result = await LiveEngineProbe(
      isInstalled: (kind) => kind != ComponentKind.qwenAsrModel,
      loadEngine: () => throw StateError('unexpected load'),
    ).check(LiveCaptionEngine.qwen);
    expect(result.missing, [ComponentKind.qwenAsrModel]);
    expect(result.ready, isFalse);
  });

  test(
    'custom root uses the catalog completeness and minimum size checks',
    () async {
      final root = await Directory.systemTemp.createTemp('live-engine-root-');
      final store = ComponentStore(rootOverride: root.path);
      final spec = specOf(ComponentKind.qwenAsrModel);
      final dir = store.installDir(spec);
      try {
        await dir.create(recursive: true);
        await File(
          '${dir.path}${Platform.pathSeparator}tokenizer.json',
        ).writeAsString('token');
        expect(store.isInstalled(spec), isFalse);
        for (final file in spec.files) {
          await File('${dir.path}\\${file.relativePath}').writeAsString('x');
        }
        expect(store.isInstalled(spec), isFalse);
        expect(dir.path, contains(root.path));
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );
}
