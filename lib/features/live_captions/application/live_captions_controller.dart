/// Live-captions orchestrator: capture process → segmentation → local ASR →
/// optional LLM translation → session state + persistence.
///
/// The capture helper (`sp_audio_capture.exe`, bundled next to the app) pumps
/// 16 kHz mono s16le PCM on stdout. Segments are dispatched to a single
/// sequential worker: the local transcription service serializes requests
/// anyway, and a queue keeps ordering (and therefore readable captions).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/features/ai/application/ai_services.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_whisper_client.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/live_captions/data/audio_segmenter.dart';
import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';

part 'live_captions_controller.g.dart';

final _log = logNamed('liveCaptions');

abstract interface class LiveCaptionCapture {
  LiveCaptionSource get source;
  Future<void> start(String exePath);
  Future<void> stop();
}

typedef LiveCaptionCaptureFactory =
    LiveCaptionCapture Function({
      required Ref ref,
      required LiveCaptionSource source,
      required DateTime startedAt,
      required void Function(LiveCaptionLine) onLine,
      required void Function(String) onFatal,
      required void Function(double) onLevel,
      required SherpaStreamingAsr? streaming,
      required Future<bool> Function() whisperReady,
      required void Function(Object) onEngineFailure,
    });

final liveCaptionCaptureFactoryProvider = Provider<LiveCaptionCaptureFactory>(
  (ref) => _CaptureRun.new,
);

final liveCaptionCapturePathProvider = Provider<String?>(
  (ref) => LiveCaptionsController._captureExePath(),
);

/// Phase of the whole page, coarse for the status pill.
enum LiveCaptionsPhase { idle, starting, listening, stopping, error }

final class LiveCaptionsState {
  const LiveCaptionsState({
    this.phase = LiveCaptionsPhase.idle,
    this.session,
    this.error,
    this.systemEnabled = true,
    this.micEnabled = false,
    this.usingStreamingEngine = false,
    this.engine,
    this.translate = true,
    this.lastError,
  });

  final LiveCaptionsPhase phase;
  final LiveCaptionSession? session;
  final String? error;
  final bool systemEnabled;
  final bool micEnabled;

  final bool usingStreamingEngine;
  final LiveCaptionEngine? engine;
  final bool translate;

  LiveCaptionsState copyWith({
    LiveCaptionsPhase? phase,
    LiveCaptionSession? session,
    String? error,
    bool? systemEnabled,
    bool? micEnabled,
    bool? translate,
    bool? usingStreamingEngine,
    LiveCaptionEngine? engine,
  }) => LiveCaptionsState(
    phase: phase ?? this.phase,
    session: session ?? this.session,
    error: error,
    systemEnabled: systemEnabled ?? this.systemEnabled,
    micEnabled: micEnabled ?? this.micEnabled,
    usingStreamingEngine: usingStreamingEngine ?? this.usingStreamingEngine,
    engine: engine ?? this.engine,
    translate: translate ?? this.translate,
    lastError: lastError,
  );

  final String? lastError;
}

@Riverpod(keepAlive: true)
class LiveCaptionsController extends _$LiveCaptionsController {
  final _active = <LiveCaptionCapture>[];
  Future<void> _lifecycle = Future.value();

  Future<void> _serialize(Future<void> Function() action) {
    final result = _lifecycle.then((_) => action());
    _lifecycle = result.catchError((Object e, StackTrace st) {
      _log.warning('live capture lifecycle failed: $e', e, st);
    });
    return result;
  }

  Future<void> selectEngine(LiveCaptionEngine engine) => _serialize(() async {
    final current = await ref.read(liveCaptionEngineProvider.future);
    if (current == engine) return;
    await switchLiveEngine(
      stop: _stop,
      persist: () =>
          ref.read(liveCaptionEngineProvider.notifier).persistSelection(engine),
    );
    state = state.copyWith(
      engine: engine,
      usingStreamingEngine: false,
      phase: LiveCaptionsPhase.idle,
    );
  });

