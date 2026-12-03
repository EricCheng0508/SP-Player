/// Install, probe and remove managed local components.
///
/// Components live under a configurable root (default: a `components` folder
/// next to the exe for portable installs, `%LOCALAPPDATA%\SPPlayer\components`
/// when the install dir is read-only). Downloads support resume via HTTP
/// Range, validate a minimum byte size, and Hugging Face URLs auto-switch to
/// hf-mirror.com on mainland China networks.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/local_components/domain/component_runtime_release.dart';
import 'component_runtime_version_reader.dart';

part 'component_store_updates.dart';

/// Lifecycle phase of one component download.
enum ComponentDownloadPhase { idle, downloading, extracting, done, failed }

final class ComponentProgress {
  const ComponentProgress({
    required this.phase,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.fileLabel = '',
    this.error,
    this.speedBps,
  });

  final ComponentDownloadPhase phase;
  final int receivedBytes;
  final int totalBytes;
  final String fileLabel;
  final String? error;

  /// Smoothed download throughput in bytes/s; `null` when not downloading.
  final int? speedBps;

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

class ComponentStore {
  ComponentStore({
    required this.rootOverride,
    this.hfEndpointOverride,
    this.bundledRootOverride,
    this.runtimeVersionReader = readComponentRuntimeVersion,
    this.runtimeInUse = whisperRuntimeInUse,
  });

  final String? bundledRootOverride;
  final RuntimeVersionReader runtimeVersionReader;
  final Future<bool> Function() runtimeInUse;

  /// Persisted custom root; `null` → platform default.
  final String? rootOverride;

  /// Persisted mirror endpoint; `null` → auto-detect by region.
  final String? hfEndpointOverride;

  /// Default root: a `components` folder NEXT TO THE EXE (portable style,
  /// like Transub's install root) when that directory is writable; otherwise
  /// (e.g. Program Files installs) fall back to %LOCALAPPDATA%\SPPlayer.
  static String defaultRoot() {
    final exe = Platform.resolvedExecutable;
    if (exe.isNotEmpty) {
      final exeDir = File(exe).parent.path;
      final portable = Directory('$exeDir\\components');
      if (_isWritable(portable)) return portable.path;
    }
    final appData = Platform.environment['LOCALAPPDATA'];
    return Directory(
      appData != null && appData.isNotEmpty
          ? '$appData\\SPPlayer\\components'
          : 'SPPlayer-components',
    ).path;
  }

  static bool _isWritable(Directory dir) {
    try {
      dir.createSync(recursive: true);
      final probe = File('${dir.path}\\.write-probe');
      probe.writeAsStringSync('ok', flush: true);
      probe.deleteSync();
      return true;
    } on Object {
      return false;
    }
  }

  String get root {
    final raw = rootOverride?.trim();
    return (raw == null || raw.isEmpty) ? defaultRoot() : raw;
  }

  /// Mirror endpoint: explicit override wins; otherwise mainland China →
  /// hf-mirror.com (region, then China Standard Time fallback).
  String? get hfEndpoint {
    final raw = hfEndpointOverride?.trim();
    if (raw != null && raw.isNotEmpty) {
      return raw == kHfOfficial ? null : raw;
    }
    return _isMainlandChina() ? kHfChinaMirror : null;
  }

  static bool _isMainlandChina() {
    // dart:core has no region info; use the timezone name which Windows
    // reports as "China Standard Time" on mainland systems.
    final tz = DateTime.now().timeZoneName;
    if (tz.contains('China Standard Time') || tz == 'CST' || tz == 'GMT+8') {
      return true;
    }
    return false;
  }

  String get bundledRoot {
    final raw = bundledRootOverride?.trim();
    return raw == null || raw.isEmpty
        ? File(Platform.resolvedExecutable).parent.path
        : raw;
  }

  static String _safeChild(String base, String relative) {
    final parts = relative.replaceAll('\\', '/').split('/');
    if (p.isAbsolute(relative) ||
        parts.any(
          (part) =>
              part.isEmpty || part == '.' || part == '..' || part.contains(':'),
        )) {
      throw ArgumentError.value(relative, 'relative');
    }
    final rootPath = p.normalize(p.absolute(base));
    var path = rootPath;
    for (final part in parts) {
      path = p.join(path, part);
      if (FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw FileSystemException('Component path is a symbolic link', path);
      }
    }
    if (!p.isWithin(rootPath, path)) {
      throw ArgumentError.value(relative, 'relative');
    }
    return path;
  }

  Directory installDir(ComponentSpec spec) {
    if (spec.isBundled) return Directory(bundledRoot);
    if (spec.installDirName.replaceAll('\\', '/').split('/').first ==
        '_downloads') {
      throw ArgumentError.value(spec.installDirName, 'installDirName');
    }
    final dir = Directory(_safeChild(root, spec.installDirName));
    final path = p.normalize(p.absolute(dir.path));
    for (final protected in [
      bundledRoot,
      File(Platform.resolvedExecutable).parent.path,
    ]) {
      final protectedPath = p.normalize(p.absolute(protected));
      if (p.equals(path, protectedPath) || p.isWithin(path, protectedPath)) {
        throw UnsupportedError(
          'Component directory contains bundled executables',
        );
      }
    }
    return dir;
  }

  Directory _downloadDir(ComponentSpec spec) {
    installDir(spec);
    return Directory(
      _safeChild(
        root,
        '_downloads/${spec.installDirName.replaceAll('/', '_').replaceAll('\\', '_')}',
      ),
    );
  }

