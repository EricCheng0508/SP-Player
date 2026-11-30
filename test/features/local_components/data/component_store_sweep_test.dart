import 'dart:io';

import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

/// Creates a file of [length] bytes without writing its contents.
Future<void> _sparse(File f, int length) async {
  f.createSync(recursive: true);
  final raf = await f.open(mode: FileMode.append);
  await raf.truncate(length);
  await raf.close();
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sp-sweep-test');
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  ComponentStore storeWith(Directory dir) => ComponentStore(
    rootOverride: '${dir.path}${Platform.pathSeparator}components',
  );

  Directory packDir(String name) => Directory(
    '${root.path}${Platform.pathSeparator}components'
    '${Platform.pathSeparator}$name',
  );

  Future<void> installQwen17b() async {
    final spec = specOf(ComponentKind.qwenAsrModel);
    final dir = storeWith(root).installDir(spec);
    await dir.create(recursive: true);
    for (final file in spec.files) {
      await _sparse(
        File('${dir.path}\\${file.relativePath}'),
        file.expectedBytes ?? file.minBytes + 1,
      );
    }
  }

  Future<void> seedRetiredPacks() async {
    await _sparse(File('${packDir('live-asr').path}\\encoder.int8.onnx'), 64);
    await _sparse(
      File(
        '${packDir('asr-models').path}\\qwen3-asr-0.6b'
        '\\model.safetensors',
      ),
      64,
    );
  }

  test('1.7B installed: retired Nemotron and 0.6B packs are removed', () async {
    await installQwen17b();
    await seedRetiredPacks();

    await storeWith(root).sweepLegacyFiles();

    expect(packDir('live-asr').existsSync(), isFalse);
    expect(
      Directory('${packDir('asr-models').path}\\qwen3-asr-0.6b').existsSync(),
      isFalse,
    );
    final model = File(
      '${storeWith(root).installDir(specOf(ComponentKind.qwenAsrModel)).path}\\model.safetensors',
    );
    expect(model.existsSync(), isTrue);
    expect(
      model.lengthSync(),
      specOf(ComponentKind.qwenAsrModel).files[1].expectedBytes,
    );
  });

  test('1.7B missing: retired packs are kept', () async {
    await seedRetiredPacks();

    await storeWith(root).sweepLegacyFiles();

    expect(packDir('live-asr').existsSync(), isTrue);
    expect(
      Directory('${packDir('asr-models').path}\\qwen3-asr-0.6b').existsSync(),
      isTrue,
    );
  });

  test('nothing installed: sweep is a silent no-op', () async {
    await storeWith(root).sweepLegacyFiles();
    expect(packDir('live-asr').existsSync(), isFalse);
  });

  test('the 1.7B pack itself survives the sweep', () async {
    await installQwen17b();
    await seedRetiredPacks();

    await storeWith(root).sweepLegacyFiles();

    final dir = storeWith(root).installDir(specOf(ComponentKind.qwenAsrModel));
    expect(dir.existsSync(), isTrue);
    expect(File('${dir.path}\\model.safetensors').existsSync(), isTrue);
  });
}
