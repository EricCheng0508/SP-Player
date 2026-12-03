library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/platform/hidden_process.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

const kQwenAsrPort = 8010;
const kQwenAsrEngine = 'qwen3-asr-wgpu';
const kQwenAlignmentEngine = 'qwen3-forced-aligner-ultra';

final class QwenAsrFailure implements Exception {
  const QwenAsrFailure(this.messageKey, [this.detail]);

  final String messageKey;
  final String? detail;

  @override
  String toString() => 'QwenAsrFailure($messageKey)';
}

final class QwenAsrReadiness {
  const QwenAsrReadiness.ready(this.health) : errorKey = null;
  const QwenAsrReadiness.unavailable(this.errorKey) : health = null;

  final Map<String, dynamic>? health;
  final String? errorKey;
  bool get isReady => health != null;
}

String _normalizedPath(String path) {
  final normalized = p.normalize(File(path).absolute.path);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

bool qwenAsrHealthIsReady(
  Map<String, dynamic> json, {
  String? modelDir,
  String? alignerDir,
  bool requireAlignment = true,
}) {
  if (json['engine'] != kQwenAsrEngine ||
      json['protocol'] != 1 ||
      json['status'] != 'ok' ||
      json['model_loaded'] != true ||
      (requireAlignment &&
          (json['aligner_loaded'] != true || json['aligner_error'] != null)) ||
      json['error'] != null) {
    return false;
  }
  if (modelDir != null &&
      (json['model_dir'] is! String ||
          _normalizedPath(json['model_dir'] as String) !=
              _normalizedPath(modelDir))) {
    return false;
  }
  if (requireAlignment &&
      alignerDir != null &&
      (json['aligner_dir'] is! String ||
          _normalizedPath(json['aligner_dir'] as String) !=
              _normalizedPath(alignerDir))) {
    return false;
  }
  return true;
}

final _services = <String, QwenAsrService>{};
QwenAsrService? _desiredService;
QwenAsrService? _activeService;

class QwenAsrService {
  QwenAsrService({
    required this.store,
    http.Client? client,
    this.port = kQwenAsrPort,
    this.readinessTimeout = const Duration(seconds: 90),
    this.pollInterval = const Duration(milliseconds: 250),
    Future<bool> Function(String, List<String>, {String? workingDirectory})?
    spawn,
  }) : client = client ?? IOClient(HttpClient()..findProxy = (_) => 'DIRECT'),
       _spawn = spawn ?? spawnHidden,
       token = newRequestId() + newRequestId();

  static QwenAsrService forStore(ComponentStore store) {
    final key = '${_normalizedPath(store.root)}|${store.bundledRoot}';
    return _services.putIfAbsent(key, () => QwenAsrService(store: store));
  }

  static String newRequestId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  final ComponentStore store;
  final http.Client client;
  final String token;
  final int port;
  final Duration readinessTimeout;
  final Duration pollInterval;
  final Future<bool> Function(String, List<String>, {String? workingDirectory})
  _spawn;
  Future<Map<String, dynamic>>? _asrEnsuring;
  Future<Map<String, dynamic>>? _alignmentEnsuring;

  String get baseUrl => 'http://127.0.0.1:$port/v1';
  String get modelDir =>
      store.installDir(specOf(ComponentKind.qwenAsrModel)).path;
  String get alignerDir =>
      store.installDir(specOf(ComponentKind.qwenAlignerModel)).path;
  Map<String, String> get headers => {'Authorization': 'Bearer $token'};

  void activate() => _desiredService = this;

  void requireCurrent() => _requireCurrent();

  void _requireCurrent() {
    if (_desiredService != null && !identical(_desiredService, this)) {
      throw const QwenAsrFailure('asrErrorQwenChanged');
    }
  }

  Future<Map<String, dynamic>?> probe({
    Duration timeout = const Duration(milliseconds: 900),
  }) async {
    try {
      final response = await client
          .get(Uri.parse('http://127.0.0.1:$port/health'), headers: headers)
          .timeout(timeout);
      if (response.statusCode == 401) {
        throw const QwenAsrFailure('asrErrorQwenPortBusy');
      }
      if (response.statusCode != 200) return null;
      final value = jsonDecode(response.body);
      if (value is! Map<String, dynamic> || value['engine'] != kQwenAsrEngine) {
        throw const QwenAsrFailure('asrErrorQwenPortBusy');
      }
      return value;
    } on QwenAsrFailure {
      rethrow;
    } on Object {
      return null;
    }
  }

  Future<Map<String, dynamic>> ensure({bool requireAlignment = true}) {
    if (requireAlignment) {
      return _alignmentEnsuring ??= _ensureAlignment().whenComplete(
        () => _alignmentEnsuring = null,
      );
    }
    return _asrEnsuring ??= _ensureAsr().whenComplete(
      () => _asrEnsuring = null,
    );
  }

  Future<Map<String, dynamic>> _ensureAlignment() async {
    var health = await ensure(requireAlignment: false);
    final spec = specOf(ComponentKind.qwenAlignerModel);
    if (!store.isInstalled(spec) && !await store.verifyInstalled(spec)) {
      throw const QwenAsrFailure('asrErrorQwenAlignerMissing');
    }
    _requireCurrent();
    if (qwenAsrHealthIsReady(
      health,
      modelDir: modelDir,
      alignerDir: alignerDir,
    )) {
      return health;
    }
    try {
      final response = await client
          .post(
            Uri.parse('$baseUrl/models/aligner/ensure'),
            headers: {...headers, 'Content-Type': 'application/json'},
            body: jsonEncode({'model_dir': alignerDir}),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 401) {
        throw const QwenAsrFailure('asrErrorQwenPortBusy');
      }
      if (response.statusCode != 200 && response.statusCode != 202) {
        throw QwenAsrFailure(
          'asrErrorQwenLoadFailed',
          'aligner_load_rejected: ${response.statusCode}',
        );
      }
    } on QwenAsrFailure {
      rethrow;
    } on Object catch (error) {
      throw QwenAsrFailure('asrErrorQwenLoadFailed', '$error');
    }
    final watch = Stopwatch()..start();
    while (watch.elapsed < readinessTimeout) {
      _requireCurrent();
      final probed = await probe();
      if (probed != null) {
        health = probed;
        if (health['aligner_error'] != null || health['error'] != null) {
          throw QwenAsrFailure(
            'asrErrorQwenLoadFailed',
            '${health['aligner_error'] ?? health['error']}',
          );
        }
        if (qwenAsrHealthIsReady(
          health,
          modelDir: modelDir,
          alignerDir: alignerDir,
        )) {
          return health;
        }
      }
      await Future<void>.delayed(pollInterval);
    }
    throw const QwenAsrFailure(
      'asrErrorQwenLoadFailed',
      'aligner_load_timeout',
    );
  }

  Future<Map<String, dynamic>> _ensureAsr() async {
    _requireCurrent();
    final runtime = specOf(ComponentKind.qwenAsrRuntime);
    final exe = store.installedEntryPath(runtime);
    if (exe == null || !store.isInstalled(runtime)) {
      throw const QwenAsrFailure('asrErrorQwenRuntimeMissing');
    }
    final model = specOf(ComponentKind.qwenAsrModel);
    if (!store.isInstalled(model) && !await store.verifyInstalled(model)) {
      throw const QwenAsrFailure('asrErrorQwenModelMissing');
    }
    _requireCurrent();
    if (_activeService != null &&
        !identical(_activeService, this) &&
        _activeService!.port == port) {
      await _activeService!.stop();
    }
    _requireCurrent();
    _activeService = this;
    var health = await probe();
    if (health != null &&
        qwenAsrHealthIsReady(
          health,
          modelDir: modelDir,
          requireAlignment: false,
        )) {
      return health;
    }
    if (health != null && health['error'] != null) {
      throw QwenAsrFailure('asrErrorQwenLoadFailed', '${health['error']}');
    }
    if (health == null) {
      final logFile = File('${store.root}/logs/qwen-asr-runtime.log');
      await logFile.parent.create(recursive: true);
      _requireCurrent();
      final started = await _spawn(exe, [
        '--model',
        modelDir,
        '--token',
        token,
        '--port',
        '$port',
        '--backend',
        'auto',
        '--parent-pid',
        '$pid',
        '--log-file',
        logFile.path,
      ], workingDirectory: File(exe).parent.path);
      if (!started) {
        throw const QwenAsrFailure('asrErrorQwenLoadFailed');
      }
    }
    final watch = Stopwatch()..start();
    while (watch.elapsed < readinessTimeout) {
      _requireCurrent();
      await Future<void>.delayed(pollInterval);
      health = await probe();
      if (health == null) continue;
      if (health['error'] != null) {
        throw QwenAsrFailure('asrErrorQwenLoadFailed', '${health['error']}');
      }
      if (qwenAsrHealthIsReady(
        health,
        modelDir: modelDir,
        requireAlignment: false,
      )) {
        logNamed('local.qwen').info(
          'native ready: asr=${health['asr_device']} aligner=${health['aligner_device']}',
        );
        return health;
      }
    }
    throw const QwenAsrFailure('asrErrorQwenLoadFailed');
  }

  Future<Map<String, dynamic>?> progress(String jobId) async {
    final response = await client
        .get(Uri.parse('$baseUrl/progress'), headers: headers)
        .timeout(const Duration(milliseconds: 900));
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['job_id'] != jobId ||
        data['busy'] != true) {
      return null;
    }
    return data;
  }

  Future<void> cancel(String jobId) async {
    await client
        .post(
          Uri.parse('$baseUrl/cancel'),
          headers: {...headers, 'X-SP-Request-Id': jobId},
        )
        .timeout(const Duration(seconds: 2));
  }

  Future<void> stop() async {
    try {
      await client
          .post(Uri.parse('$baseUrl/shutdown'), headers: headers)
          .timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    } on Object catch (error) {
      logNamed('local.qwen').fine('native shutdown unavailable: $error');
    }
    if (identical(_activeService, this)) _activeService = null;
  }

  Future<void> restart() async {
    await stop();
    activate();
    await ensure();
  }
}