  // Translation batching: consecutive lines share one LLM round-trip, which
  // cuts per-line latency several times versus one request per caption.
  final _translationQueue = <LiveCaptionLine>[];
  Timer? _translationTimer;
  bool _translationDraining = false;

  @override
  LiveCaptionsState build() {
    ref.onDispose(() {
      unawaited(_stopAll());
      _translationTimer?.cancel();
    });
    // No session on entry: the right pane shows an empty guide until the
    // user clicks 「新会话」, which creates a session and starts listening.
    // Never construct a session here — _newSessionObject reads `state`,
    // which is illegal before build() returns (uninitialized provider).
    return const LiveCaptionsState();
  }

  bool get _isRunning =>
      state.phase == LiveCaptionsPhase.listening ||
      state.phase == LiveCaptionsPhase.starting;

  LiveCaptionSession _newSessionObject({
    bool? system,
    bool? mic,
    bool? translate,
  }) {
    final now = DateTime.now().toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final id =
        'live-'
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return LiveCaptionSession(
      id: id,
      startedAt: now,
      sources: [
        if (system ?? state.systemEnabled) LiveCaptionSource.system,
        if (mic ?? state.micEnabled) LiveCaptionSource.mic,
      ],
      translated: translate ?? state.translate,
    );
  }

  /// Creates a fresh session as the current one. While listening this first
  /// stops the capture; a session with content is already persisted line by
  /// line, an empty one simply vanishes.
  Future<void> beginNewSession() => _serialize(() async {
    await ref.read(liveEngineReadinessProvider.future);
    final ready = await ref
        .read(liveEngineReadinessProvider.notifier)
        .refresh();
    if (!ready.ready) {
      state = state.copyWith(phase: LiveCaptionsPhase.error);
      return;
    }
    if (_isRunning) await _stop();
    state = state.copyWith(
      phase: LiveCaptionsPhase.idle,
      session: _newSessionObject(),
      error: null,
    );
  });

  /// Deletes a session. If it is the live one, capture stops first and the
  /// in-memory copy is dropped so the per-line opportunistic save cannot
  /// resurrect it right after the file was removed (the "delete does
  /// nothing" bug when the rail holds only the current session).
  Future<void> deleteSession(LiveCaptionSession session) async {
    final store = ref.read(liveCaptionsStoreProvider);
    if (session.id == state.session?.id) {
      if (_isRunning) {
        state = state.copyWith(phase: LiveCaptionsPhase.stopping);
        await _stopAll(); // no save — the file is about to be deleted
      }
      await store.delete(session.id);
      // Back to the empty guide; also resets error and keeps defaults.
      state = LiveCaptionsState(
        systemEnabled: state.systemEnabled,
        micEnabled: state.micEnabled,
        translate: state.translate,
      );
    } else {
      await store.delete(session.id);
    }
  }

  /// Enqueues a line for translation (batched). Chinese text passes through
  /// immediately; everything else waits ~0.5 s to group with neighbours.
  void queueTranslation(LiveCaptionLine line) {
    if (!ref.read(liveCaptionsControllerProvider).translate) return;
    if (cjkRatio(line.text) > 0.5) {
      line.translation = line.text;
      state = state.copyWith();
      return;
    }
    _translationQueue.add(line);
    _translationTimer ??= Timer(const Duration(milliseconds: 500), () {
      _translationTimer = null;
      unawaited(_drainTranslations());
    });
  }

  Future<void> _drainTranslations() async {
    if (_translationDraining) return;
    _translationDraining = true;
    try {
      while (_translationQueue.isNotEmpty) {
        final batch = _translationQueue.take(5).toList();
        _translationQueue.removeRange(0, batch.length);
        var done = false;
        if (batch.length > 1) {
          done = await _translateBatch(batch);
        }
        if (!done) {
          // Single line, or the batch response did not line up — fall back
          // to one request per line for this batch.
          for (final line in batch) {
            if (line.translation != null) continue;
            await _translateSingle(line);
          }
        }
        state = state.copyWith();
      }
    } finally {
      _translationDraining = false;
    }
    if (_translationQueue.isNotEmpty) {
      _translationTimer ??= Timer(const Duration(milliseconds: 200), () {
        _translationTimer = null;
        unawaited(_drainTranslations());
      });
    }
  }

