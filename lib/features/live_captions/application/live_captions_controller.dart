library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/features/ai/application/ai_services.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/live_captions/domain/batch_translation_parser.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/live_captions/data/live_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/data/qwen_live_asr.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';

part 'live_captions_controller.g.dart';

final _log = logNamed('liveCaptions');

enum LiveTranslationReadiness { notConfigured, localReady, remoteReady }

final liveTranslationReadinessProvider =
    FutureProvider<LiveTranslationReadiness>((ref) async {
      final cloud = await ref.watch(cloudLlmConfigStateProvider.future);
      if (cloud.isLocal) {
        if (cloud.config?.model.trim().isEmpty ?? true) {
          return LiveTranslationReadiness.notConfigured;
        }
        await ref.watch(componentRootSettingProvider.future);
        final installed = ref.watch(componentInstalledProvider);
        return installed[ComponentKind.mtRuntime] == true &&
                installed[ComponentKind.mtModel] == true
            ? LiveTranslationReadiness.localReady
            : LiveTranslationReadiness.notConfigured;
      }
      if (!cloud.configured) return LiveTranslationReadiness.notConfigured;
      final host = Uri.tryParse(
        canonicalCloudLlmEndpoint(cloud.config!.baseUrl),
      )?.host.toLowerCase();
      final local =
          host == 'localhost' ||
          host == '::1' ||
          host == '[::1]' ||
          (host != null && RegExp(r'^127(?:\.\d{1,3}){3}$').hasMatch(host));
      return local
          ? LiveTranslationReadiness.localReady
          : LiveTranslationReadiness.remoteReady;
    });

abstract interface class LiveCaptionCapture {
  LiveCaptionSource get source;
  Future<void> start(String exePath);

  /// [releaseStreaming] false keeps the shared engine session alive for the
  /// other capture sources still feeding it.
  Future<void> stop({bool releaseStreaming = true});
}

typedef LiveCaptionCaptureFactory =
    LiveCaptionCapture Function({
      required Ref ref,
      required LiveCaptionSource source,
      required DateTime startedAt,
      required void Function(String) onFatal,
      required void Function(double) onLevel,
      required LiveStreamingAsr streaming,
    });

final liveCaptionCaptureFactoryProvider = Provider<LiveCaptionCaptureFactory>(
  (ref) => _CaptureRun.new,
);

final liveStreamingAsrFactoryProvider = Provider<LiveStreamingAsrFactory>(
  (ref) => ({required onPartial, required onFinal, required onFatal}) async {
    final langTag = await ref.read(liveCaptionsLanguageProvider.future);
    return QwenLiveAsr.tryCreate(
      store: ref.read(componentStoreProvider),
      langTag: langTag,
      onPartial: onPartial,
      onFinal: onFinal,
      onFatal: onFatal,
    );
  },
);

final liveCaptionCapturePathProvider = Provider<String?>(
  (ref) => LiveCaptionsController._captureExePath(),
);

/// Phase of the whole page, coarse for the status pill.
enum LiveCaptionsPhase { idle, starting, listening, stopping, error }

enum LiveCaptionsErrorKind { capture, sourceRequired }

final class LiveCaptionsState {
  const LiveCaptionsState({
    this.phase = LiveCaptionsPhase.idle,
    this.session,
    this.error,
    this.systemEnabled = true,
    this.micEnabled = false,
    this.systemActive = false,
    this.micActive = false,
    this.errorKind = LiveCaptionsErrorKind.capture,
    this.usingStreamingEngine = false,
    this.engine,
    this.translate = true,
    this.partialText = const {},
    this.lastError,
  });

  final LiveCaptionsPhase phase;
  final LiveCaptionSession? session;
  final String? error;
  final bool systemEnabled;
  final bool micEnabled;
  final bool systemActive;
  final bool micActive;
  final LiveCaptionsErrorKind errorKind;

