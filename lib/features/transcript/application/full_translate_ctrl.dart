/// Manual full-video batch translation (ADR-0106 §5, 2026-11-27 decision).
///
/// Replaces the follow-playback per-line auto translate as the primary
/// translation path: the user explicitly clicks「翻译全片」and every line is
/// translated in merged batches (one request per ~20 lines, 6 in flight).
///
/// Progress is DERIVED, never stored separately: the AI track's lines are the
/// source of truth (empty text = untranslated, non-empty = cached), so a
/// crash or force-kill loses at most the batch in flight and reopening the
/// media shows cached translations immediately. Resume = re-run with
/// [force=false]; the scheduler receives whatever is still untranslated.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/application/app_language_catalog.dart';
import '../../../core/application/app_preferences_provider.dart';
import '../../../core/logging/log.dart';
import '../../../core/riverpod/async_value_x.dart';
import '../../../data/api/byok_secret_store.dart';
import '../../../data/db/app_database.dart';
import '../../../data/db/app_database_provider.dart';
import '../../../data/db/settings_keys.dart';
import '../../../data/subtitle/subtitle_markup_parser.dart';
import '../../../data/subtitle/transcript_line.dart';
import '../../ai/application/ai_capability_providers.dart';
import '../../ai/application/ai_modality_config_controller.dart';
import '../../ai/data/byok/batch_translation.dart';
import '../../ai/data/byok/byok_translation_capability.dart';
import '../../ai/domain/capabilities/llm_capability.dart';
import '../../ai/domain/modality_kind.dart';
import '../../local_components/data/component_store.dart';
import '../../local_components/domain/component_catalog.dart';
import 'active_transcript_provider.dart';
import 'all_transcripts_provider.dart';
import 'transcript_repository_provider.dart';
import '../domain/auto_translate.dart';
import '../domain/transcript_generation_info.dart';
import 'full_translate_scheduler.dart';

part 'full_translate_ctrl.g.dart';

final Logger _log = logNamed('full_translate');

@riverpod
class FullTranslateCtrl extends _$FullTranslateCtrl {
  bool _running = false;
  bool _cancelRequested = false;
  Completer<void>? _cancelSignal;
  final _flushHookRepos = <TranscriptRepository>[];
  int _hydrationRevision = 0;

  /// Repository access: every distinct instance is registered for the
  /// disposal flush of its pending buffered writes — a force-kill loses at
  /// most the debounce window.
  TranscriptRepository _repo() {
    final repo = ref.read(transcriptRepositoryProvider);
    if (_flushHookRepos.isEmpty) {
      ref.onDispose(_flushRegisteredRepos);
    }
    if (!_flushHookRepos.contains(repo)) {
      _flushHookRepos.add(repo);
    }
    return repo;
  }

  void _flushRegisteredRepos() {
    for (final repo in _flushHookRepos) {
      unawaited(repo.flushAutoTranslateWrites());
    }
  }

  /// Awaits the persisted AI config, then reports why translation cannot run
  /// — `null` when the configured endpoint is usable.
  ///
  /// The distinction the banner needs: an unconfigured **cloud** profile and a
  /// configured-but-uninstalled **local** TranslateGemma are different
  /// problems with different fixes, so they get different block reasons.
  /// Nothing here falls back to another engine or switches mode: the endpoint
  /// the user persisted is the one that must be judged.
  Future<FullTranslateBlockReason?> _resolveTranslationBlocker() async {
    final controller = ref.read(aiModalityConfigCtrlProvider.notifier);
    // A read of the notifier's own state is not enough — `build` hands back
    // `AiModalityConfigs.defaults` until `_hydrate` completes.
    await controller.hydrated;
    if (!ref.mounted) return FullTranslateBlockReason.stopped;
    final config = translationConfigOf(ref.read(aiModalityConfigCtrlProvider));
    if (config.llmByok == null) return FullTranslateBlockReason.noLlm;

    var hasApiKey = false;
    if (!isLocalTranslationConfig(config)) {
      // Cloud profile: the endpoint is set, but a readable key is still
      // required. An unreadable secret store counts as missing rather than
      // crashing the run.
      try {
        hasApiKey = await ref
            .read(byokSecretStoreProvider)
            .hasApiKey(ModalityKind.llm);
      } on Object catch (e, st) {
        _log.warning('translation key check failed: $e', e, st);
      }
    }
    var installed = const <ComponentKind, bool>{};
    if (isLocalTranslationConfig(config)) {
      try {
        await ref.read(componentRootSettingProvider.future);
        installed = ref.read(componentInstalledProvider);
      } on Object catch (e, st) {
        _log.warning('local component check failed: $e', e, st);
      }
    }
    return fullTranslateBlockerFor(
      config: config,
      hasApiKey: hasApiKey,
      installedComponents: installed,
    );
  }

