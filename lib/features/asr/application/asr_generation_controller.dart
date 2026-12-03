/// End-to-end ASR transcript generation controller.
///
/// Orchestrates the pipeline:
///   1. Resolve media (target type) — refuse unknown mediaIds.
///   2. Extract audio (skip for audio-only sources / long-form resume).
///   3. Call [AsrService.transcribe] (Enjoy short-clip or long-form job).
///   4. Build a [TranscriptLine] timeline via [buildAsrTranscriptLines].
///   5. Upsert a deterministic `source: 'ai'` row via
///      [TranscriptRepository.upsertAsrGeneratedTrack].
///   6. Update the media row's language when the ASR result reports a
///      different language (FR-012).
///
/// Cancellation: a per-`mediaId` [Completer] acts as the cancel token.
/// Starting a new pass cancels the prior in-flight [Future] cleanly
/// (FR-015). UI binds to `state` (a `AsyncValue<AsrGenerationJob?>`).
library;

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

import 'package:enjoy_player/core/errors/app_failure.dart';
import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/data/db/media_registry_provider.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/application/ai_services.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/data/local_subgen_asr_capability.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_generation_info.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/domain/byok_not_configured_failure.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_long_form_phase.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_request.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/asr/application/asr_failure_messages.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/application/asr_recognition_progress.dart';
import 'package:enjoy_player/features/asr/data/asr_audio_extractor.dart';
import 'package:enjoy_player/features/asr/data/asr_long_form_attempt_store.dart';
import 'package:enjoy_player/core/analytics/analytics_events.dart';
import 'package:enjoy_player/core/analytics/analytics_failure_reason.dart';
import 'package:enjoy_player/core/analytics/analytics_provider.dart';
import 'package:enjoy_player/features/asr/domain/asr_audio_extraction_failure.dart';
import 'package:enjoy_player/features/asr/domain/asr_long_form_constants.dart';
import 'package:enjoy_player/features/asr/domain/asr_long_form_job_exception.dart';
import 'package:enjoy_player/features/asr/domain/asr_long_form_models.dart';
import 'package:enjoy_player/features/asr/domain/asr_timeline_builder.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';

part 'asr_generation_controller.g.dart';

final Logger _log = logNamed('asr.controller');
const _uuid = Uuid();

@Riverpod(keepAlive: true)
class AsrGenerationController extends _$AsrGenerationController {
  Completer<void>? _cancelToken;
  Future<void>? _inFlight;
  Timer? _progressTicker;
  AsrRecognitionProgress? _recognition;

  @override
  AsyncValue<AsrGenerationJob?> build(String mediaId) {
    ref.onDispose(() {
      final c = _cancelToken;
      if (c != null && !c.isCompleted) c.complete();
      _cancelToken = null;
    });
    return const AsyncValue.data(null);
  }

  /// Whether a generation is currently in flight for [mediaId].
  bool get isInFlight => _inFlight != null;

  /// Starts (or supersedes) a generation pass. Returns a [Future] that
  /// completes when the pass is done (success, error, or cancellation) with
  /// the terminal [AsrGenerationJob] — so callers that outlive the widget
  /// subtree that started them (menu sheets) can surface the outcome without
  /// touching protected notifier state.
  Future<AsrGenerationJob?> generateTranscript({
    String? language,
    bool autoDetect = false,
    String? mediaSourceUri,
    MediaKind kind = MediaKind.video,
  }) async {
    final prior = _cancelToken;
    if (prior != null && !prior.isCompleted) {
      prior.complete();
    }
    final cancel = Completer<void>();
    _cancelToken = cancel;

    ref
        .read(analyticsProvider)
        .capture(
          AnalyticsEvents.transcriptGenerationRequested,
          properties: AnalyticsEvents.transcriptRequested(
            source: AnalyticsEvents.sourceAsr,
            mediaKind: kind.name,
          ),
        );

    final fallbackLanguage = await _resolveLanguage(null, mediaId);
    if (fallbackLanguage == null) {
      _setError('asrErrorGeneric');
      return state.valueOrNull;
    }
    final effectiveLanguage = autoDetect
        ? null
        : (language?.trim().isNotEmpty == true
              ? language!.trim()
              : fallbackLanguage);
    final trackFallbackLanguage = effectiveLanguage ?? fallbackLanguage;

    state = AsyncValue.data(
      AsrGenerationJob(
        mediaId: mediaId,
        language: trackFallbackLanguage,
        phase: AsrGenerationPhase.idle,
        startedAt: DateTime.now(),
      ),
    );

    final future = _run(
      cancel: cancel,
      requestedLanguage: effectiveLanguage,
      fallbackLanguage: trackFallbackLanguage,
      mediaSourceUri: mediaSourceUri,
      kind: kind,
    );
    _inFlight = future;
    try {
      await future;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }
    return state.valueOrNull;
  }