  /// Translates [batch] in one request, numbered line by line. Returns false
  /// when the reply cannot be mapped back (caller falls back to per-line).
  Future<bool> _translateBatch(List<LiveCaptionLine> batch) async {
    final numbered = [
      for (var i = 0; i < batch.length; i++) '${i + 1}. ${batch[i].text}',
    ].join('\n');
    try {
      final chat = ref.read(chatServiceProvider);
      final result = await chat.complete(
        messages: [
          const ChatMessage(
            role: ChatMessage.roleSystem,
            content:
                '你是实时字幕翻译器。用户给出若干行编号文本，逐行翻译成简体中文，'
                '输出同样的编号、每行一条译文，不要解释、不要引号。保留专有名词原文。',
          ),
          ChatMessage(role: ChatMessage.roleUser, content: numbered),
        ],
        temperature: 0.2,
        maxTokens: 1000,
      );
      final parsed = result
          .trim()
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .map((l) => l.replaceFirst(RegExp(r'^\d+\s*[.、:：)\]]\s*'), ''))
          .toList();
      if (parsed.length < batch.length) return false;
      for (var i = 0; i < batch.length; i++) {
        batch[i].translation = parsed[i];
        batch[i].failedTranslation = false;
      }
      return true;
    } on Object catch (e) {
      _log.warning('batch translate failed: $e');
      return false;
    }
  }

  Future<void> _translateSingle(LiveCaptionLine line) async {
    try {
      final chat = ref.read(chatServiceProvider);
      final result = await chat.complete(
        messages: [
          const ChatMessage(
            role: ChatMessage.roleSystem,
            content:
                '你是实时字幕翻译器。把用户提供的文本翻译成简体中文，'
                '只输出译文本身，不要解释、不要引号。保留专有名词原文。',
          ),
          ChatMessage(role: ChatMessage.roleUser, content: line.text),
        ],
        temperature: 0.2,
        maxTokens: 500,
      );
      line.translation = result.trim();
      line.failedTranslation = false;
    } on Object catch (e) {
      _log.warning('translate line failed: $e');
      line.failedTranslation = true;
    }
  }

  /// Live input levels (RMS) for the status-bar meters, per source.
  final systemLevel = ValueNotifier<double>(0);
  final micLevel = ValueNotifier<double>(0);

  Future<void> setSystemEnabled(bool value) =>
      _setSourceEnabled(LiveCaptionSource.system, value);

  Future<void> setMicEnabled(bool value) =>
      _setSourceEnabled(LiveCaptionSource.mic, value);

  Future<void> _setSourceEnabled(LiveCaptionSource source, bool value) =>
      _serialize(() async {
        if (value) {
          await ref.read(liveEngineReadinessProvider.future);
          final ready = await ref
              .read(liveEngineReadinessProvider.notifier)
              .refresh();
          if (!ready.ready) {
            if (_isRunning) await _stop();
            return;
          }
        }
        final running = _isRunning;
        if (running && !value) await _stopSource(source);
        state = source == LiveCaptionSource.system
            ? state.copyWith(systemEnabled: value)
            : state.copyWith(micEnabled: value);
        if (running && value && !_active.any((r) => r.source == source)) {
          try {
            await _startSource(source);
          } on Object catch (e, st) {
            _log.warning('capture source start failed: $e', e, st);
            await _stop();
            state = state.copyWith(phase: LiveCaptionsPhase.error);
          }
        }
      });

  /// Bumps the state so UI-only mutations (收藏标记) repaint.
  void touch() => state = state.copyWith();

  /// Synthetic divider rows in the chat stream (监听开关、开始/停止监听).
  void _appendEvent(String text) {
    final session = state.session;
    if (session == null) return;
    final offset =
        DateTime.now().difference(session.startedAt).inMilliseconds / 1000.0;
    session.lines.add(
      LiveCaptionLine(
        offsetSeconds: offset,
        source: LiveCaptionSource.system,
        text: text,
        event: text,
      ),
    );
    state = state.copyWith();
  }