  /// LLM the batch scheduler calls, resolved from the hydrated config.
  ///
  /// [_resolveTranslationBlocker] already guaranteed a usable endpoint, so this
  /// reads the capability provider (now hydrated) instead of re-deriving it.
  LlmCapability _translationEngine() {
    final capability = ref.read(translationCapabilityProvider);
    if (capability is ByokTranslationCapability) return capability.llm;
    throw StateError('Translation capability is not BYOK-backed');
  }

  /// Whether the persisted translation endpoint is the managed local server.
  ///
  /// Read from the already-hydrated config the blocker judged, so the batch
  /// strategy can never disagree with the endpoint that will actually be called.
  bool _isLocalTranslationEndpoint() {
    final config = translationConfigOf(ref.read(aiModalityConfigCtrlProvider));
    return isLocalTranslationConfig(config);
  }

  /// Per-track stamp naming the translation path that produced the cached text
  /// of AI track [aiTranscriptId], or null when no stamp was ever written.
  Future<String?> _readCacheStamp(String aiTranscriptId) async {
    try {
      final db = ref.read(appDatabaseProvider);
      return await db.settingsDao.readSetting(
        SettingsKeys.translationCacheVersions.keyFor(aiTranscriptId),
      );
    } on Object catch (e, st) {
      _log.warning('read translation cache stamp failed: $e', e, st);
      return null;
    }
  }

  Future<void> _writeCacheStamp(String aiTranscriptId, String? stamp) async {
    try {
      final db = ref.read(appDatabaseProvider);
      final key = SettingsKeys.translationCacheVersions.keyFor(aiTranscriptId);
      if (stamp == null) {
        await db.settingsDao.deleteSetting(key);
      } else {
        await db.settingsDao.writeSetting(key, stamp);
      }
      if (stamp != null) {
        await db.settingsDao.writeSetting(
          SettingsKeys.transcriptGenerationInfo.keyFor(aiTranscriptId),
          TranscriptGenerationInfo(
            kind: 'translation',
            origin: stamp.startsWith('local-') ? 'local' : 'cloud',
            completedAt: DateTime.now(),
          ).encode(),
        );
      }
    } on Object catch (e, st) {
      _log.warning('write translation cache stamp failed: $e', e, st);
    }
  }

  @override
  FullTranslateUiState build(String mediaId) {
    ref.onDispose(_signalCancellation);
    ref.listen(activeTranscriptIdProvider(mediaId), (before, after) {
      if (!_running && before?.value != after.value)
        unawaited(_hydrateProgress());
    });
    ref.listen(allTranscriptsForMediaProvider(mediaId), (before, after) {
      if (!_running && after.asData != null) unawaited(_hydrateProgress());
    });
    ref.listen(appPreferencesCtrlProvider, (before, after) {
      if (!_running &&
          before?.valueOrNull?.effectiveNativeLanguage !=
              after.valueOrNull?.effectiveNativeLanguage)
        unawaited(_hydrateProgress());
    });
    unawaited(_hydrateProgress());
    return const FullTranslateUiState();
  }

