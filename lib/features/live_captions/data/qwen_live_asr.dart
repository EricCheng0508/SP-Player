/// Live captions on the native Qwen3-ASR engine.
///
/// The sidecar serves **named** streaming sessions (`/v1/live/*` plus an
/// `X-SP-Live-Session` header): audio is pushed while it is captured and the
/// engine emits committed text plus a short unfixed tail at every ~2 s decode
/// round. Each capture source owns one named session, so the text a callback
/// carries always belongs to the source that produced it — the shared-session
/// design could only guess, and stamped every line with the first active
/// source.
///
/// The sidecar still runs one decode at a time (a session holds the engine lock
/// for its whole life), so a second session is admitted as `waiting` and its
/// audio is dropped rather than queued: replaying a backlog minutes late is
/// worse than a gap.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/data/live_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_line_splitter.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';

final _log = logNamed('qwen-live');

/// Header that names the sidecar session this stream talks to.
const kLiveSessionHeader = 'X-SP-Live-Session';

/// Qwen3-ASR streaming engine for the live-caption page.
final class QwenLiveAsr implements LiveStreamingAsr, LiveCapabilityReporting {
  QwenLiveAsr._(
    this._service,
    this.sessionId,
    this._onPartial,
    this._onFinal,
    this._onFatal,
  ) {
    _poller = Timer.periodic(
      const Duration(milliseconds: 160),
      (_) => unawaited(_poll()),
    );
  }

  /// Capabilities of the current sidecar: one decode at a time, with the
  /// waiting state reported and text revisions numbered.
  static const capabilities = LiveStreamingCapabilities(
    maxConcurrentSessions: 2,
    reportsWaiting: true,
    reportsRevision: true,
  );

  static Future<QwenLiveAsr?> tryCreate({
    required String sessionId,
    ComponentStore? store,
    String langTag = 'auto',
    QwenAsrService? service,
    required LivePartialCallback onPartial,
    required LiveFinalCallback onFinal,
    required LiveEngineErrorCallback onFatal,
  }) async {
    final resolved =
        service ??
        QwenAsrService.forStore(store ?? ComponentStore(rootOverride: null));
    resolved.activate();
    try {
      // An injected service (tests) points at an already-running endpoint.
      if (service == null) await resolved.ensure();
      final admitted = await _start(resolved, sessionId, langTag);
      if (admitted == null) return null;
      _log.info(
        'live session "$sessionId" started '
        '(lang=$langTag, waiting=${!admitted})',
      );
      final stream = QwenLiveAsr._(
        resolved,
        sessionId,
        onPartial,
        onFinal,
        onFatal,
      );
      stream._waiting = !admitted;
      return stream;
    } on Object catch (error, stack) {
      _log.warning('live session start failed: $error', error, stack);
      return null;
    }
  }

