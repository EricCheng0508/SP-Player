part of 'component_store.dart';

final class RuntimeInUseException implements Exception {
  const RuntimeInUseException();
  @override
  String toString() =>
      'Runtime is in use; restart the application and retry. Download cache is preserved.';
}

final class ComponentUpdateCancelledException implements Exception {
  const ComponentUpdateCancelledException();
  @override
  String toString() => 'Component update cancelled';
}

Future<bool> whisperRuntimeInUse() async {
  Socket? socket;
  try {
    socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      8000,
      timeout: const Duration(seconds: 1),
    );
    return true;
  } on SocketException {
    return false;
  } finally {
    socket?.destroy();
  }
}

extension ComponentStoreRuntimeUpdates on ComponentStore {
  Future<ComponentRuntimeRelease> fetchRuntimeRelease() async {
    await ComponentStore.warmUpSystemProxy();
    Object? lastError;
    for (final url in ComponentStore._candidateUrls(
      '$kComponentsReleaseBase/${ComponentRuntimeRelease.manifestName}',
    )) {
      final client = _newClient(url);
      try {
        Future<ComponentRuntimeRelease> read() async {
          final request = await client.getUrl(Uri.parse(url));
          ComponentStore._prepareRequest(request, url);
          final response = await request.close();
          if (response.statusCode != HttpStatus.ok ||
              response.contentLength > 32768) {
            throw const HttpException('Invalid runtime manifest response');
          }
          final bytes = <int>[];
          await for (final chunk in response) {
            if (bytes.length + chunk.length > 32768) {
              throw const FormatException('Runtime manifest is too large');
            }
            bytes.addAll(chunk);
          }
          return ComponentRuntimeRelease.parse(utf8.decode(bytes));
        }

        return await read().timeout(const Duration(seconds: 30));
      } on Object catch (error) {
        lastError = error;
      } finally {
        client.close(force: true);
        _liveClients.remove(client);
      }
    }
    throw lastError ?? const HttpException('Runtime manifest unavailable');
  }

  Future<void> updateRuntime(
    ComponentRuntimeRelease release,
    void Function(ComponentProgress) onProgress, {
    String? archivePath,
  }) => _runOperation(
    ComponentKind.asrRuntime,
    () => _updateRuntimeImpl(release, onProgress, archivePath: archivePath),
  );