  File _installedFile(ComponentSpec spec, ComponentFile file) =>
      File(_safeChild(installDir(spec).path, file.relativePath));

  String? _bundledEntryPath(ComponentSpec spec) {
    final entry = spec.bundledEntry;
    if (entry == null || entry.contains('/') || entry.contains('\\')) {
      throw ArgumentError.value(entry, 'bundledEntry');
    }
    final file = File(_safeChild(bundledRoot, entry));
    return file.existsSync() ? file.path : null;
  }

  static bool _sizeMatches(ComponentFile file, int size) =>
      file.expectedBytes == null
      ? size >= file.minBytes
      : size == file.expectedBytes;

  static File _receiptFile(File file) => File(
    _safeChild(file.parent.path, '${p.basename(file.path)}.verified.json'),
  );

  static bool _receiptMatches(File file, ComponentFile spec) {
    try {
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file ||
          !_sizeMatches(spec, stat.size)) {
        return false;
      }
      final receipt = _receiptFile(file);
      if (!receipt.existsSync() || receipt.lengthSync() > 8192) return false;
      final data =
          jsonDecode(receipt.readAsStringSync()) as Map<String, dynamic>;
      return data['version'] == 1 &&
          data['path'] == p.normalize(p.absolute(file.path)) &&
          data['sha256'] == spec.sha256 &&
          data['expectedBytes'] == spec.expectedBytes &&
          data['size'] == stat.size &&
          data['modified'] == stat.modified.microsecondsSinceEpoch;
    } on Object {
      return false;
    }
  }

  static Future<Map<String, Object>?> _checkFile(
    File file,
    ComponentFile spec,
  ) {
    final path = file.path;
    final expectedBytes = spec.expectedBytes;
    final minBytes = spec.minBytes;
    final expectedHash = spec.sha256;
    return Isolate.run(() async {
      final source = File(path);
      final before = await source.stat();
      if (before.type != FileSystemEntityType.file ||
          (expectedBytes == null
              ? before.size < minBytes
              : before.size != expectedBytes)) {
        return null;
      }
      final digest = (await sha256.bind(source.openRead()).first).toString();
      final after = await source.stat();
      if (digest != expectedHash ||
          before.size != after.size ||
          before.modified != after.modified) {
        return null;
      }
      return <String, Object>{
        'sha256': digest,
        'size': after.size,
        'modified': after.modified.microsecondsSinceEpoch,
      };
    });
  }

  static Future<void> _writeReceipt(
    File file,
    ComponentFile spec,
    Map<String, Object> checked,
  ) async {
    final stat = await file.stat();
    if (stat.size != checked['size'] ||
        stat.modified.microsecondsSinceEpoch != checked['modified']) {
      throw FileSystemException(
        'Component changed during verification',
        file.path,
      );
    }
    final receipt = _receiptFile(file);
    final temporary = File(
      _safeChild(
        file.parent.path,
        '${p.basename(receipt.path)}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await temporary.writeAsString(
        jsonEncode({
          'version': 1,
          'path': p.normalize(p.absolute(file.path)),
          'expectedBytes': spec.expectedBytes,
          ...checked,
        }),
        flush: true,
      );
      await temporary.rename(receipt.path);
      if (!_receiptMatches(file, spec)) {
        throw FileSystemException(
          'Component verification receipt is invalid',
          receipt.path,
        );
      }
    } on Object catch (error) {
      throw FileSystemException(
        'Cannot persist component verification: $error',
        receipt.path,
      );
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<bool> _verifyFile(ComponentSpec spec, ComponentFile file) async {
    final target = _installedFile(spec, file);
    if (_receiptMatches(target, file)) return true;
    final checked = await _checkFile(target, file);
    if (checked == null) return false;
    await _writeReceipt(target, file, checked);
    return true;
  }

  Future<bool> verifyInstalled(ComponentSpec spec) async {
    if (spec.isBundled || spec.extract) return isInstalled(spec);
    for (final file in spec.files) {
      if (file.sha256 != null) {
        if (!await _verifyFile(spec, file)) return false;
      } else {
        final stat = await _installedFile(spec, file).stat();
        if (stat.type != FileSystemEntityType.file ||
            !_sizeMatches(file, stat.size)) {
          return false;
        }
      }
    }
    return isInstalled(spec);
  }

  static Future<void> _discardDownload(File file) async {
    for (final suffix in [
      '',
      '.meta',
      '.assembling',
      for (var i = 0; i < _kParallelChunks; i++) '.part$i',
    ]) {
      final cached = File(
        _safeChild(file.parent.path, '${p.basename(file.path)}$suffix'),
      );
      if (await cached.exists()) await cached.delete();
    }
  }

  /// Removes model packs the app no longer ships (the Nemotron live-caption
  /// engine and the Qwen 0.6B checkpoint), but only once the 1.7B checkpoint
  /// that replaced them is installed, so a half-finished upgrade never deletes
  /// the only working weights. IO failures are logged, never propagated.
  Future<void> sweepLegacyFiles() async {
    const retired = <List<String>>[
      ['live-asr'],
      ['asr-models', 'qwen3-asr-0.6b'],
    ];
    try {
      if (!_replacementPackComplete()) return;
      for (final segments in retired) {
        final dir = Directory(p.joinAll([root, ...segments]));
        if (!dir.existsSync()) continue;
        logNamed('components.sweep').info('removing retired pack: $segments');
        try {
          await dir.delete(recursive: true);
        } on Object catch (e, st) {
          logNamed(
            'components.sweep',
          ).warning('could not remove ${dir.path}: $e\n$st');
        }
      }
    } on Object catch (e, st) {
      logNamed(
        'components.sweep',
      ).warning('legacy component sweep failed: $e\n$st');
    }
  }

  /// Byte-size check for the 1.7B checkpoint (the sha256 receipt is written at
  /// download time; a copied or archived install may not carry it, and the
  /// exact byte count is enough to know the pack is complete).
  bool _replacementPackComplete() {
    final spec = specOf(ComponentKind.qwenAsrModel);
    final dir = installDir(spec);
    if (!dir.existsSync()) return false;
    for (final file in spec.files) {
      final target = _installedFile(spec, file);
      if (!target.existsSync()) return false;
      final expected = file.expectedBytes;
      if (expected != null && target.lengthSync() != expected) return false;
    }
    return true;
  }

  /// Readiness uses file metadata and persisted verification receipts.
  bool isInstalled(ComponentSpec spec) {
    try {
      if (spec.isBundled) return _bundledEntryPath(spec) != null;
      final dir = installDir(spec);
      if (!dir.existsSync()) return false;
      if (spec.extract) return installedEntryPath(spec) != null;
      for (final file in spec.files) {
        final target = _installedFile(spec, file);
        if (file.sha256 != null) {
          if (!_receiptMatches(target, file)) return false;
        } else if (!target.existsSync() ||
            !_sizeMatches(file, target.lengthSync())) {
          return false;
        }
      }
      return true;
    } on Object {
      return false;
    }
  }

  String? installedEntryPath(ComponentSpec spec) {
    if (spec.isBundled) return _bundledEntryPath(spec);
    final dir = installDir(spec);
    final entry = spec.archiveEntry;
    if (entry == null) return null;
    final direct = File(_safeChild(dir.path, entry));
    if (direct.existsSync()) return direct.path;
    return _findEntryRecursive(dir, entry);
  }

  static String? _findEntryRecursive(Directory dir, String entry) {
    if (!dir.existsSync()) return null;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File && p.basename(entity.path) == entry) {
        return entity.path;
      }
    }
    return null;
  }