  bool get busy =>
      phase == LiveCaptionsPhase.starting ||
      phase == LiveCaptionsPhase.stopping;

  final bool usingStreamingEngine;
  final LiveCaptionEngine? engine;
  final bool translate;

  /// In-flight (not yet endpointed) streaming text per source, shown live
  /// under the listening bar so captions stream character by character.
  final Map<LiveCaptionSource, String> partialText;

  LiveCaptionsState copyWith({
    LiveCaptionsPhase? phase,
    LiveCaptionSession? session,
    String? error,
    bool? systemEnabled,
    bool? micEnabled,
    bool? systemActive,
    bool? micActive,
    LiveCaptionsErrorKind? errorKind,
    bool clearError = false,
    bool? translate,
    bool? usingStreamingEngine,
    LiveCaptionEngine? engine,
    Map<LiveCaptionSource, String>? partialText,
  }) => LiveCaptionsState(
    phase: phase ?? this.phase,
    session: session ?? this.session,
    error: clearError ? null : error ?? this.error,
    systemEnabled: systemEnabled ?? this.systemEnabled,
    micEnabled: micEnabled ?? this.micEnabled,
    systemActive: systemActive ?? this.systemActive,
    micActive: micActive ?? this.micActive,
    errorKind: errorKind ?? this.errorKind,
    usingStreamingEngine: usingStreamingEngine ?? this.usingStreamingEngine,
    engine: engine ?? this.engine,
    translate: translate ?? this.translate,
    partialText: partialText ?? this.partialText,
    lastError: lastError,
  );

  final String? lastError;
}

@Riverpod(keepAlive: true)
class LiveCaptionsController extends _$LiveCaptionsController {
  final _active = <LiveCaptionCapture>[];
  bool _disposed = false;
  Future<void> _lifecycle = Future.value();
  Future<void> _saves = Future.value();
  final _deletingSessions = <String>{};
  final _tokens = <Object>{};
  final _runTokens = <LiveCaptionCapture, Object>{};
  LiveStreamingAsr? _sharedStreaming;

  Future<void> _saveSession(LiveCaptionSession session) {
    final store = ref.read(liveCaptionsStoreProvider);
    final result = _saves.then((_) async {
      if (_deletingSessions.contains(session.id)) return;
      await store.save(session);
    });
    _saves = result.catchError((Object e, StackTrace st) {
      _log.warning('live caption save failed: $e', e, st);
    });
    return _saves;
  }

  void _syncActive() {
    if (_disposed || !ref.mounted) return;
    state = state.copyWith(
      systemActive: _active.any((r) => r.source == LiveCaptionSource.system),
      micActive: _active.any((r) => r.source == LiveCaptionSource.mic),
    );
  }

  Future<void> _serialize(Future<void> Function() action) {
    final result = _lifecycle.then((_) async {
      if (_disposed || !ref.mounted) return;
      await action();
    });
    _lifecycle = result.catchError((Object e, StackTrace st) {
      _log.warning('live capture lifecycle failed: $e', e, st);
    });
    return result;
  }

  Future<void> selectEngine(LiveCaptionEngine engine) async {}

  final _translationQueue = <LiveCaptionLine>[];
  Timer? _translationTimer;
  bool _translationDraining = false;