final qwenAsrServiceProvider = FutureProvider<QwenAsrService>((ref) async {
  await ref.watch(componentRootSettingProvider.future);
  if (!ref.mounted) throw const QwenAsrFailure('asrErrorQwenChanged');
  final service = QwenAsrService.forStore(ref.read(componentStoreProvider));
  service.activate();
  return service;
});

final qwenAsrReadinessForProvider =
    StreamProvider.family<QwenAsrReadiness, bool>((
      ref,
      requireAlignment,
    ) async* {
      final installed = ref.watch(componentInstalledProvider);
      var disposed = false;
      ref.onDispose(() => disposed = true);
      final QwenAsrService service;
      try {
        service = await ref.watch(qwenAsrServiceProvider.future);
      } on Object {
        if (!disposed) {
          yield const QwenAsrReadiness.unavailable('asrErrorQwenLoadFailed');
        }
        return;
      }
      if (disposed) return;
      bool refreshInstalled() {
        if (disposed) return true;
        final changed =
            [
              ComponentKind.qwenAsrModel,
              if (requireAlignment) ComponentKind.qwenAlignerModel,
            ].any(
              (kind) =>
                  installed[kind] != service.store.isInstalled(specOf(kind)),
            );
        if (changed) ref.invalidate(componentInstalledProvider);
        return changed || disposed;
      }

      while (!disposed) {
        try {
          final health = await service.ensure(
            requireAlignment: requireAlignment,
          );
          if (refreshInstalled()) return;
          yield QwenAsrReadiness.ready(health);
        } on QwenAsrFailure catch (error) {
          if (refreshInstalled()) return;
          yield QwenAsrReadiness.unavailable(error.messageKey);
          if (error.messageKey.endsWith('Missing')) return;
        } on Object catch (error) {
          if (refreshInstalled()) return;
          logNamed('local.qwen').warning('native readiness failed', error);
          yield const QwenAsrReadiness.unavailable('asrErrorQwenLoadFailed');
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    });

final qwenAsrReadinessProvider = qwenAsrReadinessForProvider(true);
final qwenLiveReadinessProvider = qwenAsrReadinessForProvider(false);

bool isQwenAsrComponentInstalled({
  ComponentStore? store,
  bool requireAlignment = true,
}) {
  final current = store ?? ComponentStore(rootOverride: null);
  return [
    ComponentKind.qwenAsrRuntime,
    ComponentKind.qwenAsrModel,
    if (requireAlignment) ComponentKind.qwenAlignerModel,
  ].every((kind) => current.isInstalled(specOf(kind)));
}

Future<bool> isQwenAsrUp({
  Duration timeout = const Duration(milliseconds: 900),
  ComponentStore? store,
  bool requireAlignment = true,
}) async {
  final service = QwenAsrService.forStore(
    store ?? ComponentStore(rootOverride: null),
  );
  try {
    final data = await service.probe(timeout: timeout);
    return data != null &&
        qwenAsrHealthIsReady(
          data,
          modelDir: service.modelDir,
          alignerDir: service.alignerDir,
          requireAlignment: requireAlignment,
        );
  } on Object {
    return false;
  }
}

Future<void> ensureQwenAsrService({
  ComponentStore? store,
  bool requireAlignment = true,
}) async {
  final service = QwenAsrService.forStore(
    store ?? ComponentStore(rootOverride: null),
  );
  service.activate();
  await service.ensure(requireAlignment: requireAlignment);
}

Future<void> warmUpQwenAsrService({
  ComponentStore? store,
  bool requireAlignment = true,
}) async {
  try {
    await ensureQwenAsrService(
      store: store,
      requireAlignment: requireAlignment,
    );
  } on Object catch (error) {
    logNamed('local.qwen').fine('native warm-up unavailable: $error');
  }
}