  Future<void> remove(ComponentSpec spec) {
    if (_inFlight.containsKey(spec.kind)) {
      throw StateError('Component operation is already running');
    }
    return _runOperation(spec.kind, () async {
      if (spec.isBundled) {
        throw UnsupportedError('Bundled components cannot be removed');
      }
      final partial = _downloadDir(spec);
      final dir = installDir(spec);
      if (dir.existsSync()) await dir.delete(recursive: true);
      if (partial.existsSync()) await partial.delete(recursive: true);
    });
  }

  /// Downloads and installs [spec], streaming [ComponentProgress] updates.
  ///
  /// Single-flight per component: a second call while one is running awaits
  /// the same completion.
  Future<void> install(
    ComponentSpec spec,
    void Function(ComponentProgress) onProgress,
  ) {
    final existing = _inFlight[spec.kind];
    if (existing != null) return existing;
    return _runOperation(spec.kind, () {
      if (spec.kind == ComponentKind.asrRuntime &&
          spec.host == kComponentsReleaseBase &&
          !isInstalled(spec)) {
        return _updateRuntimeImpl(kCurrentWhisperRuntimeRelease, onProgress);
      }
      return _installImpl(spec, onProgress);
    });
  }

  Future<void> _runOperation(
    ComponentKind kind,
    Future<void> Function() action,
  ) {
    final pathKey =
        '${p.normalize(p.absolute(root)).toLowerCase()}|${kind.name}';
    if (_inFlight.containsKey(kind) || !_activeOperationPaths.add(pathKey)) {
      return Future.error(StateError('Component operation is already running'));
    }
    _cancelled.remove(kind);
    final future = Future<void>.sync(action).whenComplete(() {
      unawaited(_inFlight.remove(kind));
      _activeOperationPaths.remove(pathKey);
    });
    _inFlight[kind] = future;
    return future;
  }

  final Map<ComponentKind, Future<void>> _inFlight = {};
  static final Set<String> _activeOperationPaths = {};

  /// Kinds the user asked to cancel; honoured between mirror hops and files.
  final Set<ComponentKind> _cancelled = {};

  /// Requests cancellation without releasing the active operation lock.
  void cancel(ComponentKind kind) {
    _cancelled.add(kind);
    _closeStrayClients();
  }