  void setTranslate(bool value) => state = state.copyWith(translate: value);

  /// Starts listening on the current session with the checked sources.
  Future<void> start() => _serialize(_start);

  Future<void> _start() async {
    if (_isRunning) return;
    await ref.read(liveEngineReadinessProvider.future);
    final readiness = await ref
        .read(liveEngineReadinessProvider.notifier)
        .refresh();
    if (!readiness.ready) {
      state = state.copyWith(phase: LiveCaptionsPhase.error);
      return;
    }
    state = state.copyWith(
      engine: readiness.engine,
      usingStreamingEngine: readiness.engine == LiveCaptionEngine.nemotron,
    );
    final sources = <LiveCaptionSource>[
      if (state.systemEnabled) LiveCaptionSource.system,
      if (state.micEnabled) LiveCaptionSource.mic,
    ];
    if (sources.isEmpty) {
      state = state.copyWith(
        phase: LiveCaptionsPhase.idle,
        error: '请至少勾选一个监听来源',
      );
      return;
    }
    final session = state.session ?? _newSessionObject();
    // Reflect the sources the run actually uses.
    session.sources
      ..clear()
      ..addAll(sources);
    session.translated = state.translate;
    state = state.copyWith(
      phase: LiveCaptionsPhase.starting,
      session: session,
      error: null,
    );

    var anyStarted = false;
    final failures = <String>[];
    for (final source in sources) {
      try {
        await _startSource(source);
        anyStarted = true;
      } on Object catch (e) {
        _log.warning('capture start failed for $source: $e');
        if (!ref.read(liveEngineCanStartProvider)) {
          await _stopAll();
          state = state.copyWith(phase: LiveCaptionsPhase.error);
          return;
        }
        failures.add(source == LiveCaptionSource.system ? '系统声音' : '麦克风');
      }
    }
    if (!anyStarted) {
      state = state.copyWith(
        phase: LiveCaptionsPhase.idle,
        error:
            '无法启动音频监听${failures.isEmpty ? '' : '（$failures）'}：'
            '请确认应用目录中存在 sp_audio_capture.exe',
      );
      return;
    }
    state = state.copyWith(phase: LiveCaptionsPhase.listening);
    if (failures.isNotEmpty) {
      state = state.copyWith(error: '${failures.join('、')}启动失败，仅监听其余来源');
    }
    _appendEvent('开始监听');
  }

  Future<void> stop() => _serialize(_stop);

  Future<void> _stop() async {
    final wasRunning = _isRunning;
    state = state.copyWith(phase: LiveCaptionsPhase.stopping);
    await _stopAll();
    final session = state.session;
    if (session != null && wasRunning) {
      _appendEvent('停止监听');
      session.endedAt = DateTime.now().toLocal();
      await ref.read(liveCaptionsStoreProvider).save(session);
    }
    systemLevel.value = 0;
    micLevel.value = 0;
    state = state.copyWith(phase: LiveCaptionsPhase.idle);
  }

  Future<void> _stopAll() async {
    for (final run in List<LiveCaptionCapture>.from(_active)) {
      await run.stop();
    }
    _active.clear();
  }

  Future<void> _stopSource(LiveCaptionSource source) async {
    for (final run in List<LiveCaptionCapture>.from(_active)) {
      if (run.source != source) continue;
      _active.remove(run);
      await run.stop();
    }
  }