  @override
  LiveCaptionsState build() {
    ref.onDispose(() {
      _disposed = true;
      _tokens.clear();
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
        '${two(now.hour)}${two(now.minute)}${two(now.second)}-${now.microsecondsSinceEpoch}';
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
    if (_active.isNotEmpty) await _stop();
    state = state.copyWith(phase: LiveCaptionsPhase.starting, clearError: true);
    try {
      await ref.read(liveEngineReadinessProvider.future);
      final ready = await ref
          .read(liveEngineReadinessProvider.notifier)
          .refresh();
      if (!ref.mounted) return;
      if (!ready.ready) {
        state = state.copyWith(
          phase: LiveCaptionsPhase.error,
          clearError: true,
        );
        return;
      }
      _translationQueue.clear();
      state = state.copyWith(
        phase: LiveCaptionsPhase.idle,
        session: _newSessionObject(),
        clearError: true,
      );
    } on Object catch (e, st) {
      _log.warning('live engine readiness failed: $e', e, st);
      if (ref.mounted) {
        state = state.copyWith(
          phase: LiveCaptionsPhase.error,
          clearError: true,
        );
      }
    }
  });

  /// Deletes a session. If it is the live one, capture stops first and the
  /// in-memory copy is dropped so the per-line opportunistic save cannot
  /// resurrect it right after the file was removed (the "delete does
  /// nothing" bug when the rail holds only the current session).
  Future<void> deleteSession(LiveCaptionSession session) {
    _deletingSessions.add(session.id);
    return _serialize(() async {
      final store = ref.read(liveCaptionsStoreProvider);
      if (session.id == state.session?.id) {
        state = state.copyWith(phase: LiveCaptionsPhase.stopping);
        _tokens.clear();
        _translationTimer?.cancel();
        _translationTimer = null;
        _translationQueue.clear();
        await _stopAll();
        await _saves;
        await store.delete(session.id);
        if (!ref.mounted) return;
        state = LiveCaptionsState(
          systemEnabled: state.systemEnabled,
          micEnabled: state.micEnabled,
          translate: state.translate,
        );
      } else {
        await _saves;
        await store.delete(session.id);
      }
    });
  }

  bool _translationCurrent(LiveCaptionSession session) =>
      !_disposed &&
      ref.mounted &&
      state.translate &&
      identical(state.session, session) &&
      !_deletingSessions.contains(session.id);

  void queueTranslation(LiveCaptionLine line) {
    final session = state.session;
    if (session == null ||
        !_translationCurrent(session) ||
        !session.lines.contains(line) ||
        line.event != null ||
        line.translation != null ||
        _translationQueue.contains(line))
      return;
    if (cjkRatio(line.text) > 0.5) {
      line.translation = line.text;
      line.failedTranslation = false;
      state = state.copyWith();
      unawaited(_saveSession(session));
      return;
    }
    _translationQueue.add(line);
    _scheduleTranslations(const Duration(milliseconds: 500));
  }

  void _scheduleTranslations(Duration delay) {
    _translationTimer ??= Timer(delay, () {
      _translationTimer = null;
      unawaited(_drainTranslations());
    });
  }

  Future<void> _drainTranslations() async {
    if (_translationDraining) return;
    _translationDraining = true;
    try {
      while (_translationQueue.isNotEmpty && !_disposed && ref.mounted) {
        final session = state.session;
        if (session == null || !_translationCurrent(session)) return;
        _translationQueue.removeWhere(
          (line) => !session.lines.contains(line) || line.translation != null,
        );
        if (_translationQueue.isEmpty) return;
        final batch = _translationQueue.take(5).toList();
        _translationQueue.removeRange(0, batch.length);
        final done = batch.length > 1 && await _translateBatch(batch, session);
        if (!_translationCurrent(session)) continue;
        if (!done) {
          for (final line in batch) {
            if (!_translationCurrent(session)) break;
            if (line.translation != null) continue;
            await _translateSingle(line, session);
          }
        }
        if (!_translationCurrent(session)) continue;
        state = state.copyWith();
        unawaited(_saveSession(session));
      }
    } finally {
      _translationDraining = false;
      if (!_disposed &&
          ref.mounted &&
          state.translate &&
          _translationQueue.isNotEmpty) {
        _scheduleTranslations(const Duration(milliseconds: 200));
      }
    }
  }

  Future<bool> _translateBatch(
    List<LiveCaptionLine> batch,
    LiveCaptionSession session,
  ) async {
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
                '你是实时字幕翻译器。用户给出若干行编号文本，逐行翻译成简体中文。'
                '每行严格输出“原编号. 译文”，每个原编号只出现一次，可调整行顺序。'
                '不要增加或遗漏编号，不要空译文、额外行、解释、引号或代码块。保留专有名词原文。',
          ),
          ChatMessage(role: ChatMessage.roleUser, content: numbered),
        ],
        temperature: 0.2,
        maxTokens: 1000,
      );
      if (!_translationCurrent(session)) return false;
      final parsed = parseBatchTranslation(result, [
        for (var i = 0; i < batch.length; i++) i + 1,
      ]);
      if (parsed == null) return false;
      for (var i = 0; i < batch.length; i++) {
        batch[i].translation = parsed[i + 1]!;
        batch[i].failedTranslation = false;
      }
      return true;
    } on Object catch (e) {
      _log.warning('batch translate failed: $e');
      return false;
    }
  }

  Future<void> _translateSingle(
    LiveCaptionLine line,
    LiveCaptionSession session,
  ) async {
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
      if (!_translationCurrent(session)) return;
      final translation = result.trim();
      if (translation.isEmpty) throw const FormatException('Empty translation');
      line.translation = translation;
      line.failedTranslation = false;
    } on Object catch (e) {
      _log.warning('translate line failed: $e');
      if (_translationCurrent(session)) line.failedTranslation = true;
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
        final enabled = source == LiveCaptionSource.system
            ? state.systemEnabled
            : state.micEnabled;
        if (value == enabled) return;
        final running = _active.isNotEmpty;
        if (value) {
          await ref.read(liveEngineReadinessProvider.future);
          final ready = await ref
              .read(liveEngineReadinessProvider.notifier)
              .refresh();
          if (!ready.ready) {
            if (_active.isNotEmpty) await _stop();
            state = state.copyWith(
              phase: LiveCaptionsPhase.error,
              clearError: true,
            );
            return;
          }
        } else {
          await _stopSource(source);
        }
        state = source == LiveCaptionSource.system
            ? state.copyWith(systemEnabled: value)
            : state.copyWith(micEnabled: value);
        if (running && !value && _active.isEmpty) {
          await _stop();
        } else if (running && value) {
          state = state.copyWith(phase: LiveCaptionsPhase.starting);
          try {
            await _startSource(source);
            if (!ref.mounted) return;
            state = state.copyWith(
              phase: LiveCaptionsPhase.listening,
              clearError: true,
            );
          } on Object catch (e, st) {
            _log.warning('capture source start failed: $e', e, st);
            await _stop();
            final captureFailure = ref.read(liveEngineCanStartProvider);
            state = state.copyWith(
              phase: LiveCaptionsPhase.error,
              error: captureFailure ? e.toString() : null,
              errorKind: LiveCaptionsErrorKind.capture,
              clearError: !captureFailure,
            );
          }
        }
        _syncActive();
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

  void setTranslate(bool value) {
    if (!value) {
      _translationQueue.clear();
      _translationTimer?.cancel();
      _translationTimer = null;
    }
    state = state.copyWith(translate: value);
  }

  /// Starts listening on the current session with the checked sources.
  Future<void> start() => _serialize(_start);

  Future<void> retryCapture() => _serialize(() async {
    if (_active.isNotEmpty) await _stop();
    await _start();
  });

  Future<void> _start() async {
    if (_isRunning || state.phase == LiveCaptionsPhase.stopping) return;
    if (_active.isNotEmpty) await _stop();
    if (_deletingSessions.contains(state.session?.id)) return;
    state = state.copyWith(phase: LiveCaptionsPhase.starting, clearError: true);
    try {
      await ref.read(liveEngineReadinessProvider.future);
      final readiness = await ref
          .read(liveEngineReadinessProvider.notifier)
          .refresh();
      if (!ref.mounted) return;
      if (!readiness.ready) {
        state = state.copyWith(
          phase: LiveCaptionsPhase.error,
          clearError: true,
        );
        return;
      }
      state = state.copyWith(
        engine: readiness.engine,
        usingStreamingEngine: true,
      );
    } on Object catch (e, st) {
      _log.warning('live engine readiness failed: $e', e, st);
      if (ref.mounted) {
        state = state.copyWith(
          phase: LiveCaptionsPhase.error,
          clearError: true,
        );
      }
      return;
    }
    final sources = <LiveCaptionSource>[
      if (state.systemEnabled) LiveCaptionSource.system,
      if (state.micEnabled) LiveCaptionSource.mic,
    ];
    if (sources.isEmpty) {
      state = state.copyWith(
        phase: LiveCaptionsPhase.idle,
        error: 'noSourceSelected',
        errorKind: LiveCaptionsErrorKind.sourceRequired,
      );
      return;
    }
    final session = state.session ?? _newSessionObject();
    state = state.copyWith(session: session);
    final failures = <String>[];
    for (final source in sources) {
      if (!ref.mounted || _deletingSessions.contains(session.id)) return;
      try {
        await _startSource(source);
      } on Object catch (e) {
        _log.warning('capture start failed for $source: $e');
        if (!ref.mounted) return;
        if (!ref.read(liveEngineCanStartProvider)) {
          await _stopAll();
          state = state.copyWith(
            phase: LiveCaptionsPhase.error,
            clearError: true,
          );
          return;
        }
        failures.add(e.toString());
      }
    }
    if (!ref.mounted || _deletingSessions.contains(session.id)) return;
    _syncActive();
    if (_active.isEmpty) {
      state = state.copyWith(
        phase: LiveCaptionsPhase.error,
        error: failures.join('\n'),
        errorKind: LiveCaptionsErrorKind.capture,
      );
      return;
    }
    session.endedAt = null;
    session.translated = session.translated || state.translate;
    state = state.copyWith(
      phase: LiveCaptionsPhase.listening,
      error: failures.isEmpty ? null : failures.join('\n'),
      errorKind: LiveCaptionsErrorKind.capture,
      clearError: failures.isEmpty,
    );
    _appendEvent('开始监听');
    await _saveSession(session);
  }

  Future<void> stop() => _serialize(_stop);

  Future<void> _stop() async {
    final wasRunning = _active.isNotEmpty || _isRunning;
    state = state.copyWith(phase: LiveCaptionsPhase.stopping);
    await _stopAll();
    final session = state.session;
    if (session != null && wasRunning) {
      _appendEvent('停止监听');
      session.endedAt = DateTime.now().toLocal();
      await _saveSession(session);
    }
    systemLevel.value = 0;
    micLevel.value = 0;
    state = state.copyWith(
      phase: LiveCaptionsPhase.idle,
      partialText: const {},
    );
  }

  Future<void> _stopAll() async {
    final runs = List<LiveCaptionCapture>.from(_active);
    for (var i = 0; i < runs.length; i++) {
      final run = runs[i];
      // Only the last capture to stop may flush and close the shared engine
      // session; the others just detach their audio source.
      final release = i == runs.length - 1;
      try {
        await run.stop(releaseStreaming: release);
      } finally {
        _active.remove(run);
        _tokens.remove(_runTokens.remove(run));
      }
    }
    _sharedStreaming = null;
    systemLevel.value = 0;
    micLevel.value = 0;
    _syncActive();
  }

  Future<void> _stopSource(LiveCaptionSource source) async {
    final runs = _active.where((run) => run.source == source).toList();
    final remaining = _active.length - runs.length;
    for (final run in runs) {
      try {
        await run.stop(releaseStreaming: remaining == 0);
      } finally {
        _active.remove(run);
        _tokens.remove(_runTokens.remove(run));
      }
    }
    if (remaining == 0) _sharedStreaming = null;
    (source == LiveCaptionSource.system ? systemLevel : micLevel).value = 0;
    _syncActive();
  }

  /// Replaces the in-flight partial text shown for [source].
  void _setPartial(LiveCaptionSource source, String text) {
    final next = Map<LiveCaptionSource, String>.from(state.partialText);
    if (text.isEmpty) {
      next.remove(source);
    } else {
      next[source] = text;
    }
    state = state.copyWith(partialText: next);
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
    final token = Object();
    _tokens.add(token);
    bool current() =>
        ref.mounted &&
        _tokens.contains(token) &&
        identical(state.session, session) &&
        !_deletingSessions.contains(session.id);
    // The engine session outlives any single capture source, so the callbacks
    // it owns must not be gated on the token of the source that created it —
    // stopping one source while the other keeps listening must not mute them.
    bool sessionAlive() =>
        ref.mounted &&
        identical(state.session, session) &&
        !_deletingSessions.contains(session.id);
    // Streaming output (partials + endpointed finals) is pushed by the
    // engine isolate; opening the stream loads the model off the UI thread.
    LiveCaptionCapture? run;
    LiveStreamingAsr? streaming;
    var ownsStreaming = false;
    try {
      // One engine session shared by every capture source. The sidecar serves
      // a single `/v1/live` stream: a second `/live/start` answers 409, and the
      // 409 recovery path stops the session the first source is already using.
      // That marked the engine failed and left two pollers reading the same
      // monotonic text, so each line repeated the whole paragraph.
      LiveCaptionSource? attributedSource() =>
          _active.isEmpty ? null : _active.first.source;
      final existing = _sharedStreaming;
      streaming =
          existing ??
          await ref.read(liveStreamingAsrFactoryProvider)(
            onPartial: (text) {
              if (!sessionAlive()) return;
              final src = attributedSource();
              if (src == null) return;
              _setPartial(src, text);
            },
            onFinal: (text) {
              if (!sessionAlive()) return;
              final src = attributedSource();
              if (src == null) return;
              _setPartial(src, '');
              if (text.isEmpty) return;
              final line = LiveCaptionLine(
                offsetSeconds:
                    DateTime.now()
                        .difference(session.startedAt)
                        .inMilliseconds /
                    1000.0,
                source: src,
                text: text,
              );
              _appendLine(line);
              queueTranslation(line);
            },
            onFatal: (error) {
              if (!sessionAlive()) return;
              ref
                  .read(liveEngineReadinessProvider.notifier)
                  .markFailed(engine, error);
              unawaited(
                _serialize(() async {
                  if (!sessionAlive()) return;
                  await _stop();
                  if (ref.mounted) {
                    state = state.copyWith(
                      phase: LiveCaptionsPhase.error,
                      clearError: true,
                    );
                  }
                }),
              );
            },
          );
      if (streaming == null) {
        final error = StateError('Qwen live recognizer failed to start');
        ref
            .read(liveEngineReadinessProvider.notifier)
            .markFailed(engine, error);
        throw error;
      }
      _sharedStreaming = streaming;
      ownsStreaming = existing == null;
      run = ref.read(liveCaptionCaptureFactoryProvider)(
        ref: ref,
        source: source,
        startedAt: session.startedAt,
        streaming: streaming,
        onLevel: (rms) {
          if (!current()) return;
          final normalized = (rms / 3000).clamp(0.0, 1.0);
          final levelSink = source == LiveCaptionSource.system
              ? systemLevel
              : micLevel;
          levelSink.value = math.max(levelSink.value * 0.55, normalized);
        },
        onFatal: (message) {
          if (!current()) return;
          unawaited(
            _serialize(() async {
              if (!current()) return;
              await _stop();
              if (ref.mounted) {
                state = state.copyWith(
                  phase: LiveCaptionsPhase.error,
                  error: message,
                  errorKind: LiveCaptionsErrorKind.capture,
                );
              }
            }),
          );
        },
      );
      await run.start(exePath);
      if (!current()) {
        await run.stop(releaseStreaming: ownsStreaming);
        if (ownsStreaming) _sharedStreaming = null;
        _tokens.remove(token);
        (source == LiveCaptionSource.system ? systemLevel : micLevel).value = 0;
        return;
      }
      _active.add(run);
      _runTokens[run] = token;
      if (!session.sources.contains(source)) session.sources.add(source);
      _syncActive();
    } on Object {
      _tokens.remove(token);
      (source == LiveCaptionSource.system ? systemLevel : micLevel).value = 0;
      if (run != null) {
        await run.stop(releaseStreaming: ownsStreaming);
      } else {
        _setPartial(source, '');
        if (ownsStreaming) streaming?.close();
      }
      if (ownsStreaming) _sharedStreaming = null;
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
    // Same-source repeats are only deduped when the capture offsets also
    // overlap, so a speaker genuinely repeating a word keeps every line.
    final normalized = _normalizeForDedupe(line.text);
    for (final existing in session.lines.reversed.take(4)) {
      final sameSource = existing.source == line.source;
      final offsetsOverlap =
          (existing.offsetSeconds - line.offsetSeconds).abs() <=
          _kDedupeMaxOffsetDeltaSeconds;
      if (sameSource && !offsetsOverlap) continue;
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
    unawaited(_saveSession(session));
    // Session is mutated in place; bump state identity so listeners rebuild.
    state = state.copyWith();
  }

  static String _normalizeForDedupe(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');

  static const double _kDedupeMaxOffsetDeltaSeconds = 2.0;

  static String? _captureExePath() {
    final exe = Platform.resolvedExecutable;
    final dir = exe.substring(0, exe.lastIndexOf(Platform.pathSeparator));
    final path = '$dir${Platform.pathSeparator}sp_audio_capture.exe';
    return File(path).existsSync() ? path : null;
  }

  /// Manual re-translation of one failed line (from the caption card).
  Future<void> retryTranslation(LiveCaptionLine line) async {
    final session = state.session;
    if (session == null ||
        !_translationCurrent(session) ||
        !session.lines.contains(line))
      return;
    line.failedTranslation = false;
    line.translation = null;
    state = state.copyWith();
    queueTranslation(line);
  }
}

final class _CaptureRun implements LiveCaptionCapture {
  _CaptureRun({
    required this.ref,
    required this.source,
    required this.startedAt,
    required this.onFatal,
    required this.onLevel,
    required this.streaming,
  });

  final Ref ref;
  @override
  final LiveCaptionSource source;
  final DateTime startedAt;
  final void Function(String) onFatal;
  final void Function(double rms) onLevel;
  final LiveStreamingAsr streaming;
  Process? _process;
  bool _stopping = false;

  @override
  Future<void> start(String exePath) async {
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
        if (!_stopping) {
          onFatal('音频监听进程退出（麦克风不可用或被占用时可能发生）');
        }
      },
    );
    process.stderr.listen(
      (line) => _log.info(
        'capture stderr: ${utf8.decode(line, allowMalformed: true)}',
      ),
    );
  }

  void _handlePcm(Uint8List chunk) {
    if (_stopping) return;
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
    // Decode lives in the engine isolate; partials/finals arrive via the
    // streaming callbacks wired by the controller.
    streaming.feedPcm(chunk);
  }

  @override
  Future<void> stop({bool releaseStreaming = true}) async {
    if (_stopping) return;
    _stopping = true;
    _process?.kill();
    _process = null;
    // A source that is not the last one simply detaches: the shared session
    // keeps running for the capture still feeding it.
    if (!releaseStreaming) return;
    // Flush the decoder; the remaining text arrives via onFinal.
    try {
      await streaming.finish();
    } on Object catch (e, st) {
      _log.warning('Qwen live flush failed: $e', e, st);
    } finally {
      streaming.close();
    }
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
