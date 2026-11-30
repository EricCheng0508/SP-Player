/// Live captions on the native Qwen3-ASR 1.7B engine.
///
/// The sidecar opens a real streaming session (`/v1/live/*`): audio is pushed
/// while it is captured and the engine emits committed text plus a short
/// unfixed tail at every ~2 s decode round. The session lives on the sidecar's
/// own thread because it holds the inference lock for its whole lifetime, so
/// the HTTP loop (and batch transcription) never blocks on a decode.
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

/// Qwen3-ASR 1.7B streaming engine for the live-caption page.
final class QwenLiveAsr implements LiveStreamingAsr {
  QwenLiveAsr._(this._service, this._onPartial, this._onFinal, this._onFatal) {
    _poller = Timer.periodic(
      const Duration(milliseconds: 160),
      (_) => unawaited(_poll()),
    );
  }

  static Future<QwenLiveAsr?> tryCreate({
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
      final response = await resolved.client
          .post(
            Uri.parse('${resolved.baseUrl}/live/start'),
            headers: {...resolved.headers, 'Content-Type': 'application/json'},
            body: jsonEncode({'language': langTag}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 409) {
        // A previous session survived (window closed mid-session, cancelled
        // capture, or an app restart). Clear it and retry once instead of
        // reporting the engine as failed.
        _log.warning(
          'live session busy: ${response.body}; stopping the stale session '
          'and retrying once',
        );
        try {
          await resolved.client
              .post(
                Uri.parse('${resolved.baseUrl}/live/stop'),
                headers: resolved.headers,
              )
              .timeout(const Duration(seconds: 8));
        } on Object catch (error) {
          _log.fine('stale live session stop failed: $error');
        }
        final retried = await resolved.client
            .post(
              Uri.parse('${resolved.baseUrl}/live/start'),
              headers: {
                ...resolved.headers,
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'language': langTag}),
            )
            .timeout(const Duration(seconds: 20));
        if (retried.statusCode != 200) {
          _log.warning(
            'live session still rejected after retry: ${retried.statusCode} '
            '${retried.body}',
          );
          return null;
        }
        _log.info('live session started after clearing a stale session');
        return QwenLiveAsr._(resolved, onPartial, onFinal, onFatal);
      }
      if (response.statusCode != 200) {
        _log.warning(
          'live session rejected: ${response.statusCode} '
          '${response.body}',
        );
        return null;
      }
      _log.info('live session started (lang=$langTag)');
      return QwenLiveAsr._(resolved, onPartial, onFinal, onFatal);
    } on Object catch (error, stack) {
      _log.warning('live session start failed: $error', error, stack);
      return null;
    }
  }

  final QwenAsrService _service;
  final LivePartialCallback _onPartial;
  final LiveFinalCallback _onFinal;
  final LiveEngineErrorCallback _onFatal;

  final _queue = <Uint8List>[];
  bool _pushing = false;
  bool _polling = false;
  bool _closed = false;
  bool _failed = false;
  Timer? _poller;
  var _revision = 0;

  final _splitter = LiveLineSplitter();

  /// Text currently shown as the in-flight partial.
  var _shown = '';

  /// Latest server view.
  var _stable = '';
  var _partial = '';

  var _speech = Duration.zero;
  var _silence = Duration.zero;

  @override
  void feedPcm(Uint8List chunk) {
    if (_closed || _failed) return;
    _trackLevel(chunk);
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
        final chunk = _queue.removeAt(0);
        final response = await _service.client
            .post(
              Uri.parse('${_service.baseUrl}/live/audio'),
              headers: _service.headers,
              body: chunk,
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 202) {
          _log.warning(
            'audio push rejected: ${response.statusCode} '
            '${response.body}',
          );
          if (response.statusCode == 409) {
            _fail('live session ended');
          }
          return;
        }
      }
    } on Object catch (error, stack) {
      if (!_closed) {
        _log.warning('audio push failed: $error', error, stack);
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
          .get(
            Uri.parse('${_service.baseUrl}/live/state'),
            headers: _service.headers,
          )
          .timeout(const Duration(milliseconds: 900));
      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body);
      if (data is! Map) return;
      final error = data['error'];
      if (error is String && error.isNotEmpty) {
        _fail(StateError(error));
        return;
      }
      // A slow response must not overwrite a newer one: the engine's text is
      // monotonic, so a lower revision is stale by definition.
      final revision = (data['revision'] as num?)?.toInt() ?? 0;
      if (revision < _revision) return;
      _revision = revision;
      _apply('${data['stable'] ?? ''}', '${data['partial'] ?? ''}');
    } on Object catch (error) {
      _log.fine('live state unavailable: $error');
    } finally {
      _polling = false;
    }
  }

  void _apply(String stable, String partial) {
    _stable = stable;
    _partial = partial;
    _emit(force: false);
  }

  void _emit({required bool force}) {
    final update = _splitter.accept(
      _stable,
      _partial,
      speech: _speech,
      silence: _silence,
      force: force,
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
    _emit(force: true);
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
    _emit(force: true);
  }

  Future<String?> _stopSession() async {
    try {
      final response = await _service.client
          .post(
            Uri.parse('${_service.baseUrl}/live/stop'),
            headers: _service.headers,
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      final text = data['text'];
      return text is String ? text : null;
    } on Object catch (error) {
      _log.fine('live stop unavailable: $error');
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