  Future<void> _updateRuntimeImpl(
    ComponentRuntimeRelease release,
    void Function(ComponentProgress) onProgress, {
    String? archivePath,
  }) async {
    ComponentRuntimeRelease.parse(
      jsonEncode({
        'schema': 1,
        'component': 'asrRuntime',
        'platform': 'windows-x64',
        'runtime_version': release.runtimeVersion,
        'archive': release.archive,
        'size': release.size,
        'sha256': release.sha256,
        'executable': ComponentRuntimeRelease.executable,
        'executable_sha256': release.executableSha256,
        'unpacked_bytes': release.unpackedBytes,
      }),
    );
    final spec = release.spec;
    final cache = _downloadDir(spec);
    Directory? stage;
    bool cancelled() => _cancelled.contains(spec.kind);
    void checkCancelled() {
      if (cancelled()) throw const ComponentUpdateCancelledException();
    }

    try {
      checkCancelled();
      await cache.create(recursive: true);
      final download = File(
        ComponentStore._safeChild(cache.path, release.archive),
      );
      if (archivePath != null) {
        final imported = File(archivePath);
        if (!archivePath.toLowerCase().endsWith('.zip') ||
            await ComponentStore._checkFile(imported, spec.files.single) ==
                null) {
          throw const FormatException(
            'Runtime archive SHA-256 or size mismatch',
          );
        }
        checkCancelled();
        if (!p.equals(p.absolute(imported.path), p.absolute(download.path))) {
          await imported.copy(download.path);
        }
      } else if (!await download.exists() ||
          await download.length() < release.size) {
        await ComponentStore.warmUpSystemProxy();
        await _downloadWithResume(
          release.url,
          download,
          release.size,
          expectedBytes: release.size,
          fileLabel: release.archive,
          onProgress: onProgress,
          isCancelled: cancelled,
        );
      }
      if (await ComponentStore._checkFile(download, spec.files.single) ==
          null) {
        await ComponentStore._discardDownload(download);
        throw const FormatException('Runtime archive SHA-256 or size mismatch');
      }
      checkCancelled();
      onProgress(
        ComponentProgress(
          phase: ComponentDownloadPhase.extracting,
          fileLabel: release.archive,
        ),
      );
      final stagingRoot = Directory(
        ComponentStore._safeChild(cache.path, 'staging'),
      );
      await stagingRoot.create(recursive: true);
      stage = await stagingRoot.createTemp('runtime-');
      final stagePath = stage.path;
      final zipPath = download.path;
      final unpacked = release.unpackedBytes;
      await _extractRuntimeArchiveOffThread(zipPath, stagePath, unpacked);
      checkCancelled();
      final executable = File(
        ComponentStore._safeChild(
          stage.path,
          ComponentRuntimeRelease.executable,
        ),
      );
      final executableSpec = ComponentFile(
        remotePath: '',
        relativePath: ComponentRuntimeRelease.executable,
        minBytes: 1,
        sha256: release.executableSha256,
      );
      if (await ComponentStore._checkFile(executable, executableSpec) == null) {
        throw const FormatException('Runtime executable SHA-256 mismatch');
      }
      final version = await runtimeVersionReader(executable.path, spec.kind);
      if (version?.runtimeVersion != release.runtimeVersion ||
          version?.engine != 'faster-whisper') {
        throw const FormatException('Runtime executable version mismatch');
      }
      final installed = installedEntryPath(spec);
      if (installed != null) {
        final localVersion = await runtimeVersionReader(installed, spec.kind);
        final localGeneration = int.tryParse(
          localVersion?.runtimeVersion.split('-v').last ?? '',
        );
        final targetGeneration = int.parse(
          release.runtimeVersion.split('-v').last,
        );
        if (localGeneration != null && localGeneration > targetGeneration) {
          throw StateError('Refusing to downgrade a newer installed runtime');
        }
      }
      checkCancelled();
      if (await runtimeInUse()) throw const RuntimeInUseException();
      checkCancelled();
      final destination = installDir(spec);
      await destination.parent.create(recursive: true);
      final backup = Directory(
        ComponentStore._safeChild(
          cache.path,
          'backup-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      var oldMoved = false;
      try {
        if (await destination.exists()) {
          await destination.rename(backup.path);
          oldMoved = true;
        }
        await stage.rename(destination.path);
        stage = null;
      } on FileSystemException catch (error) {
        if (oldMoved && !await destination.exists()) {
          await backup.rename(destination.path);
        }
        if (Platform.isWindows &&
            [5, 32, 33].contains(error.osError?.errorCode)) {
          throw const RuntimeInUseException();
        }
        rethrow;
      }
      onProgress(const ComponentProgress(phase: ComponentDownloadPhase.done));
    } on Object catch (error) {
      onProgress(
        ComponentProgress(
          phase: ComponentDownloadPhase.failed,
          error: error.toString(),
        ),
      );
      rethrow;
    } finally {
      if (stage != null && await stage.exists()) {
        await stage.delete(recursive: true);
      }
    }
  }
}

Future<void> _extractRuntimeArchive(
  String zipPath,
  String stagePath,
  int expectedBytes,
) async {
  final input = InputFileStream(zipPath);
  try {
    final archive = ZipDecoder().decodeStream(input, verify: true);
    if (archive.length > 4096) {
      throw const FormatException('Too many runtime archive entries');
    }
    final paths = <String>{};
    var total = 0;
    for (final entry in archive) {
      final name = entry.name.replaceAll('\\', '/');
      final normalized = entry.isDirectory && name.endsWith('/')
          ? name.substring(0, name.length - 1)
          : name;
      if (entry.isSymbolicLink ||
          entry.isHardLink ||
          (entry.mode & 0xf000) == 0xa000 ||
          !(normalized == 'sp-asr-server' ||
              normalized.startsWith('sp-asr-server/')) ||
          !paths.add(normalized.toLowerCase())) {
        throw const FormatException('Unsafe runtime archive entry');
      }
      for (final segment in normalized.split('/')) {
        if (segment.endsWith('.') ||
            segment.endsWith(' ') ||
            RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(segment) ||
            RegExp(
              r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
              caseSensitive: false,
            ).hasMatch(segment)) {
          throw const FormatException('Unsafe runtime archive path');
        }
      }
      ComponentStore._safeChild(stagePath, normalized);
      if (entry.size < 0 || entry.size > expectedBytes) {
        throw const FormatException('Invalid runtime archive entry size');
      }
      if (entry.isFile) total += entry.size;
      if (total > expectedBytes) {
        throw const FormatException('Runtime archive exceeds size bound');
      }
    }
    if (total != expectedBytes ||
        !paths.contains(ComponentRuntimeRelease.executable)) {
      throw const FormatException('Runtime archive inventory mismatch');
    }
    await extractArchiveToDisk(archive, stagePath);
    var actual = 0;
    await for (final entity in Directory(
      stagePath,
    ).list(recursive: true, followLinks: false)) {
      if (entity is Link) {
        throw const FormatException('Runtime archive created a link');
      }
      if (entity is File) actual += await entity.length();
    }
    if (actual != expectedBytes) {
      throw const FormatException('Runtime extracted size mismatch');
    }
  } finally {
    await input.close();
  }
}

Future<void> _extractRuntimeArchiveOffThread(
  String zip,
  String stage,
  int bytes,
) => Isolate.run(() => _extractRuntimeArchive(zip, stage, bytes));
