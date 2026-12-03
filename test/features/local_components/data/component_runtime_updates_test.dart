import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_runtime_release.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temporary;
  late ComponentStore store;
  late File old;
  late File model;
  late File archive;
  late ComponentRuntimeRelease release;
  var busy = false;
  var version = 'whisper-context-v2';
  final executableBytes = utf8.encode('fixture-v2');

  Future<void> makeArchive({
    List<ArchiveFile> extra = const [],
    int? unpackedBytes,
    String? executableSha256,
  }) async {
    final contents = Archive()
      ..addFile(
        ArchiveFile.bytes(ComponentRuntimeRelease.executable, executableBytes),
      );
    for (final entry in extra) {
      contents.addFile(entry);
    }
    final bytes = ZipEncoder().encode(contents);
    archive = File(p.join(temporary.path, 'runtime.zip'));
    await archive.writeAsBytes(bytes);
    release = ComponentRuntimeRelease(
      runtimeVersion: 'whisper-context-v2',
      archive: 'sp-asr-server-whisper-context-v2-windows-x64.zip',
      size: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      executableSha256:
          executableSha256 ?? sha256.convert(executableBytes).toString(),
      unpackedBytes:
          unpackedBytes ??
          executableBytes.length +
              extra.fold<int>(0, (total, entry) => total + entry.size),
    );
  }

  File cache() =>
      File(p.join(store.root, '_downloads', 'asr-server', release.archive));
  Future<void> assertPreserved() async {
    expect(await old.readAsString(), 'old-runtime');
    expect(await model.readAsString(), 'unchanged-model');
  }

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('runtime-updates-');
    busy = false;
    version = 'whisper-context-v2';
    store = ComponentStore(
      rootOverride: p.join(temporary.path, 'components'),
      bundledRootOverride: p.join(temporary.path, 'bundle'),
      runtimeVersionReader: (path, kind) async => ComponentRuntimeVersion(
        runtimeVersion: version,
        engine: 'faster-whisper',
      ),
      runtimeInUse: () async => busy,
    );
    old = File(
      p.join(store.root, 'asr-server', 'sp-asr-server', 'sp-asr-server.exe'),
    );
    await old.parent.create(recursive: true);
    await old.writeAsString('old-runtime');
    model = File(
      p.join(store.root, 'asr-models', 'large-v3-turbo', 'model.bin'),
    );
    await model.parent.create(recursive: true);
    await model.writeAsString('unchanged-model');
    await makeArchive();
  });
  tearDown(() async {
    await temporary.delete(recursive: true);
  });

  test(
    'import safely updates installed runtime and retains old files in backup',
    () async {
      final unknown = File(p.join(old.parent.path, 'user-config.json'));
      await unknown.writeAsString('preserved');
      final progress = <ComponentProgress>[];
      await store.updateRuntime(
        release,
        progress.add,
        archivePath: archive.path,
      );
      expect(await old.readAsBytes(), executableBytes);
      expect(await model.readAsString(), 'unchanged-model');
      final backups = Directory(p.join(store.root, '_downloads', 'asr-server'))
          .listSync()
          .whereType<Directory>()
          .where((entry) => p.basename(entry.path).startsWith('backup-'))
          .toList();
      expect(backups, hasLength(1));
      expect(
        await File(
          p.join(backups.single.path, 'sp-asr-server', 'user-config.json'),
        ).readAsString(),
        'preserved',
      );
      expect(progress.last.phase, ComponentDownloadPhase.done);
    },
  );

  test(
    'in-use runtime keeps validated cache and retries offline without deleting models',
    () async {
      busy = true;
      await expectLater(
        store.updateRuntime(release, (_) {}, archivePath: archive.path),
        throwsA(isA<RuntimeInUseException>()),
      );
      await assertPreserved();
      expect(await cache().readAsBytes(), await archive.readAsBytes());
      await archive.delete();
      busy = false;
      await store.updateRuntime(release, (_) {});
      expect(await old.readAsBytes(), executableBytes);
      expect(await model.readAsString(), 'unchanged-model');
    },
  );

  test('wrong archive hash never replaces installed runtime', () async {
    await archive.writeAsBytes(List<int>.filled(release.size, 0));
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test('wrong executable hash never replaces installed runtime', () async {
    await makeArchive(executableSha256: '0' * 64);
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test('version mismatch never replaces installed runtime', () async {
    version = 'whisper-context-v1';
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test(
    'cancellation before commit retains installed runtime and cache',
    () async {
      await expectLater(
        store.updateRuntime(release, (progress) {
          if (progress.phase == ComponentDownloadPhase.extracting) {
            store.cancel(release.spec.kind);
          }
        }, archivePath: archive.path),
        throwsA(isA<ComponentUpdateCancelledException>()),
      );
      await assertPreserved();
      expect(cache().existsSync(), isTrue);
    },
  );

  test(
    'active update prevents remove, import, and a second store update',
    () async {
      final entered = Completer<void>();
      final resume = Completer<bool>();
      store = ComponentStore(
        rootOverride: store.root,
        bundledRootOverride: store.bundledRoot,
        runtimeVersionReader: (path, kind) async =>
            const ComponentRuntimeVersion(
              runtimeVersion: 'whisper-context-v2',
              engine: 'faster-whisper',
            ),
        runtimeInUse: () {
          entered.complete();
          return resume.future;
        },
      );
      final pending = store.updateRuntime(
        release,
        (_) {},
        archivePath: archive.path,
      );
      await entered.future;
      expect(() => store.remove(release.spec), throwsStateError);
      await expectLater(
        store.importArchive(release.spec, archive.path, (_) {}),
        throwsStateError,
      );
      final second = ComponentStore(rootOverride: store.root);
      await expectLater(
        second.updateRuntime(release, (_) {}, archivePath: archive.path),
        throwsStateError,
      );
      resume.complete(true);
      await expectLater(pending, throwsA(isA<RuntimeInUseException>()));
      await assertPreserved();
    },
  );

  for (final path in [
    'sp-asr-server/../escape',
    'sp-asr-server/C:/escape',
    'sp-asr-server/CON.txt',
    'sp-asr-server/file. ',
    'elsewhere/file',
  ]) {
    test('rejects unsafe archive path $path', () async {
      await makeArchive(
        extra: [
          ArchiveFile.bytes(path, [1]),
        ],
      );
      await expectLater(
        store.updateRuntime(release, (_) {}, archivePath: archive.path),
        throwsA(anyOf(isA<FormatException>(), isA<ArgumentError>())),
      );
      await assertPreserved();
    });
  }

  test('rejects symbolic link archive entries', () async {
    await makeArchive(
      extra: [ArchiveFile.symlink('sp-asr-server/link', '../other')],
    );
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test('rejects duplicate case-insensitive paths', () async {
    await makeArchive(
      extra: [
        ArchiveFile.bytes('sp-asr-server/SP-ASR-SERVER.EXE', [1]),
      ],
    );
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test('rejects incorrect uncompressed size bound', () async {
    await makeArchive(unpackedBytes: 1);
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FormatException>()),
    );
    await assertPreserved();
  });

  test('failed directory commit rolls the original runtime back', () async {
    String? stagedExecutable;
    store = ComponentStore(
      rootOverride: store.root,
      bundledRootOverride: store.bundledRoot,
      runtimeVersionReader: (path, kind) async {
        if (path.contains('${p.separator}_downloads${p.separator}')) {
          stagedExecutable = path;
        }
        return const ComponentRuntimeVersion(
          runtimeVersion: 'whisper-context-v2',
          engine: 'faster-whisper',
        );
      },
      runtimeInUse: () async {
        await Directory(
          p.dirname(p.dirname(stagedExecutable!)),
        ).delete(recursive: true);
        return false;
      },
    );
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsA(isA<FileSystemException>()),
    );
    await assertPreserved();
    expect(cache().existsSync(), isTrue);
  });

  test('refuses to downgrade a newer installed runtime', () async {
    store = ComponentStore(
      rootOverride: store.root,
      bundledRootOverride: store.bundledRoot,
      runtimeVersionReader: (path, kind) async => ComponentRuntimeVersion(
        runtimeVersion: path == old.path
            ? 'whisper-context-v3'
            : 'whisper-context-v2',
        engine: 'faster-whisper',
      ),
      runtimeInUse: () async => false,
    );
    await expectLater(
      store.updateRuntime(release, (_) {}, archivePath: archive.path),
      throwsStateError,
    );
    await assertPreserved();
  });
}