  Future<void> _startSource(LiveCaptionSource source) async {
    final exePath = ref.read(liveCaptionCapturePathProvider);
    if (exePath == null) {
      throw StateError('sp_audio_capture.exe not found');
    }
    final session = state.session;
    if (session == null) return;
    if (!ref.read(liveEngineCanStartProvider)) {
      throw StateError('Selected live caption engine is not ready');
    }
    final engine =
        state.engine ?? await ref.read(liveCaptionEngineProvider.future);
    if (engine == null) throw StateError('No live caption engine selected');
    await ref.read(componentRootSettingProvider.future);
    SherpaStreamingAsr? streaming;
    switch (engine) {
      case LiveCaptionEngine.nemotron:
        streaming = SherpaStreamingAsr.tryCreate(
          store: ref.read(componentStoreProvider),
        );
        if (streaming == null) {
          final error = StateError('Nemotron recognizer failed to load');
          ref
              .read(liveEngineReadinessProvider.notifier)
              .markFailed(engine, error);
          throw error;
        }
      case LiveCaptionEngine.whisper:
        final probe = await ref.read(liveEngineProbeProvider.future);
        if (!await probe.whisperHealth()) {
          final error = StateError('Local Whisper service is not ready');
          ref
              .read(liveEngineReadinessProvider.notifier)
              .markFailed(engine, error);
          throw error;
        }
    }
    final probe = await ref.read(liveEngineProbeProvider.future);
    final levelSink = source == LiveCaptionSource.system
        ? systemLevel
        : micLevel;
    final run = ref.read(liveCaptionCaptureFactoryProvider)(
      ref: ref,
      source: source,
      startedAt: DateTime.now().toLocal(),
      streaming: streaming,
      whisperReady: probe.whisperHealth,
      onEngineFailure: (error) {
        ref
            .read(liveEngineReadinessProvider.notifier)
            .markFailed(engine, error);
        unawaited(
          _serialize(() async {
            await _stop();
            state = state.copyWith(phase: LiveCaptionsPhase.error);
          }),
        );
      },
      onLine: (line) => _appendLine(line),
      onLevel: (rms) {
        // Smooth + map to a 0..1 bar (silence threshold ≈ 350 RMS).
        final normalized = (rms / 3000).clamp(0.0, 1.0);
        levelSink.value = math.max(levelSink.value * 0.55, normalized);
      },
      onFatal: (message) {
        unawaited(
          _serialize(() async {
            await _stop();
            state = state.copyWith(
              phase: LiveCaptionsPhase.error,
              error: message,
            );
          }),
        );
      },
    );
    try {
      await run.start(exePath);
      _active.add(run);
    } on Object {
      streaming?.close();
      rethrow;
    }
  }

  void _appendLine(LiveCaptionLine line) {
    final session = state.session;
    if (session == null) return;
    // Cross-source dedupe: with mic + loopback both on, the mic re-captures
    // whatever the speakers play, so the same utterance arrives twice (once
    // per pipeline, racing each other). Compare normalized text against the
    // last few lines; close in time and identical in content = same audio.
    final normalized = _normalizeForDedupe(line.text);
    for (final existing in session.lines.reversed.take(4)) {
      if (_normalizeForDedupe(existing.text) == normalized) {
        // Merge: if the older twin already has a translation, keep it.
        if (existing.translation == null && line.translation != null) {
          existing.translation = line.translation;
          state = state.copyWith();
        }
        return;
      }
    }
    session.lines.add(line);
    // Persist opportunistically; files are small so every line is fine.
    ref.read(liveCaptionsStoreProvider).save(session);
    // Session is mutated in place; bump state identity so listeners rebuild.
    state = state.copyWith();
  }

  static String _normalizeForDedupe(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');

  static String? _captureExePath() {
    final exe = Platform.resolvedExecutable;
    final dir = exe.substring(0, exe.lastIndexOf(Platform.pathSeparator));
    final path = '$dir${Platform.pathSeparator}sp_audio_capture.exe';
    return File(path).existsSync() ? path : null;
  }

  /// Manual re-translation of one failed line (from the caption card).
  Future<void> retryTranslation(LiveCaptionLine line) async {
    line.failedTranslation = false;
    line.translation = null;
    state = state.copyWith();
    queueTranslation(line);
  }
}

/// One running capture process (one audio source).
final class _CaptureRun implements LiveCaptionCapture {
  _CaptureRun({
    required this.ref,
    required this.source,
    required this.startedAt,
    required this.onLine,
    required this.onFatal,
    required this.onLevel,
    required this.streaming,
    required this.whisperReady,
    required this.onEngineFailure,
  });