  Future<void> _installImpl(
    ComponentSpec spec,
    void Function(ComponentProgress) onProgress,
  ) async {
    try {
      if (spec.isBundled) {
        if (installedEntryPath(spec) == null) {
          throw FileSystemException(
            'Bundled component is missing',
            p.join(bundledRoot, spec.bundledEntry!),
          );
        }
        onProgress(const ComponentProgress(phase: ComponentDownloadPhase.done));
        return;
      }
      if (isInstalled(spec)) {
        onProgress(const ComponentProgress(phase: ComponentDownloadPhase.done));
        return;
      }
      final dir = installDir(spec);
      await dir.create(recursive: true);
      final endpoint = hfEndpoint;
      bool isCancelled() => _cancelled.contains(spec.kind);
      var networkReady = false;
      for (final file in spec.files) {
        if (isCancelled()) throw Exception('已取消');
        if (!spec.extract &&
            file.sha256 != null &&
            await _verifyFile(spec, file)) {
          continue;
        }
        if (!networkReady) {
          await ComponentStore.warmUpSystemProxy();
          networkReady = true;
        }
        final url = componentFileUrl(spec, file, endpoint);
        final dest = File(
          _safeChild(
            _downloadDir(spec).path,
            file.relativePath.replaceAll('/', '_').replaceAll('\\', '_'),
          ),
        );
        await dest.parent.create(recursive: true);
        await _downloadWithResume(
          url,
          dest,
          file.expectedBytes ?? file.minBytes,
          expectedBytes: file.expectedBytes,
          fileLabel: file.relativePath,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        if (file.expectedBytes != null &&
            await dest.length() != file.expectedBytes) {
          await _discardDownload(dest);
          throw FileSystemException('Component size mismatch', dest.path);
        }
        Map<String, Object>? checked;
        if (file.sha256 != null) {
          checked = await _checkFile(dest, file);
          if (checked == null) {
            await _discardDownload(dest);
            throw FileSystemException(
              'Component SHA-256 or size mismatch',
              dest.path,
            );
          }
        }
        if (isCancelled()) throw Exception('已取消');
        if (spec.extract) {
          onProgress(
            const ComponentProgress(phase: ComponentDownloadPhase.extracting),
          );
          await _extractZip(dest, dir);
          await dest.delete();
        } else {
          final target = _installedFile(spec, file);
          await target.parent.create(recursive: true);
          await dest.rename(target.path);
          if (checked != null) await _writeReceipt(target, file, checked);
        }
      }
      if (!isInstalled(spec)) {
        throw FileSystemException(
          'Component installation is incomplete',
          dir.path,
        );
      }
      onProgress(const ComponentProgress(phase: ComponentDownloadPhase.done));
    } on Object catch (e) {
      onProgress(
        ComponentProgress(
          phase: ComponentDownloadPhase.failed,
          error: e.toString(),
        ),
      );
      rethrow;
    }
  }

  Future<void> _downloadWithResume(
    String url,
    File dest,
    int minBytes, {
    int? expectedBytes,
    required String fileLabel,
    required void Function(ComponentProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    var received = 0;
    if (dest.existsSync()) {
      received = dest.lengthSync();
      if (received >= minBytes) {
        // Already fully downloaded in a previous pass.
        return;
      }
    }

    // Mirror/proxy ladder, Transub-style: try every candidate in order and
    // only fail when all of them do. HuggingFace URLs alternate official ↔
    // hf-mirror; GitHub Release URLs get gh-proxy prefixes appended.
    final candidates = _candidateUrls(url);
    Object? lastError;
    try {
      for (final candidate in candidates) {
        if (isCancelled != null && isCancelled()) {
          throw Exception('已取消');
        }
        try {
          received = await _downloadSingle(
            candidate,
            dest,
            minBytes,
            expectedBytes: expectedBytes,
            resumeFrom: received,
            fileLabel: fileLabel,
            onProgress: onProgress,
            isCancelled: isCancelled,
          );
          if (received >= minBytes) return;
          lastError = HttpException(
            'download incomplete: $fileLabel got $received < $minBytes',
          );
        } on _DownloadIntegrityException {
          await _discardDownload(dest);
          rethrow;
        } on Object catch (e) {
          lastError = e;
          received = dest.existsSync() ? dest.lengthSync() : 0;
        }
      }
      throw lastError ??
          HttpException('all download candidates failed for $fileLabel');
    } finally {
      _closeStrayClients();
    }
  }

  final List<HttpClient> _liveClients = [];

  /// Hosts reachable directly (and fast) from mainland networks — routing
  /// them through a local VPN proxy adds a slow hop (measured 76 MB/s direct
  /// vs 1 MB/s via proxy). Only origin hosts need the system proxy.
  static const _kDirectOkHosts = <String>{
    'gh-proxy.com',
    'ghfast.top',
    'mirror.ghproxy.com',
    'hf-mirror.com',
    'www.modelscope.cn',
    'modelscope.cn',
  };

  static String? _cachedSystemProxy;
  static bool _proxyProbed = false;
  static Future<void>? _proxyProbe;

  /// Resolves the Windows system proxy once, asynchronously and with a hard
  /// deadline.
  ///
  /// MUST be awaited before a download starts. [HttpClient.findProxy] is
  /// invoked *synchronously* by the HTTP stack for every redirect hop, so it
  /// may only ever read the cached value: spawning `reg` from inside that
  /// callback freezes the whole UI isolate (a blocked/sandboxed child process
  /// never returns, and no `.timeout` can fire because timers need the event
  /// loop that is already blocked).
  static Future<void> warmUpSystemProxy() {
    if (_proxyProbed) return Future<void>.value();
    return _proxyProbe ??= _resolveSystemProxy();
  }

  static Future<void> _resolveSystemProxy() async {
    try {
      final query = await Process.run(
        'reg',
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyServer',
        ],
        stdoutEncoding: systemEncoding,
        stderrEncoding: systemEncoding,
      ).timeout(const Duration(seconds: 3));
      _cachedSystemProxy = query.exitCode == 0
          ? _parseProxyServer(query.stdout.toString())
          : null;
    } on Object {
      // No proxy, or `reg` unavailable/blocked — direct connections only.
      _cachedSystemProxy = null;
    }
    _proxyProbed = true;
  }

  static String? _parseProxyServer(String stdout) {
    final match = RegExp(r'ProxyServer\s+REG_SZ\s+(\S+)').firstMatch(stdout);
    if (match == null) return null;
    final raw = match.group(1)!;
    // "http=...;https=...;ftp=..." per-protocol form → take https/http.
    String hostPort = raw;
    if (raw.contains(';') || raw.contains('=')) {
      final parts = Map.fromEntries(
        raw.split(';').map((p) {
          final i = p.indexOf('=');
          return i < 0
              ? MapEntry(p, p)
              : MapEntry(p.substring(0, i), p.substring(i + 1));
        }),
      );
      hostPort = parts['https'] ?? parts['http'] ?? '';
    }
    if (!hostPort.contains(':')) return null;
    return 'PROXY $hostPort';
  }

  /// Whether [host] should bypass the system proxy entirely — including the
  /// domestic CDN hosts those mirrors redirect to (e.g.
  /// `cdn-lfs-cn-1.modelscope.cn`).
  static bool _isDirectHost(String host) {
    if (_kDirectOkHosts.contains(host)) return true;
    return host.endsWith('.modelscope.cn') || host.endsWith('.hf-mirror.com');
  }

  static void _prepareRequest(HttpClientRequest request, String url) {
    request.headers.set(HttpHeaders.acceptHeader, '*/*');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final host = Uri.parse(url).host.toLowerCase();
    if (host == 'modelscope.cn' || host.endsWith('.modelscope.cn')) {
      request.headers.set(HttpHeaders.refererHeader, 'https://modelscope.cn/');
    }
  }

  static int? _rangeTotal(HttpClientResponse response, int start) {
    final range = response.headers.value(HttpHeaders.contentRangeHeader);
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range ?? '');
    if (match == null || int.parse(match.group(1)!) != start) {
      throw HttpException('Invalid Content-Range: $range');
    }
    final end = int.parse(match.group(2)!);
    final total = int.parse(match.group(3)!);
    if (end < start ||
        end >= total ||
        (response.contentLength >= 0 &&
            response.contentLength != end - start + 1)) {
      throw HttpException('Invalid Content-Range length: $range');
    }
    return total;
  }

  HttpClient _newClient(String url) {
    final client = HttpClient()..autoUncompress = false;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (!_isDirectHost(host)) {
      // Read-only: must never spawn a process here (see warmUpSystemProxy).
      final proxy = _cachedSystemProxy;
      if (proxy != null) client.findProxy = (uri) => proxy;
    }
    client.connectionTimeout = const Duration(seconds: 15);
    client.idleTimeout = const Duration(seconds: 45);
    _liveClients.add(client);
    return client;
  }

  void _closeStrayClients() {
    for (final c in List<HttpClient>.of(_liveClients)) {
      c.close(force: true);
    }
    _liveClients.clear();
  }

  /// Mirrors/accelerator proxies for [url], best-first.
  ///
  /// Hugging Face resolves to a blob CDN that is unreachable on many mainland
  /// networks (Xet `cas-bridge` returns headers, then stalls with zero bytes),
  /// so a ModelScope mirror of the same repo comes FIRST when it exists;
  /// hf-mirror.com and the official host follow as fallbacks. GitHub release
  /// assets gain gh-proxy prefixes, direct last.
  static List<String> _candidateUrls(String url) {
    final seen = <String>{};
    final candidates = <String>[];
    void add(String candidate) {
      if (seen.add(candidate)) candidates.add(candidate);
    }

    final lower = url.toLowerCase();
    final isHf =
        lower.startsWith(kHfOfficial) || lower.startsWith(kHfChinaMirror);
    if (isHf) {
      final modelScope = _modelScopeUrl(url);
      if (modelScope != null) add(modelScope);
      add(url.replaceFirst(kHfChinaMirror, kHfOfficial));
      add(url.replaceFirst(kHfOfficial, kHfChinaMirror));
    } else if (lower.contains('github.com') &&
        lower.contains('/releases/download/')) {
      for (final prefix in _kGitHubProxyPrefixes) {
        add('$prefix$url');
      }
      add(url);
    } else {
      add(url);
    }
    return candidates;
  }

  /// ModelScope equivalent of a Hugging Face resolve link, or `null` when the
  /// URL is not one. `owner/repo/resolve/main/file` → the same repo/revision
  /// on `modelscope.cn`, which serves from domestic CDN nodes.
  static String? _modelScopeUrl(String url) {
    final match = RegExp(
      r'^https?://(?:huggingface\.co|hf-mirror\.com)/([^/]+)/([^/]+)/resolve/(?:main|master)/(.+)$',
    ).firstMatch(url);
    if (match == null) return null;
    return 'https://www.modelscope.cn/models/${match.group(1)}/'
        '${match.group(2)}/resolve/master/${match.group(3)}';
  }

  static const _kGitHubProxyPrefixes = <String>[
    'https://gh-proxy.com/',
    'https://ghfast.top/',
    'https://mirror.ghproxy.com/',
  ];

  /// One attempt at [url]; returns received bytes. Large files go through
  /// parallel range chunks (accelerator mirrors throttle per connection —
  /// 2 connections doubled throughput in testing); small files / range-less
  /// servers fall back to a single stream.
  static bool _isGzipResponse(HttpClientResponse response) =>
      response.headers
          .value(HttpHeaders.contentEncodingHeader)
          ?.toLowerCase() ==
      'gzip';

  Future<int> _downloadSingle(
    String url,
    File dest,
    int minBytes, {
    int? expectedBytes,
    required int resumeFrom,
    required String fileLabel,
    required void Function(ComponentProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final client = _newClient(url);
    try {
      // Range capability probe with a SMALL bounded range: some CDN
      // frontends mishandle open-ended ranges (`bytes=N-`), and a 206 probe
      // for the full remaining body is dangerous to drain (the original
      // "stuck forever" bug). Content-Range reveals the true total size.
      final probe = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 15));
      _prepareRequest(probe, url);
      probe.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=$resumeFrom-${resumeFrom + (1 << 20)}',
      );
      final probeResponse = await probe.close().timeout(
        const Duration(seconds: 45),
        onTimeout: () => throw TimeoutException('no response: $url'),
      );
      final status = probeResponse.statusCode;
      if (status == 416) {
        final range = probeResponse.headers.value(
          HttpHeaders.contentRangeHeader,
        );
        final total = int.tryParse((range ?? '').split('/').last);
        if (expectedBytes != null && total != expectedBytes) {
          throw const _DownloadIntegrityException('Remote size mismatch');
        }
        if (total == resumeFrom && resumeFrom >= minBytes) return resumeFrom;
        throw HttpException('range not satisfiable: $url');
      }
      if (status != 200 && status != 206) {
        throw HttpException('HTTP $status for $url');
      }
      if (_isGzipResponse(probeResponse)) {
        await probeResponse.listen(null).cancel();
        return await _downloadStream(
          url,
          dest,
          minBytes,
          expectedBytes: expectedBytes,
          resumeFrom: resumeFrom,
          forceFullRequest: true,
          fileLabel: fileLabel,
          onProgress: onProgress,
        );
      }
      // Discard the small probe body (bounded to 1 MB by the range above).
      final sub = probeResponse.listen(null);
      try {
        await sub.cancel();
      } on Object {
        // Cancel is best-effort; the force close below finishes the job.
      }

      // "Content-Range: bytes <start>-<end>/<total>"
      final total = status == 206
          ? _rangeTotal(probeResponse, resumeFrom)!
          : probeResponse.contentLength;
      if (expectedBytes != null && total >= 0 && total != expectedBytes) {
        throw _DownloadIntegrityException(
          'Remote size mismatch: $total != $expectedBytes',
        );
      }
      final remaining = total - resumeFrom;
      if (status == 206 && total > 0 && remaining >= _kParallelMinBytes) {
        return await _downloadParallel(
          url,
          dest,
          resumeFrom: resumeFrom,
          total: total,
          fileLabel: fileLabel,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
      }
      return await _downloadStream(
        url,
        dest,
        minBytes,
        expectedBytes: expectedBytes,
        resumeFrom: resumeFrom,
        fileLabel: fileLabel,
        onProgress: onProgress,
      );
    } finally {
      client.close(force: true);
      _liveClients.remove(client);
    }
  }

  static const _kParallelChunks = 16;
  static const _kParallelMinBytes = 64 << 20; // 64 MB

  /// Parallel segmented download. EVERY chunk — including chunk 0 — lands in
  /// `dest.partN` files; [dest] keeps only the single-stream resume prefix
  /// `[0, base)` and stays untouched during the run. A `dest.meta` sidecar
  /// records the layout (url/total/base/chunkLen): if a later run's layout
  /// differs, stale part files are discarded instead of corrupting assembly.
  Future<int> _downloadParallel(
    String url,
    File dest, {
    required int resumeFrom,
    required int total,
    required String fileLabel,
    required void Function(ComponentProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final base = resumeFrom;
    final remaining = total - base;
    final chunkLen = remaining ~/ _kParallelChunks;
    final metaFile = File('${dest.path}.meta');

    // Validate or reset the part-file layout against this run's parameters.
    var layoutOk = false;
    if (metaFile.existsSync()) {
      try {
        final meta = jsonDecode(metaFile.readAsStringSync()) as Map;
        layoutOk =
            meta['url'] == url &&
            meta['total'] == total &&
            meta['base'] == base &&
            meta['chunkLen'] == chunkLen;
      } on Object {
        layoutOk = false;
      }
    }
    if (!layoutOk) {
      for (var i = 0; i < _kParallelChunks; i++) {
        final part = File('${dest.path}.part$i');
        if (part.existsSync()) part.deleteSync();
      }
    }
    metaFile.writeAsStringSync(
      jsonEncode({
        'url': url,
        'total': total,
        'base': base,
        'chunkLen': chunkLen,
      }),
    );

    Future<void> pullChunk(int index, int start, int end) async {
      final target = File('${dest.path}.part$index');
      for (var attempt = 1; attempt <= 4; attempt++) {
        if (isCancelled != null && isCancelled()) {
          throw Exception('已取消');
        }
        var offset = 0;
        if (target.existsSync()) offset = target.lengthSync();
        if (offset > end - start) {
          await target.delete();
          offset = 0;
        }
        if (offset == end - start) return;
        final client = _newClient(url);
        try {
          final request = await client
              .getUrl(Uri.parse(url))
              .timeout(const Duration(seconds: 15));
          _prepareRequest(request, url);
          request.headers.set(
            HttpHeaders.rangeHeader,
            'bytes=${start + offset}-${end - 1}',
          );
          final response = await request.close().timeout(
            const Duration(seconds: 45),
            onTimeout: () => throw TimeoutException('chunk stall: $url'),
          );
          if (response.statusCode != 206) {
            throw HttpException('HTTP ${response.statusCode} chunk $index');
          }
          if (_rangeTotal(response, start + offset) != total ||
              response.contentLength != end - start - offset) {
            throw HttpException('Invalid chunk range $index');
          }
          final sink = target.openWrite(mode: FileMode.append);
          try {
            await for (final chunk in response.timeout(
              const Duration(seconds: 45),
              onTimeout: (s) {
                s.addError(TimeoutException('chunk stalled: $url'));
                s.close();
              },
            )) {
              sink.add(chunk);
            }
          } finally {
            await sink.flush();
            await sink.close();
          }
          if (target.lengthSync() == end - start) return;
          throw HttpException('chunk $index incomplete');
        } on Object {
          if (attempt == 4) rethrow;
          await Future<void>.delayed(Duration(seconds: 2 * attempt));
        } finally {
          client.close(force: true);
          _liveClients.remove(client);
        }
      }
    }

    var lastTick = DateTime.now();
    var lastBytes = base;
    var lastSpeed = 0;
    int receivedNow() {
      var received = base;
      for (var i = 0; i < _kParallelChunks; i++) {
        final part = File('${dest.path}.part$i');
        if (part.existsSync()) received += part.lengthSync();
      }
      return received.clamp(0, total);
    }

    final reporter = Timer.periodic(const Duration(milliseconds: 500), (_) {
      try {
        final received = receivedNow();
        final now = DateTime.now();
        final elapsed = now.difference(lastTick).inMilliseconds;
        if (elapsed > 0) {
          lastSpeed = ((received - lastBytes) * 1000) ~/ elapsed;
          lastTick = now;
          lastBytes = received;
        }
        onProgress(
          ComponentProgress(
            phase: ComponentDownloadPhase.downloading,
            receivedBytes: received,
            totalBytes: total,
            fileLabel: fileLabel,
            // Always report; UI decides how to render (never leave the user
            // guessing whether the download is alive).
            speedBps: lastSpeed < 0 ? 0 : lastSpeed,
          ),
        );
      } on Object {
        // Reporter must never break the download.
      }
    });
    try {
      final futures = <Future<void>>[];
      for (var i = 0; i < _kParallelChunks; i++) {
        final start = base + i * chunkLen;
        final end = i == _kParallelChunks - 1
            ? total
            : base + (i + 1) * chunkLen;
        futures.add(pullChunk(i, start, end));
      }
      await Future.wait(futures);
    } finally {
      reporter.cancel();
    }

    final assembled = File(
      _safeChild(dest.parent.path, '${p.basename(dest.path)}.assembling'),
    );
    final sink = assembled.openWrite();
    try {
      if (base > 0) await sink.addStream(dest.openRead(0, base));
      for (var i = 0; i < _kParallelChunks; i++) {
        final part = File('${dest.path}.part$i');
        if (!part.existsSync()) throw HttpException('missing chunk file $i');
        await sink.addStream(part.openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (await assembled.length() != total) {
      throw const _DownloadIntegrityException(
        'assembled download size mismatch',
      );
    }
    await assembled.rename(dest.path);
    for (var i = 0; i < _kParallelChunks; i++) {
      await File('${dest.path}.part$i').delete();
    }
    if (metaFile.existsSync()) metaFile.deleteSync();
    return total;
  }

  /// Single-stream fallback (small files, or servers without range support).
  Future<int> _downloadStream(
    String url,
    File dest,
    int minBytes, {
    int? expectedBytes,
    required int resumeFrom,
    bool forceFullRequest = false,
    required String fileLabel,
    required void Function(ComponentProgress) onProgress,
  }) async {
    final client = _newClient(url);
    try {
      var received = resumeFrom;
      while (true) {
        final request = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 15));
        _prepareRequest(request, url);
        if (received > 0 && !forceFullRequest) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
        }
        final response = await request.close().timeout(
          const Duration(seconds: 45),
          onTimeout: () => throw TimeoutException('no response: $url'),
        );
        if (response.statusCode == 416) {
          final range = response.headers.value(HttpHeaders.contentRangeHeader);
          final total = int.tryParse((range ?? '').split('/').last);
          if (expectedBytes != null && total != expectedBytes) {
            throw const _DownloadIntegrityException('Remote size mismatch');
          }
          if (total == received && received >= minBytes) return received;
          throw HttpException('range not satisfiable: $url');
        }
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw HttpException('HTTP ${response.statusCode} for $url');
        }

        // When the server ignores Range (200 + full body), restart.
        if (response.statusCode == 200 && received > 0) {
          received = 0;
          await dest.writeAsBytes([], mode: FileMode.write);
        }

        final compressed = _isGzipResponse(response);
        if (compressed && response.statusCode == 206) {
          throw HttpException(
            'Compressed partial response cannot be resumed: $url',
          );
        }
        final total = compressed
            ? expectedBytes ?? -1
            : response.statusCode == 206
            ? _rangeTotal(response, received)!
            : response.contentLength;
        if (expectedBytes != null && total >= 0 && total != expectedBytes) {
          throw _DownloadIntegrityException(
            'Remote size mismatch: $total != $expectedBytes',
          );
        }
        final sink = dest.openWrite(mode: FileMode.append);
        try {
          // Stall guard: any 45s gap between chunks aborts this candidate
          // (error surfaces into the ladder and the next mirror resumes).
          var lastTick = DateTime.now();
          var lastBytes = received;
          final payload = compressed ? gzip.decoder.bind(response) : response;
          await for (final chunk in payload.timeout(
            const Duration(seconds: 45),
            onTimeout: (sink) {
              sink.addError(TimeoutException('stalled: $url'));
              sink.close();
            },
          )) {
            received += chunk.length;
            sink.add(chunk);
            final now = DateTime.now();
            if (now.difference(lastTick).inMilliseconds >= 500) {
              final speed =
                  ((received - lastBytes) * 1000) ~/
                  now.difference(lastTick).inMilliseconds;
              lastTick = now;
              lastBytes = received;
              onProgress(
                ComponentProgress(
                  phase: ComponentDownloadPhase.downloading,
                  receivedBytes: received,
                  totalBytes: total > 0 ? total : 0,
                  fileLabel: fileLabel,
                  speedBps: speed,
                ),
              );
            } else {
              onProgress(
                ComponentProgress(
                  phase: ComponentDownloadPhase.downloading,
                  receivedBytes: received,
                  totalBytes: total > 0 ? total : 0,
                  fileLabel: fileLabel,
                ),
              );
            }
          }
        } finally {
          await sink.flush();
          await sink.close();
        }

        if (compressed && expectedBytes != null && received != expectedBytes) {
          throw _DownloadIntegrityException(
            'Decoded size mismatch: $received != $expectedBytes',
          );
        }
        if (total > 0 && received < total) {
          continue; // connection dropped mid-body — resume loop
        }
        if (expectedBytes != null && received != expectedBytes) {
          throw _DownloadIntegrityException(
            'Downloaded size mismatch: $received != $expectedBytes',
          );
        }
        if (received >= minBytes) {
          return received;
        }
        throw HttpException(
          'download incomplete: $fileLabel got $received < $minBytes',
        );
      }
    } finally {
      client.close(force: true);
      _liveClients.remove(client);
    }
  }

  /// Manual import: validate and install a user-downloaded archive (e.g.
  /// fetched from the GitHub release with a proper download manager). No
  /// network involved — verify, extract, mark done.
  Future<void> importArchive(
    ComponentSpec spec,
    String zipPath,
    void Function(ComponentProgress) onProgress,
  ) => _runOperation(spec.kind, () {
    if (spec.kind == ComponentKind.asrRuntime &&
        spec.host == kComponentsReleaseBase) {
      return _updateRuntimeImpl(
        kCurrentWhisperRuntimeRelease,
        onProgress,
        archivePath: zipPath,
      );
    }
    return _importArchiveImpl(spec, zipPath, onProgress);
  });

  Future<void> _importArchiveImpl(
    ComponentSpec spec,
    String zipPath,
    void Function(ComponentProgress) onProgress,
  ) async {
    try {
      if (spec.isBundled ||
          (!spec.extract && spec.files.any((file) => file.sha256 != null))) {
        throw UnsupportedError(
          'Component does not accept archive installation',
        );
      }
      final file = File(zipPath);
      if (!file.existsSync()) {
        throw Exception('找不到文件：$zipPath');
      }
      if (!zipPath.toLowerCase().endsWith('.zip')) {
        throw Exception('请选择 .zip 压缩包');
      }
      final minBytes = spec.files
          .map((f) => f.minBytes)
          .reduce((a, b) => a < b ? a : b);
      if (file.lengthSync() < minBytes) {
        throw Exception(
          '文件不完整（${_fmtSize(file.lengthSync())}，应为约 ${_fmtSize(minBytes)}）'
          '——请重新下载完整压缩包',
        );
      }
      onProgress(
        const ComponentProgress(phase: ComponentDownloadPhase.extracting),
      );
      final dir = installDir(spec);
      await dir.create(recursive: true);
      await _extractZip(file, dir);
      if (spec.archiveEntry != null && installedEntryPath(spec) == null) {
        throw Exception('压缩包内容不对：缺少 ${spec.archiveEntry}');
      }
      onProgress(const ComponentProgress(phase: ComponentDownloadPhase.done));
    } on Object catch (e) {
      onProgress(
        ComponentProgress(
          phase: ComponentDownloadPhase.failed,
          error: e.toString(),
        ),
      );
      rethrow;
    }
  }

  static String _fmtSize(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var u = 0;
    while (v >= 1024 && u < units.length - 1) {
      v /= 1024;
      u++;
    }
    return '${v.toStringAsFixed(1)} ${units[u]}';
  }

  Future<void> _extractZip(File zip, Directory destDir) async {
    final input = InputFileStream(zip.path);
    try {
      final archive = ZipDecoder().decodeStream(input);
      await extractArchiveToDisk(archive, destDir.path);
    } finally {
      await input.close();
    }
  }
}

final class _DownloadIntegrityException implements Exception {
  const _DownloadIntegrityException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Last progress event per component for UI (stream-based widgets).
final class ComponentProgressNotifier
    extends Notifier<Map<ComponentKind, ComponentProgress>> {
  @override
  Map<ComponentKind, ComponentProgress> build() => const {};

  void update(ComponentKind kind, ComponentProgress progress) {
    state = {...state, kind: progress};
  }
}

final componentProgressProvider =
    NotifierProvider<
      ComponentProgressNotifier,
      Map<ComponentKind, ComponentProgress>
    >(ComponentProgressNotifier.new);

final componentRootSettingProvider = FutureProvider<String?>((ref) async {
  final db = settingsDatabaseFor(ref, SettingsKeys.localComponentsRoot);
  return db.settingsDao.readSetting(SettingsKeys.localComponentsRoot);
});

final componentStoreProvider = Provider<ComponentStore>((ref) {
  final root = ref.watch(componentRootSettingProvider).valueOrNull;
  return ComponentStore(rootOverride: root);
});

/// Snapshot of installed state for all components.
final componentInstalledProvider = Provider<Map<ComponentKind, bool>>((ref) {
  final store = ref.watch(componentStoreProvider);
  return {
    for (final spec in kComponentSpecs) spec.kind: store.isInstalled(spec),
  };
});