  /// Cancels the in-flight job (if any) for [mediaId]. The job's future
  /// completes with `AsrGenerationPhase.cancelled`; no row is written.
  Future<void> cancel() async {
    final c = _cancelToken;
    if (c != null && !c.isCompleted) c.complete();
  }

  /// Clears the latest terminal state so the UI can re-trigger without
  /// holding the previous `errorMessage`.
  void clear() {
    state = const AsyncValue.data(null);
  }

  Future<String?> _resolveLanguage(String? override, String mediaId) async {
    if (override != null && override.isNotEmpty) return override;
    final media = await ref.read(mediaRegistryProvider).getById(mediaId);
    if (media == null) return null;
    if (media.language.isNotEmpty) return media.language;
    return 'en';
  }

  Future<void> _run({
    required Completer<void> cancel,
    required String? requestedLanguage,
    required String fallbackLanguage,
    required String? mediaSourceUri,
    required MediaKind kind,
  }) async {
    final startedAt = DateTime.now();
    AsrExtractedAudio? extracted;
    final attemptStore = ref.read(asrLongFormAttemptStoreProvider);
    try {
      final mediaDurationMs = await _resolveMediaDurationMs(mediaSourceUri);
      final durationSeconds = mediaDurationMs > 0
          ? mediaDurationMs / 1000
          : null;
      final isLongForm =
          ref.read(asrCapabilityProvider) is! LocalQwenAsrCapability &&
          durationSeconds != null &&
          durationSeconds >= kLongFormMinDurationSeconds;

      AsrLongFormAttempt? attempt;
      if (isLongForm) {
        attempt = await attemptStore.load(mediaId);
        if (attempt == null) {
          attempt = AsrLongFormAttempt(
            mediaId: mediaId,
            idempotencyKey: _uuid.v4(),
            language: requestedLanguage,
            declaredDurationSeconds: durationSeconds,
            startedAt: DateTime.now(),
          );
          await attemptStore.save(attempt);
        }
      } else {
        await attemptStore.clear(mediaId);
      }

      final resumeJobId = attempt?.jobId;
      final skipExtract = resumeJobId != null && resumeJobId.isNotEmpty;

      if (!skipExtract) {
        if (mediaSourceUri == null || mediaSourceUri.isEmpty) {
          _setError('asrErrorUnsupportedSource');
          return;
        }
        _setPhase(AsrGenerationPhase.extracting);
        final extractor = ref.read(asrAudioExtractorProvider);
        try {
          extracted = await extractor.extractAudioFile(
            mediaSourceUri: mediaSourceUri,
            kind: kind,
            onProgress: (p) {
              if (cancel.isCompleted) return;
              _updateJob((j) => j.copyWith(progress: p));
            },
          );
        } on AsrAudioExtractionException catch (e) {
          _log.info('Audio extraction failed: ${e.reason.name}');
          _setError(asrExtractionMessageKey(e.reason));
          return;
        }

        if (extracted.byteLength <= 0) {
          _setError('asrErrorGeneric');
          return;
        }
      }

      if (cancel.isCompleted) {
        await attemptStore.clear(mediaId);
        _setCancelled();
        return;
      }

      // Always surface the recognizing phase before the ASR call: long-form
      // local passes never emit uploading/polling callbacks, so without this
      // the banner sat at "extracting 100%" for the whole transcription.
      // The wall-clock estimate is provider-seeded; cloud long-form flips to
      // uploading/polling on its own callbacks and stops the ticker.
      _beginRecognizingProgress(durationSeconds);
      final asrService = ref.read(asrServiceProvider);
      final req = AsrRequest(
        audioPath: extracted?.filePath,
        filename: 'asr-${mediaId.hashCode}.wav',
        language: requestedLanguage,
        responseFormat: 'json',
        durationSeconds: durationSeconds,
        idempotencyKey: attempt?.idempotencyKey,
        existingJobId: resumeJobId,
        existingMediaReference: attempt?.mediaReference,
        shouldCancel: () => cancel.isCompleted,
        onLocalProgress: (stage, percent) {
          if (cancel.isCompleted) return;
          final phase = switch (stage) {
            'asr' => AsrGenerationPhase.recognizing,
            'align' => AsrGenerationPhase.aligning,
            'segment' => AsrGenerationPhase.persisting,
            _ => null,
          };
          if (phase == null) return;
          _stopRecognizingProgress(recordSample: false);
          _setPhase(phase, clearProgress: true);
          _updateJob((j) => j.copyWith(progress: percent / 100));
        },
        onLongFormPhase: (phase) {
          if (cancel.isCompleted) return;
          switch (phase) {
            case AsrLongFormClientPhase.uploading:
              _setPhase(AsrGenerationPhase.uploading);
            case AsrLongFormClientPhase.polling:
              _setPhase(AsrGenerationPhase.polling);
          }
        },
        onLongFormUploaded: (mediaReference) {
          final current = attempt;
          if (current == null) return;
          final next = current.copyWith(mediaReference: mediaReference);
          attempt = next;
          unawaited(attemptStore.save(next));
        },
        onLongFormJobAccepted: (jobId, mediaReference) {
          final current = attempt;
          if (current == null) return;
          final next = current.copyWith(
            jobId: jobId,
            mediaReference: mediaReference,
          );
          attempt = next;
          unawaited(attemptStore.save(next));
        },
      );

      final AsrResult result;
      try {
        result = await asrService.transcribe(req);
      } on ByokNotConfiguredFailure catch (_) {
        _setError('asrErrorByokMissing', reason: AnalyticsFailureReason.auth);
        return;
      } on AsrLongFormJobException catch (e) {
        if (e.category == 'cancelled' || cancel.isCompleted) {
          await attemptStore.clear(mediaId);
          _setCancelled();
          return;
        }
        _log.info('Long-form job failed: ${e.category}');
        await attemptStore.clear(mediaId);
        final key = asrLongFormFailureMessageKey(e);
        _setError(key, reason: asrLongFormFailureReason(e.category));
        return;
      } on Object catch (e, st) {
        _log.warning('ASR call failed', e, st);
        if (cancel.isCompleted) {
          await attemptStore.clear(mediaId);
          _setCancelled();
          return;
        }
        _setError(
          _mapProviderError(e),
          reason: analyticsFailureReasonFromObject(e),
        );
        return;
      }

      if (cancel.isCompleted) {
        await attemptStore.clear(mediaId);
        _setCancelled();
        return;
      }

      _stopRecognizingProgress(recordSample: true);

      final List<TranscriptLine> lines;
      try {
        lines = buildAsrTranscriptLines(
          result: result,
          mediaDurationMs: mediaDurationMs,
        );
      } on FormatException catch (error) {
        _log.info('ASR alignment rejected: $error');
        await attemptStore.clear(mediaId);
        _setError('asrErrorQwenAlignment');
        return;
      }
      if (lines.isEmpty) {
        await attemptStore.clear(mediaId);
        _setError('asrErrorNoSpeech');
        return;
      }

      if (cancel.isCompleted) {
        await attemptStore.clear(mediaId);
        _setCancelled();
        return;
      }

      _setPhase(AsrGenerationPhase.persisting);
      final repo = ref.read(transcriptRepositoryProvider);
      final trackLanguage = result.language?.trim().isNotEmpty == true
          ? result.language!.trim()
          : fallbackLanguage;
      final trackId = await repo.upsertAsrGeneratedTrack(
        mediaId: mediaId,
        language: trackLanguage,
        lines: lines,
      );
      if (trackId == null) {
        _setError('asrErrorGeneric');
        return;
      }

      await _maybeUpdateMediaLanguage(
        detected: result.language,
        persistedLanguage: trackLanguage,
      );

      await attemptStore.clear(mediaId);

      if (cancel.isCompleted) {
        _setCancelled();
        return;
      }

      final completedAt = DateTime.now();
      final engine = state.valueOrNull?.engineName;
      await ref
          .read(appDatabaseProvider)
          .settingsDao
          .writeSetting(
            SettingsKeys.transcriptGenerationInfo.keyFor(trackId),
            TranscriptGenerationInfo(
              kind: 'recognition',
              origin: engine == null ? null : 'local',
              completedAt: completedAt,
              engine: engine,
            ).encode(),
          );
      state = AsyncValue.data(
        AsrGenerationJob(
          mediaId: mediaId,
          language: trackLanguage,
          phase: AsrGenerationPhase.success,
          detectedLanguage: result.language,
          progress: 1.0,
          startedAt: startedAt,
          completedAt: completedAt,
          trackId: trackId,
          engineName: state.valueOrNull?.engineName,
        ),
      );
      ref
          .read(analyticsProvider)
          .capture(
            AnalyticsEvents.transcriptGenerationCompleted,
            properties: AnalyticsEvents.transcriptCompleted(
              source: AnalyticsEvents.sourceAsr,
              durationSeconds: DateTime.now().difference(startedAt).inSeconds,
            ),
          );
    } finally {
      _stopRecognizingProgress(recordSample: false);
      await extracted?.cleanup();
      extracted = null;
    }
  }