  /// Opens the named session. Returns its initial admission state, or null when
  /// the sidecar refused it.
  static Future<bool?> _start(
    QwenAsrService service,
    String sessionId,
    String langTag,
  ) async {
    final response = await service.client
        .post(
          Uri.parse('${service.baseUrl}/live/start'),
          headers: {
            ...service.headers,
            kLiveSessionHeader: sessionId,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'session': sessionId, 'language': langTag}),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      _log.warning(
        'live session "$sessionId" rejected: ${response.statusCode} '
        '${response.body}',
      );
      return null;
    }
    // `waiting` is known at admission time: starting as "active" would push a
    // few hundred ms of audio the engine cannot decode yet.
    final data = jsonDecode(response.body);
    return data is Map && data['waiting'] == true ? false : true;
  }

  final QwenAsrService _service;

  /// Name of this stream on the sidecar; also the identity in every log line.
  final String sessionId;
  final LivePartialCallback _onPartial;
  final LiveFinalCallback _onFinal;
  final LiveEngineErrorCallback _onFatal;

  @override
  LiveStreamingCapabilities get liveCapabilities => capabilities;

  final _queue = <Uint8List>[];
  bool _pushing = false;
  bool _polling = false;
  bool _closed = false;
  bool _failed = false;
  Timer? _poller;
  var _revision = 0;

  /// True while the sidecar has admitted this session but another one holds
  /// the engine. Audio is dropped instead of queued, so nothing replays late.
  var _waiting = false;
  var _droppedBytes = 0;

  final _splitter = LiveLineSplitter();

  /// Text currently shown as the in-flight partial.
  var _shown = '';

  /// Latest server view.
  var _stable = '';
  var _partial = '';

  var _speech = Duration.zero;
  var _silence = Duration.zero;

  Map<String, String> get _headers => {
    ..._service.headers,
    kLiveSessionHeader: sessionId,
  };

  @override
  void feedPcm(Uint8List chunk) {
    if (_closed || _failed) return;
    _trackLevel(chunk);
    if (_waiting) {
      // No decode slot yet: dropping keeps the transcript aligned with the
      // audio the engine actually decodes.
      _droppedBytes += chunk.length;
      return;
    }
    _queue.add(chunk);
    if (!_pushing) unawaited(_pump());
  }

  void _trackLevel(Uint8List chunk) {
    final samples = chunk.length ~/ 2;
    if (samples == 0) return;
    final data = ByteData.view(chunk.buffer, chunk.offsetInBytes, chunk.length);
    var sum = 0.0;
    for (var i = 0; i < samples; i++) {
      final value = data.getInt16(i * 2, Endian.little);
      sum += value * value;
    }
    final rms = math.sqrt(sum / samples);
    final duration = Duration(
      milliseconds: (samples * 1000 / 16000).round().clamp(1, 4000),
    );
    if (rms >= kLiveSpeechRms) {
      _speech += duration;
      _silence = Duration.zero;
    } else {
      _silence += duration;
    }
  }

  Future<void> _pump() async {
    _pushing = true;
    try {
      while (_queue.isNotEmpty && !_closed && !_failed) {
        if (_waiting) return;
        final chunk = _queue.removeAt(0);
        final response = await _service.client
            .post(
              Uri.parse('${_service.baseUrl}/live/audio'),
              headers: _headers,
              body: chunk,
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 202) {
          _log.warning(
            'live session "$sessionId" audio rejected: '
            '${response.statusCode} ${response.body}',
          );
          if (response.statusCode == 409) _fail('live session ended');
          return;
        }
      }
    } on Object catch (error, stack) {
      if (!_closed) {
        _log.warning(
          'live session "$sessionId" push failed: $error',
          error,
          stack,
        );
        _fail(error);
      }
    } finally {
      _pushing = false;
    }
  }

  Future<void> _poll() async {
    if (_closed || _failed || _polling) return;
    _polling = true;
    try {
      final response = await _service.client
          .get(Uri.parse('${_service.baseUrl}/live/state'), headers: _headers)
          .timeout(const Duration(milliseconds: 900));
      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body);
      if (data is! Map) return;
      if (data['missing'] == true) {
        _fail(StateError('live session "$sessionId" is gone'));
        return;
      }
      final error = data['error'];
      if (error is String && error.isNotEmpty) {
        _fail(StateError(error));
        return;
      }
      _waiting = data['waiting'] == true && data['active'] != true;
      final dropped = (data['dropped_bytes'] as num?)?.toInt() ?? 0;
      if (dropped != _droppedBytes) {
        _droppedBytes = dropped;
        _log.fine(
          'live session "$sessionId" waited for the engine '
          '($dropped audio bytes dropped)',
        );
      }
      // A slow response must not overwrite a newer one: revisions are
      // monotonic, so a lower value is stale by definition.
      final revision = (data['revision'] as num?)?.toInt() ?? 0;
      if (revision < _revision) return;
      _revision = revision;
      _apply(
        '${data['stable'] ?? ''}',
        '${data['partial'] ?? ''}',
        revision: revision,
        generation: (data['generation'] as num?)?.toInt(),
      );
    } on Object catch (error) {
      _log.fine('live session "$sessionId" state unavailable: $error');
    } finally {
      _polling = false;
    }
  }

  void _apply(String stable, String partial, {int? revision, int? generation}) {
    _stable = stable;
    _partial = partial;
    _emit(force: false, revision: revision, generation: generation);
  }

  void _emit({required bool force, int? revision, int? generation}) {
    final update = _splitter.accept(
      _stable,
      _partial,
      speech: _speech,
      silence: _silence,
      force: force,
      revision: revision,
      generation: generation,
    );
    if (update.partial != _shown) {
      _shown = update.partial;
      _onPartial(update.partial);
    }
    final line = update.finalText;
    if (line == null) return;
    _shown = '';
    _speech = Duration.zero;
    _silence = Duration.zero;
    _onFinal(line.trim());
  }

  void _fail(Object error) {
    if (_failed || _closed) return;
    _failed = true;
    _poller?.cancel();
    _queue.clear();
    _onFatal(error);
  }

  @override
  void reset() {
    if (_closed) return;
    _emit(force: true, revision: _revision);
  }

  @override
  Future<void> finish() async {
    if (_closed) return;
    _poller?.cancel();
    // The stop endpoint runs the final decode round and returns the complete
    // text; commit that instead of only what the last poll happened to see, so
    // the closing words are not lost.
    final text = await _stopSession();
    if (text != null && text.isNotEmpty) {
      _stable = text;
      _partial = '';
    }
    _emit(force: true, revision: _revision);
  }

  Future<String?> _stopSession() async {
    try {
      final response = await _service.client
          .post(Uri.parse('${_service.baseUrl}/live/stop'), headers: _headers)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      final text = data['text'];
      return text is String ? text : null;
    } on Object catch (error) {
      _log.fine('live session "$sessionId" stop unavailable: $error');
      return null;
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _poller?.cancel();
    _queue.clear();
  }
}