  final Ref ref;
  final LiveCaptionSource source;
  final DateTime startedAt;
  final void Function(LiveCaptionLine) onLine;
  final void Function(String) onFatal;
  final void Function(double rms) onLevel;
  final Future<bool> Function() whisperReady;
  final void Function(Object) onEngineFailure;

  /// Streaming sherpa engine (null = legacy whisper pipeline).
  final SherpaStreamingAsr? streaming;

  Process? _process;
  final AudioSegmenter _segmenter = AudioSegmenter();
  Future<void> _worker = Future.value();
  bool _stopping = false;

  Future<void> start(String exePath) async {
    // Attached mode: dart:io sets CREATE_NO_WINDOW, so no console flashes,
    // and we keep the stdout pipe for the PCM stream.
    final process = await Process.start(exePath, [
      '--source',
      source == LiveCaptionSource.system ? 'system' : 'mic',
    ]);
    _process = process;

    process.stdout.listen(
      (chunk) =>
          _handlePcm(chunk is Uint8List ? chunk : Uint8List.fromList(chunk)),
      onError: (Object e) => _log.warning('stdout error: $e'),
      onDone: () {
        // Process exited; if we were not the one stopping it, surface it.
        if (!_stopping) {
          final tail = _segmenter.flush();
          if (tail != null) _enqueue(tail);
          onFatal('音频监听进程退出（麦克风不可用或被占用时可能发生）');
        }
      },
    );
    process.stderr.listen(
      (line) => _log.info(
        'capture stderr: ${utf8.decode(line, allowMalformed: true)}',
      ),
      onDone: () {},
    );
  }

  void _handlePcm(Uint8List chunk) {
    if (_stopping) return;
    // Input-level meter: cheap RMS over the whole chunk.
    final samples = chunk.length ~/ 2;
    if (samples > 0) {
      final b = ByteData.view(chunk.buffer, chunk.offsetInBytes, chunk.length);
      var sum = 0.0;
      for (var i = 0; i < samples; i++) {
        final v = b.getInt16(i * 2, Endian.little);
        sum += v * v;
      }
      onLevel(math.sqrt(sum / samples));
    }
    if (streaming != null) {
      try {
        _handlePcmStreaming(chunk);
      } on Object catch (e, st) {
        _log.warning('Nemotron decode failed: $e', e, st);
        onEngineFailure(e);
      }
      return;
    }
    for (final segment in _segmenter.feed(chunk)) {
      _enqueue(segment);
    }
  }

  /// Streaming decode: audio flows into the recognizer continuously; the
  /// recognizer's own trailing-silence endpoint rule closes utterances.
  void _handlePcmStreaming(Uint8List chunk) {
    final engine = streaming!;
    engine.feedPcm(chunk);
    engine.decodeAndGetText();
    if (!engine.isEndpoint) return;
    final text = engine.decodeAndGetText();
    if (text.isNotEmpty) {
      final offsetSeconds =
          DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
      onLine(
        LiveCaptionLine(
          offsetSeconds: offsetSeconds,
          source: source,
          text: text,
        ),
      );
    }
    engine.reset();
  }

  Future<void> stop() async {
    if (_stopping) return;
    _stopping = true;
    final engine = streaming;
    if (engine != null) {
      try {
        final text = engine.decodeAndGetText();
        if (text.isNotEmpty) {
          onLine(
            LiveCaptionLine(
              offsetSeconds:
                  DateTime.now().difference(startedAt).inMilliseconds / 1000.0,
              source: source,
              text: text,
            ),
          );
        }
      } on Object catch (e, st) {
        _log.warning('Nemotron flush failed: $e', e, st);
      } finally {
        engine.close();
      }
    } else {
      final tail = _segmenter.flush();
      if (tail != null) _enqueue(tail);
    }
    _process?.kill();
    _process = null;
    await _worker;
  }

  void _enqueue(AudioSegment segment) {
    _worker = _worker.then((_) => _transcribe(segment)).catchError((Object e) {
      _log.warning('segment pipeline error: $e');
    });
  }