  Future<int> _resolveMediaDurationMs(String? mediaSourceUri) async {
    if (mediaSourceUri == null || mediaSourceUri.isEmpty) return 0;
    final media = await ref.read(mediaRegistryProvider).getById(mediaId);
    if (media != null && media.durationMs > 0) return media.durationMs;
    return 0;
  }

  Future<void> _maybeUpdateMediaLanguage({
    required String? detected,
    required String persistedLanguage,
  }) async {
    if (detected == null || detected.isEmpty) return;
    final registry = ref.read(mediaRegistryProvider);
    final hit = await registry.probeBoth(mediaId);
    final current = hit.video?.language ?? hit.audio?.language;
    if (current == null || current == persistedLanguage) return;
    await registry.updateLanguage(mediaId, detected);
  }

  /// Maps the worker's long-form failure categories onto the coarse
  /// analytics vocabulary (never raw categories in payloads).
  static AnalyticsFailureReason asrLongFormFailureReason(String category) =>
      switch (category) {
        'billing_exhausted' ||
        'credits_exhausted' => AnalyticsFailureReason.credits,
        'unsupported_media' => AnalyticsFailureReason.local,
        'provider_timeout' => AnalyticsFailureReason.network,
        'provider_failure' => AnalyticsFailureReason.server,
        _ => AnalyticsFailureReason.unknown,
      };