  /// Reads cached progress from the AI track (if any) so reopening a media
  /// shows「翻译完成」or「上次中断 n / total」without a new run.
  Future<void> _hydrateProgress() async {
    final revision = ++_hydrationRevision;
    bool current() =>
        ref.mounted && !_running && revision == _hydrationRevision;
    try {
      final repo = _repo();
      final primaryRow = await repo.primaryTranscriptRowForMedia(mediaId);
      if (!current()) return;
      if (primaryRow == null) {
        state = const FullTranslateUiState();
        return;
      }
      final rows = await repo.transcriptRowsForMedia(mediaId);
      if (!current()) return;
      final native = ref
          .read(appPreferencesCtrlProvider)
          .valueOrNull
          ?.effectiveNativeLanguage;
      TranscriptRow? aiRow;
      for (final row in rows) {
        if (row.source == 'ai' &&
            row.referenceId == primaryRow.id &&
            row.language == native) {
          aiRow = row;
          break;
        }
      }
      final primaryLines = repo.linesForRow(primaryRow);
      final aiLines = aiRow == null
          ? const <TranscriptLine>[]
          : repo.linesForRow(aiRow);
      if (aiRow == null ||
          aiLines.isEmpty ||
          repo.isAutoTranslateTrackStale(
            aiReferenceId: aiRow.referenceId,
            primaryId: primaryRow.id,
            primaryLines: primaryLines,
            aiLines: aiLines,
          )) {
        state = const FullTranslateUiState();
        return;
      }
      final progress = _progressFrom(
        primaryLines,
        aiLines,
        primaryRow.language,
        aiRow.language,
      );
      // A cache proven to come from the broken local numbered path is not
      // "done": keeping it would hide the repair behind「翻译完成」. The counts
      // stay truthful (the stale text is still on screen); only the phase drops
      // back to idle so the banner offers the retranslate.
      final affected = isAffectedLocalTranslateCache(
        await _readCacheStamp(aiRow.id),
      );
      if (!current()) return;
      state = affected && progress.phase == FullTranslatePhase.done
          ? progress.copyWith(phase: FullTranslatePhase.idle)
          : progress;
    } on Object catch (e, st) {
      _log.warning('hydrate progress failed: $e', e, st);
    }
  }

  FullTranslateUiState _progressFrom(
    List<TranscriptLine> primaryLines,
    List<TranscriptLine> aiLines,
    String sourceLanguage,
    String targetLanguage,
  ) {
    var translated = 0;
    var lastStartMs = 0;
    for (var i = 0; i < aiLines.length; i++) {
      final line = aiLines[i];
      if (resolveAutoTranslateSecondaryText(
            primaryLines: primaryLines,
            aiLines: aiLines,
            lineIndex: i,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
          ) !=
          null) {
        translated++;
        if (line.startMs > lastStartMs) lastStartMs = line.startMs;
      }
    }
    return FullTranslateUiState(
      phase: translated >= aiLines.length
          ? FullTranslatePhase.done
          : FullTranslatePhase.idle,
      translatedCount: translated,
      totalCount: aiLines.length,
      lastTranslatedStartMs: lastStartMs,
    );
  }

  /// One-shot full-video translation. Safe to re-enter while running (no-op);
  /// resuming after an interruption just calls it again — untranslated lines
  /// are recomputed from the DB.
  Future<void> translateAll({bool force = false}) async {
    if (_running) return;
    _hydrationRevision++;
    _cancelRequested = false;
    _cancelSignal = Completer<void>();
    _running = true;
    state = state.copyWith(
      phase: FullTranslatePhase.running,
      failedCount: 0,
      clearBlockReason: true,
    );
    try {
      await _translate(force: force);
    } on Object catch (error, stack) {
      _log.warning('Translation could not finish', error, stack);
      if (ref.mounted) {
        state = state.copyWith(
          phase: FullTranslatePhase.paused,
          blockReason: FullTranslateBlockReason.trackFailed,
        );
      }
    } finally {
      _running = false;
      _cancelSignal = null;
      if (ref.mounted && state.phase == FullTranslatePhase.running) {
        state = state.copyWith(
          phase: FullTranslatePhase.paused,
          blockReason: FullTranslateBlockReason.stopped,
        );
      }
    }
  }

  bool get _shouldStop => !ref.mounted || _cancelRequested;