  Future<void> _transcribe(AudioSegment segment) async {
    // Skip near-silent segments: whisper would hallucinate text on noise.
    if (_isMostlySilent(segment.pcmBytes)) return;
    final wav = wrapWav(segment.pcmBytes);
    try {
      if (!await whisperReady()) {
        throw StateError('Local Whisper service is not ready');
      }
      final map = await postWhisperTranscription(
        baseUrl: 'http://127.0.0.1:8000/v1',
        apiKey: 'local',
        audioBytes: wav,
        filename: 'live.wav',
        model: 'large-v3-turbo',
        // Auto-detect; zh and en both work well on large-v3-turbo.
        responseFormat: 'json',
      );
      final text = '${map['text'] ?? ''}'.trim();
      if (text.isEmpty || text.length < 2) return;
      if (_looksLikeHallucination(text)) return;

      final line = LiveCaptionLine(
        offsetSeconds: segment.offsetSeconds,
        source: source,
        text: text,
      );
      onLine(line);
      // Hand the line to the notifier's batched translation queue — it must
      // not block the transcription queue, and neighbouring lines share one
      // LLM round-trip.
      ref.read(liveCaptionsControllerProvider.notifier).queueTranslation(line);
    } on Object catch (e, st) {
      _log.warning('transcribe segment failed: $e', e, st);
      if (!_stopping) onEngineFailure(e);
    }
  }

  /// Near-silent audio makes whisper hallucinate; skip those segments.
  static bool _isMostlySilent(Uint8List pcm) {
    final samples = pcm.length ~/ 2;
    if (samples == 0) return true;
    final b = ByteData.view(pcm.buffer, pcm.offsetInBytes, pcm.length);
    var sum = 0.0;
    var peak = 0;
    for (var i = 0; i < samples; i++) {
      final v = b.getInt16(i * 2, Endian.little);
      sum += v * v;
      final a = v.abs();
      if (a > peak) peak = a;
    }
    final rms = math.sqrt(sum / samples);
    return rms < 120 && peak < 1500;
  }

  /// Whisper hallucination filter: the classic "谢谢观看 /字幕由…" pattern.
  static bool _looksLikeHallucination(String text) {
    const patterns = [
      '字幕由',
      '请订阅',
      '谢谢观看',
      'Thank you for watching',
      'Subscribe to',
      '字幕制作',
    ];
    final t = text.replaceAll(' ', '').toLowerCase();
    if (t.length < 3) return true;
    for (final p in patterns) {
      if (t.contains(p.toLowerCase())) return true;
    }
    return false;
  }
}

/// Ratio of CJK ideographs in [text].
double cjkRatio(String text) {
  var cjk = 0;
  for (final unit in text.runes) {
    if ((unit >= 0x4E00 && unit <= 0x9FFF) ||
        (unit >= 0x3400 && unit <= 0x4DBF)) {
      cjk++;
    }
  }
  return text.isEmpty ? 0 : cjk / text.length;
}

/// Saved sessions for the history rail (newest first).
@Riverpod(keepAlive: true)
class LiveCaptionsHistory extends _$LiveCaptionsHistory {
  @override
  Future<List<LiveCaptionSession>> build() =>
      Future.value(ref.read(liveCaptionsStoreProvider).loadAll());

  Future<void> reload() async {
    state = AsyncData(await ref.read(liveCaptionsStoreProvider).loadAll());
  }
}

/// App-window floating captions mode: the whole window becomes a small
/// frameless always-on-top caption card (dark, draggable, resizable).
final floatCaptionsModeProvider = StateProvider<bool>((ref) => false);

/// Window bounds saved before entering float mode, restored on exit.
final floatWindowBoundsProvider = StateProvider<Rect?>((ref) => null);

/// Which session the live-captions screen is viewing (null = the live one).
/// Set by the history rail, the sidebar flyout, and page navigation.
final liveCaptionsViewingIdProvider = StateProvider<String?>((ref) => null);

/// Whether the app sidebar is collapsed (icon rail) — the live-captions
/// page hides its history rail in that state (sessions live in the
/// sidebar flyout instead).
final sidebarCollapsedProvider = StateProvider<bool>((ref) => false);