  void _setPhase(AsrGenerationPhase phase, {bool clearProgress = false}) {
    if (_cancelToken?.isCompleted ?? false) return;
    _updateJob((j) => j.copyWith(phase: phase, clearProgress: clearProgress));
  }

  /// Enters [AsrGenerationPhase.recognizing] and, when the audio length is
  /// known, starts a determinate estimate.
  ///
  /// The bundled local service reports nothing until the whole file comes
  /// back, so without this the panel shows a spinner plus a stopwatch and an
  /// indeterminate bar underneath it — indistinguishable from a hang.
  void _beginRecognizingProgress(double? durationSeconds) {
    _stopRecognizingProgress(recordSample: false);
    _setPhase(AsrGenerationPhase.recognizing, clearProgress: true);
    final capability = ref.read(asrCapabilityProvider);
    final engineName = capability is LocalQwenAsrCapability
        ? 'Qwen3-ASR'
        : capability is LocalSubgenAsrCapability
        ? 'Whisper large-v3-turbo'
        : null;
    _updateJob((j) => j.copyWith(engineName: engineName));
    if (capability is! LocalQwenAsrCapability) {
      unawaited(_armRecognitionEstimate(durationSeconds));
    }
  }

  /// Seeds the estimate from the device the local service actually loaded on
  /// (CPU vs CUDA is a 15× difference), then starts the ticking bar.
  Future<void> _armRecognitionEstimate(double? durationSeconds) async {
    final seconds = durationSeconds;
    if (seconds == null || seconds <= 0) return;
    try {
      final hint = await ref.read(asrServiceProvider).expectedRealtimeFactor();
      if (hint != null) AsrRecognitionProgress.seedFromDevice(hint);
    } on Object {
      // A hint, not a dependency — fall back to the calibrated/seed rate.
    }
    // The pass may have finished (or been cancelled) while we asked.
    if (_cancelToken?.isCompleted ?? false) return;
    if (state.valueOrNull?.phase != AsrGenerationPhase.recognizing) return;

    final estimate = AsrRecognitionProgress(audioSeconds: seconds);
    _recognition = estimate;
    _progressTicker = Timer.periodic(const Duration(milliseconds: 400), (_) {
      if (state.valueOrNull?.phase != AsrGenerationPhase.recognizing) return;
      _updateJob((j) => j.copyWith(progress: estimate.progress));
    });
  }