  Future<void> _translate({required bool force}) async {
    final native = ref
        .read(appPreferencesCtrlProvider)
        .valueOrNull
        ?.effectiveNativeLanguage;
    if (native == null || native.isEmpty) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.noTranslatableSource,
      );
      return;
    }

    final repo = _repo();
    final primaryRow = await repo.primaryTranscriptRowForMedia(mediaId);
    if (_shouldStop) return;
    if (primaryRow == null) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.noTranslatableSource,
      );
      return;
    }
    final primaryLines = repo.linesForRow(primaryRow);
    if (primaryLines.isEmpty) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.noTranslatableSource,
      );
      return;
    }
    final sourceLanguage = primaryRow.language;
    if (workerLanguageBase(sourceLanguage) == workerLanguageBase(native)) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.noTranslatableSource,
      );
      return;
    }

    final aiId = await repo.ensureAutoTranslateTrack(
      mediaId: mediaId,
      primaryTranscriptId: primaryRow.id,
      targetLanguage: native,
      primaryLines: primaryLines,
    );
    if (_shouldStop) return;
    if (aiId == null) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.trackFailed,
      );
      return;
    }
    final aiRow = await repo.transcriptRowById(aiId);
    if (_shouldStop) return;
    if (aiRow == null) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.trackFailed,
      );
      return;
    }
    final aiLines = repo.linesForRow(aiRow);
    if (aiLines.isEmpty) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: FullTranslateBlockReason.trackFailed,
      );
      return;
    }

    // Batch translation rides the same LLM the per-line capability resolves
    // (cloud LLM or local llama-server), keeping one config surface — but the
    // decision must wait for the persisted config, not read a provider that is
    // still on its defaults. `AiModalityConfigCtrl.build` returns
    // `AiModalityConfigs.defaults` synchronously and hydrates in a microtask,
    // so the FIRST「翻译全片」of a session read an empty `llmByok` and paused
    // with `noLlm` while the second click (hydration finished) worked.
    final blockReason = await _resolveTranslationBlocker();
    if (_shouldStop) return;
    if (blockReason != null) {
      state = state.copyWith(
        phase: FullTranslatePhase.paused,
        blockReason: blockReason,
      );
      return;
    }
    final LlmCapability engine = _translationEngine();
    await repo.selectTranslationIfAbsent(mediaId, primaryRow.id, aiId);
    if (_shouldStop) return;

    final localEndpoint = _isLocalTranslationEndpoint();
    final affectedCache = isAffectedLocalTranslateCache(
      await _readCacheStamp(aiId),
    );
    if (_shouldStop) return;
    final replaceCached = force || affectedCache;
    if (replaceCached) {
      for (var i = 0; i < aiLines.length; i++) {
        if (aiLines[i].sourceKey == null) continue;
        await repo.updateAutoTranslateLineText(
          aiTranscriptId: aiId,
          lineIndex: i,
          text: aiLines[i].text,
        );
      }
      await repo.flushAutoTranslateWrites();
      await _writeCacheStamp(aiId, null);
      if (_shouldStop) return;
    }

    // Untranslated indexes derive from the track itself (resume semantics).
    final untranslated = <int>[];
    var translatedCount = 0;
    var lastStartMs = 0;
    for (var i = 0; i < aiLines.length; i++) {
      final hasText =
          resolveAutoTranslateSecondaryText(
            primaryLines: primaryLines,
            aiLines: aiLines,
            lineIndex: i,
            sourceLanguage: sourceLanguage,
            targetLanguage: native,
          ) !=
          null;
      if (!hasText || replaceCached) {
        untranslated.add(i);
      } else {
        translatedCount++;
        if (aiLines[i].startMs > lastStartMs) {
          lastStartMs = aiLines[i].startMs;
        }
      }
    }
    if (untranslated.isEmpty) {
      state = FullTranslateUiState(
        phase: FullTranslatePhase.done,
        translatedCount: aiLines.length,
        totalCount: aiLines.length,
        lastTranslatedStartMs: lastStartMs,
      );
      return;
    }

    var failedCount = 0;
    state = FullTranslateUiState(
      phase: FullTranslatePhase.running,
      translatedCount: translatedCount,
      totalCount: aiLines.length,
      lastTranslatedStartMs: lastStartMs,
    );
    _log.info(
      'translateAll: total=${aiLines.length} todo=${untranslated.length} '
      'force=$force',
    );

    void applyBatch(List<int> indexes, List<String> translations) {
      if (_shouldStop) return;
      for (var i = 0; i < indexes.length && i < translations.length; i++) {
        final index = indexes[i];
        final sourceKey = autoTranslateSourceKey(
          primaryText: primaryLines[index].text,
          sourceLanguage: sourceLanguage,
          targetLanguage: native,
        );
        // Write buffer debounces the row rewrite (issue #810 D1); reads
        // via linesForRow see buffered text immediately.
        unawaited(
          repo.updateAutoTranslateLineText(
            aiTranscriptId: aiId,
            lineIndex: index,
            text: translations[i],
            sourceKey: sourceKey,
          ),
        );
        final startMs = primaryLines[index].startMs;
        if (startMs > lastStartMs) lastStartMs = startMs;
      }
      translatedCount += indexes.length;
      state = state.copyWith(
        translatedCount: math.min(translatedCount, aiLines.length),
        lastTranslatedStartMs: lastStartMs,
      );
    }

    final missing = <int>[];
    void recordFailure(List<int> indexes) {
      if (_shouldStop) return;
      failedCount += indexes.length;
      state = state.copyWith(failedCount: failedCount);
    }

    Future<List<String>> textsFor(List<int> indexes) async => [
      for (final i in indexes)
        plainTextFromSubtitleMarkup(primaryLines[i].text).trim(),
    ];

    final firstBatchSize = localEndpoint ? 0 : math.min(6, untranslated.length);
    final batches = [
      if (firstBatchSize > 0) untranslated.take(firstBatchSize).toList(),
      ...chunkTranslateBatches(
        untranslated.sublist(firstBatchSize),
        localEndpoint ? kLocalFullTranslateBatchSize : kFullTranslateBatchSize,
      ),
    ];

    Future<String?> translateOne(String text) => localEndpoint
        ? translateLineNative(
            llm: engine,
            line: text,
            sourceLanguage: sourceLanguage,
            targetLanguage: native,
          )
        : translateLineAlone(
            llm: engine,
            line: text,
            sourceLanguage: sourceLanguage,
            targetLanguage: native,
          );
    await FullTranslateScheduler(
      batches: batches,
      concurrency: localEndpoint
          ? kLocalFullTranslateConcurrency
          : kFullTranslateConcurrency,
      shouldCancel: () => _shouldStop,
      translateBatch: (_, texts) async {
        if (_shouldStop) return null;
        if (texts.length == 1) {
          return [await raceCancel<String?>(translateOne(texts.single))];
        }
        return raceCancel(
          translateLinesBatch(
            llm: engine,
            lines: texts,
            sourceLanguage: sourceLanguage,
            targetLanguage: native,
          ),
        );
      },
      onBatchTranslated: applyBatch,
      onBatchFailed: recordFailure,
      onMissing: missing.addAll,
    ).run(textsFor: textsFor);

    if (!_shouldStop && missing.isNotEmpty) {
      missing.sort();
      _log.info('Filling ${missing.length} missing subtitle translations');
      await FullTranslateScheduler(
        batches: chunkTranslateBatches(missing, 1),
        concurrency: localEndpoint
            ? kLocalFullTranslateConcurrency
            : kFullTranslateConcurrency,
        shouldCancel: () => _shouldStop,
        translateBatch: (indexes, texts) async {
          if (_shouldStop) return null;
          final reply = await raceCancel(translateOne(texts.single));
          return [reply];
        },
        onBatchTranslated: applyBatch,
        onBatchFailed: recordFailure,
      ).run(textsFor: textsFor);
    }
    await repo.flushAutoTranslateWrites();
    // Stamp only a run that finished: a paused run's cache is a mix of the old
    // and the new path, so it keeps the previous stamp (and stays eligible for
    // the same repair) instead of claiming the new version.
    if (!_shouldStop && translatedCount >= aiLines.length) {
      await _writeCacheStamp(
        aiId,
        localEndpoint ? kLocalFullTranslateCacheVersion : 'cloud-cue-v1',
      );
    }

    if (!ref.mounted) return;
    final complete = translatedCount >= aiLines.length;
    state = state.copyWith(
      phase: complete ? FullTranslatePhase.done : FullTranslatePhase.paused,
      blockReason: complete
          ? null
          : (_cancelRequested
                ? FullTranslateBlockReason.stopped
                : (failedCount > 0
                      ? FullTranslateBlockReason.partialFailure
                      : FullTranslateBlockReason.stopped)),
      clearBlockReason: complete,
    );
    _log.info(
      'translateAll finished: translated=$translatedCount '
      'total=${aiLines.length} failed=$failedCount cancelled=$_cancelRequested',
    );
  }

  /// Races [request] against the cancel signal.
  ///
  /// Before this, cancel only stopped NEW batches: an in-flight llama request
  /// (cold start, long reply) kept the run alive, so「停止」looked dead for
  /// minutes. Resolving the race right away lets the pool unwind; the abandoned
  /// request is ignored because its result is never awaited.
  Future<T?> raceCancel<T>(Future<T> request) {
    final signal = _cancelSignal;
    if (signal == null) return request;
    final cancelled = signal.future.then<Object?>((_) => null);
    return Future.any<Object?>(<Future<Object?>>[
      request,
      cancelled,
    ]).then((value) => value is T ? value : null);
  }

  void _signalCancellation() {
    _cancelRequested = true;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) signal.complete();
  }

  void cancel() {
    if (_running) _signalCancellation();
  }
}
