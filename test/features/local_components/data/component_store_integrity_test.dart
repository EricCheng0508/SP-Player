import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final class _ProxyHttpOverrides extends HttpOverrides {
  _ProxyHttpOverrides(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (_) => 'PROXY 127.0.0.1:$port';
}

void main() {
  final bytes = List<int>.generate(64, (i) => i);
  late Directory temporary;
  late ComponentStore store;
  late HttpServer server;
  late List<int> responseBytes;
  late List<({String? range, String? referer, String? accept, String path})>
  requests;
  var redirect = false;
  var ignoreRange = false;
  var wrongRange = false;
  var truncateResponse = false;
  var compressResponse = false;

  ComponentSpec model({
    String? host,
    String directory = 'asr-models/tiny',
    String filePath = 'model.safetensors',
    String? hash,
    bool legacy = false,
  }) => ComponentSpec(
    kind: ComponentKind.qwenAsrModel,
    displayName: 'fixture',
    installDirName: directory,
    host: host ?? 'http://127.0.0.1:${server.port}',
    files: [
      ComponentFile(
        remotePath: 'model',
        relativePath: filePath,
        minBytes: 1,
        expectedBytes: legacy ? null : bytes.length,
        sha256: legacy ? null : hash ?? sha256.convert(bytes).toString(),
      ),
    ],
    sizeHint: '',
  );

  File target(ComponentSpec spec) =>
      File(p.join(store.installDir(spec).path, spec.files.single.relativePath));
  File cached(ComponentSpec spec) => File(
    p.join(
      store.root,
      '_downloads',
      spec.installDirName.replaceAll('/', '_'),
      spec.files.single.relativePath.replaceAll('/', '_'),
    ),
  );
  Future<void> write(File file, List<int> contents) async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(contents, flush: true);
  }

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('components-integrity-');
    store = ComponentStore(
      rootOverride: p.join(temporary.path, 'custom-components'),
      hfEndpointOverride: kHfOfficial,
      bundledRootOverride: p.join(temporary.path, 'bundle'),
    );
    responseBytes = bytes;
    requests = [];
    redirect = false;
    ignoreRange = false;
    wrongRange = false;
    truncateResponse = false;
    compressResponse = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add((
        range: request.headers.value(HttpHeaders.rangeHeader),
        referer: request.headers.value(HttpHeaders.refererHeader),
        accept: request.headers.value(HttpHeaders.acceptHeader),
        path: request.uri.path,
      ));
      try {
        if (compressResponse) {
          final encoded = gzip.encode(responseBytes);
          request.response.headers.set(
            HttpHeaders.contentEncodingHeader,
            'gzip',
          );
          request.response.contentLength = encoded.length;
          request.response.add(encoded);
        } else if (redirect && request.uri.path.endsWith('/model')) {
          request.response.statusCode = HttpStatus.temporaryRedirect;
          request.response.headers.set(HttpHeaders.locationHeader, '/blob');
        } else {
          final range = RegExp(
            r'^bytes=(\d+)-(\d*)$',
          ).firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
          if (range != null && !ignoreRange) {
            final start = int.parse(range.group(1)!);
            final requestedEnd =
                int.tryParse(range.group(2)!) ?? responseBytes.length - 1;
            final end = requestedEnd.clamp(0, responseBytes.length - 1);
            if (start >= responseBytes.length) {
              request.response.statusCode =
                  HttpStatus.requestedRangeNotSatisfiable;
              request.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes */${responseBytes.length}',
              );
            } else {
              request.response.statusCode = HttpStatus.partialContent;
              request.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes ${wrongRange ? start + 1 : start}-$end/${responseBytes.length}',
              );
              request.response.contentLength = end - start + 1;
              request.response.add(responseBytes.sublist(start, end + 1));
            }
          } else {
            request.response.contentLength = responseBytes.length;
            if (truncateResponse) {
              final socket = await request.response.detachSocket(
                writeHeaders: true,
              );
              socket.add(responseBytes.sublist(0, 23));
              await socket.flush();
              socket.destroy();
              return;
            }
            request.response.add(responseBytes);
          }
        }
        await request.response.close();
      } on HttpException {
        request.response.done.ignore();
      } on SocketException {
        request.response.done.ignore();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await temporary.delete(recursive: true);
  });

  test(
    'complete translation cache installs without another network request',
    () async {
      final fileName = specOf(ComponentKind.mtModel).files.single.relativePath;
      final spec = ComponentSpec(
        kind: ComponentKind.mtModel,
        displayName: 'translation fixture',
        installDirName: 'mt-models',
        host: 'http://127.0.0.1:${server.port}',
        files: [
          ComponentFile(
            remotePath: 'model',
            relativePath: fileName,
            minBytes: bytes.length,
            expectedBytes: bytes.length,
          ),
        ],
        sizeHint: '',
      );
      await write(cached(spec), bytes);
      final updates = <ComponentProgress>[];
      await store.install(spec, updates.add);
      expect(requests, isEmpty);
      expect(await target(spec).readAsBytes(), bytes);
      expect(cached(spec).existsSync(), isFalse);
      expect(store.isInstalled(spec), isTrue);
      expect(updates.last.phase, ComponentDownloadPhase.done);
      final before = await target(spec).lastModified();
      await store.install(spec, (_) {});
      expect(requests, isEmpty);
      expect(await target(spec).lastModified(), before);
    },
  );

  test(
    'gzip response validates decoded bytes and never resumes a compressed range',
    () async {
      compressResponse = true;
      final spec = model();
      await write(cached(spec), bytes.sublist(0, 23));
      await store.install(spec, (_) {});
      expect(await target(spec).readAsBytes(), bytes);
      expect(store.isInstalled(spec), isTrue);
      expect(requests.first.range, startsWith('bytes=23-'));
      expect(requests.last.range, isNull);
    },
  );

  test(
    'gzip decoded size mismatch is rejected instead of retrying forever',
    () async {
      compressResponse = true;
      responseBytes = bytes.sublist(0, bytes.length - 1);
      final spec = model();
      await expectLater(
        store.install(spec, (_) {}),
        throwsA(
          predicate(
            (Object error) =>
                error is Exception &&
                error.toString() == 'Decoded size mismatch: 63 != 64',
          ),
        ),
      );
      expect(store.isInstalled(spec), isFalse);
      expect(cached(spec).existsSync(), isFalse);
    },
  );

  test(
    'interrupted download keeps its prefix and retries with Range',
    () async {
      final spec = model();
      truncateResponse = true;
      await expectLater(
        store.install(spec, (_) {}),
        throwsA(isA<HttpException>()),
      );
      expect(await cached(spec).readAsBytes(), bytes.sublist(0, 23));
      expect(store.isInstalled(spec), isFalse);
      truncateResponse = false;
      await store.install(spec, (_) {});
      expect(requests.any((request) => request.range == 'bytes=23-'), isTrue);
      expect(await target(spec).readAsBytes(), bytes);
      expect(store.isInstalled(spec), isTrue);
    },
  );

  test(
    'corrupt resume prefix fails SHA-256 and retries from clean cache',
    () async {
      final spec = model();
      await write(cached(spec), List<int>.filled(23, 99));
      await expectLater(
        store.install(spec, (_) {}),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.isInstalled(spec), isFalse);
      expect(cached(spec).existsSync(), isFalse);
      await store.install(spec, (_) {});
      expect(store.isInstalled(spec), isTrue);
    },
  );

  test(
    'every file must have a valid receipt and existing files are reused',
    () async {
      final first = model();
      final second = model(
        filePath: 'local_head/model.safetensors',
      ).files.single;
      final spec = ComponentSpec(
        kind: first.kind,
        displayName: first.displayName,
        installDirName: first.installDirName,
        host: first.host,
        files: [...first.files, second],
        sizeHint: '',
      );
      final existing = File(
        p.join(store.installDir(spec).path, first.files.single.relativePath),
      );
      await write(existing, bytes);
      final before = await existing.lastModified();
      expect(await store.verifyInstalled(spec), isFalse);
      expect(store.isInstalled(spec), isFalse);
      await store.install(spec, (_) {});
      expect(await existing.lastModified(), before);
      expect(
        await File(
          p.join(store.installDir(spec).path, second.relativePath),
        ).readAsBytes(),
        bytes,
      );
      expect(requests.length, 2);
      expect(store.isInstalled(spec), isTrue);
      await File('${existing.path}.verified.json').delete();
      expect(store.isInstalled(spec), isFalse);
    },
  );

  test('malformed receipt is not trusted and can be regenerated', () async {
    final spec = model();
    await write(target(spec), bytes);
    final receipt = File('${target(spec).path}.verified.json');
    await receipt.writeAsString('{');
    expect(store.isInstalled(spec), isFalse);
    expect(await store.verifyInstalled(spec), isTrue);
    expect(store.isInstalled(spec), isTrue);
  });

  test(
    'component directory cannot contain or remove bundled executables',
    () async {
      final exe = File(p.join(store.bundledRoot, 'sp-qwen-asr-server.exe'));
      await write(exe, [1]);
      final overlapping = ComponentStore(
        rootOverride: temporary.path,
        bundledRootOverride: store.bundledRoot,
      );
      final spec = model(directory: 'bundle');
      expect(overlapping.isInstalled(spec), isFalse);
      await expectLater(overlapping.remove(spec), throwsUnsupportedError);
      await expectLater(
        overlapping.install(spec, (_) {}),
        throwsUnsupportedError,
      );
      expect(await exe.readAsBytes(), [1]);
      expect(requests, isEmpty);
    },
  );

  test(
    'legacy archive installation and import retain executable probing',
    () async {
      final archive = Archive()
        ..addFile(ArchiveFile('nested/tiny.exe', 3, [1, 2, 3]));
      responseBytes = ZipEncoder().encode(archive);
      final spec = ComponentSpec(
        kind: ComponentKind.asrRuntime,
        displayName: 'fixture',
        installDirName: 'tiny-runtime',
        host: 'http://127.0.0.1:${server.port}',
        extract: true,
        archiveEntry: 'tiny.exe',
        files: [
          const ComponentFile(
            remotePath: 'model',
            relativePath: 'runtime.zip',
            minBytes: 1,
          ),
        ],
        sizeHint: '',
      );
      await store.install(spec, (_) {});
      expect(store.isInstalled(spec), isTrue);
      expect(
        store.installedEntryPath(spec),
        p.join(store.installDir(spec).path, 'nested', 'tiny.exe'),
      );
      await store.remove(spec);
      final zip = File(p.join(temporary.path, 'import.zip'));
      await zip.writeAsBytes(responseBytes);
      await store.importArchive(spec, zip.path, (_) {});
      expect(store.isInstalled(spec), isTrue);
    },
  );

  test('legacy model zip import retains its minimum-size contract', () async {
    final spec = model(legacy: true);
    final archive = Archive()
      ..addFile(ArchiveFile(spec.files.single.relativePath, 2, [1, 2]));
    final zip = File(p.join(temporary.path, 'legacy-model.zip'));
    await zip.writeAsBytes(ZipEncoder().encode(archive));
    await store.importArchive(spec, zip.path, (_) {});
    expect(store.isInstalled(spec), isTrue);
    expect(await target(spec).readAsBytes(), [1, 2]);
  });

  test('exact size with wrong contents is not ready', () async {
    final spec = model();
    await write(target(spec), List<int>.filled(bytes.length, 7));
    expect(store.isInstalled(spec), isFalse);
    expect(await store.verifyInstalled(spec), isFalse);
    expect(store.isInstalled(spec), isFalse);
  });

  test(
    'existing correct files without receipts can be verified and reused',
    () async {
      final spec = model(host: 'http://invalid.invalid');
      await write(target(spec), bytes);
      expect(store.isInstalled(spec), isFalse);
      final progress = <ComponentProgress>[];
      await store.install(spec, progress.add);
      expect(requests, isEmpty);
      expect(progress.map((event) => event.phase), [
        ComponentDownloadPhase.done,
      ]);
      expect(store.isInstalled(spec), isTrue);
      expect(await store.verifyInstalled(spec), isTrue);
      expect(File('${target(spec).path}.verified.json').existsSync(), isTrue);
      expect(cached(spec).existsSync(), isFalse);
    },
  );

  test('explicit verification records imported files', () async {
    final spec = model();
    await write(target(spec), bytes);
    expect(await store.verifyInstalled(spec), isTrue);
    expect(ComponentStore(rootOverride: store.root).isInstalled(spec), isTrue);
    expect(requests, isEmpty);
  });

  test('mtime changes invalidate receipts and require verification', () async {
    final spec = model();
    await write(target(spec), bytes);
    expect(await store.verifyInstalled(spec), isTrue);
    await target(
      spec,
    ).setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    expect(store.isInstalled(spec), isFalse);
    expect(await store.verifyInstalled(spec), isTrue);
    expect(store.isInstalled(spec), isTrue);
  });

  test('size and pinned hash changes invalidate receipts', () async {
    final spec = model();
    await write(target(spec), bytes);
    expect(await store.verifyInstalled(spec), isTrue);
    expect(
      store.isInstalled(model(hash: sha256.convert([9]).toString())),
      isFalse,
    );
    await target(spec).writeAsBytes([9], mode: FileMode.append);
    expect(store.isInstalled(spec), isFalse);
    expect(await store.verifyInstalled(spec), isFalse);
  });

  test('receipt copied into another root does not confer readiness', () async {
    final spec = model();
    await write(target(spec), bytes);
    expect(await store.verifyInstalled(spec), isTrue);
    final other = ComponentStore(rootOverride: p.join(temporary.path, 'other'));
    final copied = File(
      p.join(other.installDir(spec).path, spec.files.single.relativePath),
    );
    await write(copied, bytes);
    await copied.setLastModified(await target(spec).lastModified());
    await File(
      '${target(spec).path}.verified.json',
    ).copy('${copied.path}.verified.json');
    expect(other.isInstalled(spec), isFalse);
    expect(await other.verifyInstalled(spec), isTrue);
  });

  test(
    'receipt persistence failure is explicit and never reports done',
    () async {
      final spec = model();
      await write(target(spec), bytes);
      await Directory('${target(spec).path}.verified.json').create();
      await expectLater(
        store.verifyInstalled(spec),
        throwsA(isA<FileSystemException>()),
      );
      final progress = <ComponentProgress>[];
      await expectLater(
        store.install(spec, progress.add),
        throwsA(isA<FileSystemException>()),
      );
      expect(progress.last.phase, ComponentDownloadPhase.failed);
      expect(
        progress.any((event) => event.phase == ComponentDownloadPhase.done),
        isFalse,
      );
      expect(store.isInstalled(spec), isFalse);
      expect(await target(spec).readAsBytes(), bytes);
    },
  );

  test('bad download clears only its cache and can be retried', () async {
    final spec = model();
    final oldBytes = List<int>.filled(bytes.length, 8);
    await write(target(spec), oldBytes);
    final sibling = File(p.join(store.root, '_downloads', 'other', 'keep'));
    await write(sibling, [1, 2]);
    responseBytes = List<int>.filled(bytes.length, 7);
    final progress = <ComponentProgress>[];
    await expectLater(
      store.install(spec, progress.add),
      throwsA(isA<FileSystemException>()),
    );
    expect(progress.last.phase, ComponentDownloadPhase.failed);
    expect(
      progress.any((event) => event.phase == ComponentDownloadPhase.done),
      isFalse,
    );
    expect(cached(spec).existsSync(), isFalse);
    expect(await target(spec).readAsBytes(), oldBytes);
    expect(await sibling.readAsBytes(), [1, 2]);
    responseBytes = bytes;
    await store.install(spec, progress.add);
    expect(store.isInstalled(spec), isTrue);
    expect(await target(spec).readAsBytes(), bytes);
    expect(progress.last.phase, ComponentDownloadPhase.done);
  });

  test('wrong complete cached download is removed before retry', () async {
    final spec = model();
    await write(cached(spec), List<int>.filled(bytes.length, 7));
    await expectLater(
      store.install(spec, (_) {}),
      throwsA(isA<FileSystemException>()),
    );
    expect(requests, isEmpty);
    expect(cached(spec).existsSync(), isFalse);
    await store.install(spec, (_) {});
    expect(store.isInstalled(spec), isTrue);
  });

  test(
    'resumes prefixes larger than minBytes and verifies final contents',
    () async {
      final spec = model();
      await write(cached(spec), bytes.sublist(0, 23));
      await store.install(spec, (_) {});
      expect(requests.any((request) => request.range == 'bytes=23-'), isTrue);
      expect(await target(spec).readAsBytes(), bytes);
      expect(store.isInstalled(spec), isTrue);
    },
  );

  test(
    'Range ignored by server restarts without corrupting the prefix',
    () async {
      final spec = model();
      ignoreRange = true;
      await write(cached(spec), bytes.sublist(0, 23));
      await store.install(spec, (_) {});
      expect(await target(spec).readAsBytes(), bytes);
      expect(store.isInstalled(spec), isTrue);
    },
  );

  test(
    'invalid Content-Range is rejected without damaging installed files',
    () async {
      final spec = model();
      final oldBytes = List<int>.filled(bytes.length, 8);
      await write(target(spec), oldBytes);
      wrongRange = true;
      await expectLater(
        store.install(spec, (_) {}),
        throwsA(isA<HttpException>()),
      );
      expect(await target(spec).readAsBytes(), oldBytes);
      expect(store.isInstalled(spec), isFalse);
    },
  );

  test('wrong remote size clears bad cache and allows retry', () async {
    final spec = model();
    await write(cached(spec), bytes.sublist(0, 10));
    responseBytes = bytes.sublist(0, 20);
    await expectLater(store.install(spec, (_) {}), throwsA(isA<Exception>()));
    expect(cached(spec).existsSync(), isFalse);
    responseBytes = bytes;
    await store.install(spec, (_) {});
    expect(store.isInstalled(spec), isTrue);
  });

  test(
    'ModelScope headers and Range survive redirects without HF fallback',
    () async {
      final spec = model(host: 'http://modelscope.cn/models');
      redirect = true;
      await write(cached(spec), bytes.sublist(0, 23));
      await HttpOverrides.runWithHttpOverrides(
        () => store.install(spec, (_) {}),
        _ProxyHttpOverrides(server.port),
      );
      expect(store.isInstalled(spec), isTrue);
      expect(requests.any((request) => request.path == '/blob'), isTrue);
      expect(
        requests.every(
          (request) =>
              request.referer == 'https://modelscope.cn/' &&
              request.accept == '*/*',
        ),
        isTrue,
      );
      expect(
        requests.any(
          (request) => request.path == '/blob' && request.range == 'bytes=23-',
        ),
        isTrue,
      );
    },
  );

  test(
    'nested local head uses configured install and download roots',
    () async {
      final spec = model(filePath: 'local_head/model.safetensors');
      expect(
        store.installDir(spec).path,
        p.join(store.root, 'asr-models', 'tiny'),
      );
      await write(cached(spec), bytes.sublist(0, 20));
      await store.install(spec, (_) {});
      expect(await target(spec).readAsBytes(), bytes);
      expect(store.isInstalled(spec), isTrue);
      expect(cached(spec).existsSync(), isFalse);
      expect(
        File(
          p.join(
            temporary.path,
            'components',
            'asr-models',
            'tiny',
            'local_head',
            'model.safetensors',
          ),
        ).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'legacy components retain minimum-size readiness without receipts',
    () async {
      final spec = model(legacy: true);
      await write(target(spec), [1, 2]);
      expect(store.isInstalled(spec), isTrue);
      expect(await store.verifyInstalled(spec), isTrue);
    },
  );

  test(
    'removal affects only the chosen model and its download directory',
    () async {
      final spec = model();
      final siblingSpec = model(directory: 'asr-models/sibling');
      final sibling = target(siblingSpec);
      await write(target(spec), bytes);
      await write(cached(spec), [1]);
      await write(sibling, bytes);
      await store.remove(spec);
      expect(store.installDir(spec).existsSync(), isFalse);
      expect(cached(spec).parent.existsSync(), isFalse);
      expect(await sibling.readAsBytes(), bytes);
    },
  );

  test(
    'unsafe install directories cannot remove the root or siblings',
    () async {
      final keep = File(p.join(store.root, 'keep'));
      await write(keep, [1]);
      for (final directory in [
        '',
        '.',
        '..',
        '../bundle',
        '_downloads',
        p.join(temporary.path, 'bundle'),
      ]) {
        final spec = model(directory: directory);
        await expectLater(store.remove(spec), throwsArgumentError);
        expect(await keep.readAsBytes(), [1]);
      }
    },
  );

  test(
    'unsafe file paths cannot write outside the install directory',
    () async {
      final spec = model(filePath: '../escape');
      await expectLater(store.install(spec, (_) {}), throwsArgumentError);
      expect(requests, isEmpty);
      expect(
        File(p.join(store.root, 'asr-models', 'escape')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'bundle resolves beside executable independently of component root',
    () async {
      final spec = specOf(ComponentKind.qwenAsrRuntime);
      final exe = File(p.join(store.bundledRoot, spec.bundledEntry!));
      await write(exe, [1]);
      expect(store.installedEntryPath(spec), exe.path);
      expect(store.isInstalled(spec), isTrue);
      expect(await store.verifyInstalled(spec), isTrue);
      await store.install(spec, (_) {});
      expect(requests, isEmpty);
      expect(
        ComponentStore(rootOverride: store.root).bundledRoot,
        File(Platform.resolvedExecutable).parent.path,
      );
      await expectLater(store.remove(spec), throwsUnsupportedError);
      await expectLater(
        store.importArchive(spec, 'unused.zip', (_) {}),
        throwsUnsupportedError,
      );
      expect(await exe.readAsBytes(), [1]);
      expect(Directory(store.root).existsSync(), isFalse);
    },
  );

  test('missing bundle fails clearly without downloading', () async {
    final spec = specOf(ComponentKind.qwenAsrRuntime);
    final progress = <ComponentProgress>[];
    expect(store.installedEntryPath(spec), isNull);
    expect(store.isInstalled(spec), isFalse);
    await expectLater(
      store.install(spec, progress.add),
      throwsA(
        isA<FileSystemException>().having(
          (error) => error.message,
          'message',
          contains('Bundled component is missing'),
        ),
      ),
    );
    expect(progress.last.phase, ComponentDownloadPhase.failed);
    expect(requests, isEmpty);
    expect(Directory(store.root).existsSync(), isFalse);
  });

  test(
    'bundled entry rejects path injection and cannot delete anything',
    () async {
      final keep = File(p.join(store.bundledRoot, 'keep.exe'));
      await write(keep, [1]);
      for (final entry in [
        '../keep.exe',
        '..\\keep.exe',
        p.join(store.bundledRoot, 'keep.exe'),
        'C:keep.exe',
        '.',
        '',
      ]) {
        final spec = ComponentSpec(
          kind: ComponentKind.qwenAsrRuntime,
          displayName: 'fixture',
          installDirName: '..',
          host: '',
          bundledEntry: entry,
          files: [],
          sizeHint: '',
        );
        expect(store.isInstalled(spec), isFalse);
        expect(() => store.installedEntryPath(spec), throwsArgumentError);
        await expectLater(store.remove(spec), throwsUnsupportedError);
        expect(await keep.readAsBytes(), [1]);
      }
    },
  );
}