  /// Stops the estimate ticker; [recordSample] feeds the measured wall-clock
  /// cost back into the shared rate so the next pass is closer.
  void _stopRecognizingProgress({required bool recordSample}) {
    _progressTicker?.cancel();
    _progressTicker = null;
    final estimate = _recognition;
    _recognition = null;
    if (recordSample) estimate?.recordCompletion();
  }

  void _setError(
    String messageKey, {
    AnalyticsFailureReason reason = AnalyticsFailureReason.unknown,
  }) {
    state = AsyncValue.data(
      AsrGenerationJob(
        mediaId: mediaId,
        language: '',
        phase: AsrGenerationPhase.error,
        errorMessage: messageKey,
        completedAt: DateTime.now(),
      ),
    );
    ref
        .read(analyticsProvider)
        .capture(
          AnalyticsEvents.transcriptGenerationFailed,
          properties: AnalyticsEvents.transcriptFailed(
            source: AnalyticsEvents.sourceAsr,
            reason: reason,
          ),
        );
  }

  void _setCancelled() {
    state = AsyncValue.data(
      AsrGenerationJob(
        mediaId: mediaId,
        language: '',
        phase: AsrGenerationPhase.cancelled,
        completedAt: DateTime.now(),
      ),
    );
    ref
        .read(analyticsProvider)
        .capture(
          AnalyticsEvents.transcriptGenerationFailed,
          properties: AnalyticsEvents.transcriptFailed(
            source: AnalyticsEvents.sourceAsr,
            reason: AnalyticsFailureReason.cancelled,
          ),
        );
  }

  void _updateJob(AsrGenerationJob Function(AsrGenerationJob) update) {
    final current = state.valueOrNull;
    if (current == null) return;
    state = AsyncValue.data(update(current));
  }

  String _mapProviderError(Object e) {
    if (e is QwenAsrFailure) return e.messageKey;
    if (e is NetworkFailure) return 'asrErrorNetwork';
    if (e is AsrLongFormJobException) {
      return asrLongFormFailureMessageKey(e);
    }
    return 'asrErrorGeneric';
  }
}

/// Singleton extractor (cheap; no state).
@Riverpod(keepAlive: true)
AsrAudioExtractor asrAudioExtractor(Ref ref) => const AsrAudioExtractor();
