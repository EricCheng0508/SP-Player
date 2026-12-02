/// Domain models and pure helpers for the AI translation track.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import 'package:enjoy_player/core/application/app_language_catalog.dart';
import 'package:enjoy_player/core/ids/enjoy_ids.dart';
import 'package:enjoy_player/core/utils/text_normalization.dart';
import 'package:enjoy_player/data/subtitle/subtitle_markup_parser.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

/// Deterministic AI translation track id for a media + target language.
String autoTranslateAiTrackId({
  required String targetType,
  required String mediaId,
  required String targetLanguage,
}) => enjoyTranscriptId(
  targetType: targetType,
  targetId: mediaId,
  language: targetLanguage,
  source: 'ai',
);

/// Whether [aiLines] no longer matches [primaryLines] timings/count or [primaryId].
bool isAutoTranslateTimelineStale({
  required String? referencePrimaryId,
  required String primaryId,
  required List<TranscriptLine> primaryLines,
  required List<TranscriptLine> aiLines,
}) {
  if (referencePrimaryId != primaryId) return true;
  if (primaryLines.length != aiLines.length) return true;
  for (var i = 0; i < primaryLines.length; i++) {
    if (primaryLines[i].startMs != aiLines[i].startMs ||
        primaryLines[i].durationMs != aiLines[i].durationMs) {
      return true;
    }
  }
  return false;
}

/// Builds a skeleton timeline mirroring primary timings with empty text.
List<TranscriptLine> buildAutoTranslateSkeleton(
  List<TranscriptLine> primaryLines,
) {
  return primaryLines
      .map(
        (p) => TranscriptLine(
          text: '',
          startMs: p.startMs,
          durationMs: p.durationMs,
        ),
      )
      .toList();
}

/// Normalizes primary cue text for translation cache identity.
String normalizeAutoTranslateSourceText(String raw) {
  final plain = plainTextFromSubtitleMarkup(raw).trim();
  if (plain.isEmpty) return '';
  return collapseWhitespace(plain);
}

/// Content key for a primary cue + language pair (truncated SHA-256 hex).
String autoTranslateSourceKey({
  required String primaryText,
  required String sourceLanguage,
  required String targetLanguage,
}) {
  final normalized = normalizeAutoTranslateSourceText(primaryText);
  final src = workerLanguageBase(sourceLanguage);
  final tgt = workerLanguageBase(targetLanguage);
  final payload = '$normalized|$src|$tgt';
  return sha256.convert(utf8.encode(payload)).toString().substring(0, 32);
}

typedef _SourceKeyEntry = ({String source, String target, String key});

/// Expected source keys memoized per primary line instance.
///
/// Weak keys: an entry dies with the line it was derived from, so no
/// eviction policy is needed. [TranscriptLine.text] is final, so a cached
/// key stays valid for the instance's lifetime.
final Expando<_SourceKeyEntry> _sourceKeyMemo = Expando<_SourceKeyEntry>(
  'autoTranslateSourceKeyForLine',
);

/// Number of keys derived rather than read from [_sourceKeyMemo].
@visibleForTesting
int autoTranslateSourceKeyDerivationCount = 0;

String _sourceKeyForPrimaryLine(
  TranscriptLine primaryLine,
  String sourceLanguage,
  String targetLanguage,
) {
  final memoized = _sourceKeyMemo[primaryLine];
  if (memoized != null &&
      memoized.source == sourceLanguage &&
      memoized.target == targetLanguage) {
    return memoized.key;
  }
  final key = autoTranslateSourceKey(
    primaryText: primaryLine.text,
    sourceLanguage: sourceLanguage,
    targetLanguage: targetLanguage,
  );
  _sourceKeyMemo[primaryLine] = (
    source: sourceLanguage,
    target: targetLanguage,
    key: key,
  );
  autoTranslateSourceKeyDerivationCount++;
  return key;
}

/// Secondary text for AI overlay at [lineIndex], or null when empty / soft-stale.
///
/// Uses primary index (not time matching). When [sourceLanguage] and
/// [targetLanguage] are set, requires [TranscriptLine.sourceKey] to match.
String? resolveAutoTranslateSecondaryText({
  required List<TranscriptLine> primaryLines,
  required List<TranscriptLine> aiLines,
  required int lineIndex,
  String? sourceLanguage,
  String? targetLanguage,
}) {
  if (lineIndex < 0 || lineIndex >= primaryLines.length) return null;
  if (lineIndex >= aiLines.length) return null;
  final slot = aiLines[lineIndex];
  final text = slot.text.trim();
  if (text.isEmpty) return null;

  final src = sourceLanguage;
  final tgt = targetLanguage;
  if (src != null && src.isNotEmpty && tgt != null && tgt.isNotEmpty) {
    final expected = _sourceKeyForPrimaryLine(
      primaryLines[lineIndex],
      src,
      tgt,
    );
    final stored = slot.sourceKey;
    if (stored == null || stored != expected) return null;
  }
  return slot.text;
}

/// Window from the first buffered translated line to the row flush
/// (issue #810 D1). A hard kill loses at most this much translated text;
/// a normal screen exit flushes everything pending immediately.
const Duration kAutoTranslateFlushInterval = Duration(milliseconds: 1000);

// --- Full-video manual batch translation (ADR-0106 §5, 2026-11-27 decision).

/// Lines merged into ONE translation request. Merging cuts request count by
/// this factor (344 lines → 18 requests) and gives the model cross-line
/// context so terminology and person naming stay consistent.
const kFullTranslateBatchSize = 20;

/// Batch requests in flight simultaneously. The old per-line path ran at
/// concurrency 2 with one request per line — the measured cause of slow
/// full-video translation. Batch-level concurrency 6 targets ~1–2 min for a
/// 344-line episode over a cloud LLM.
const kFullTranslateConcurrency = 6;

/// Cues per request for the managed local TranslateGemma server.
///
/// The numbered-batch protocol cannot be trusted there: llama-server runs the
/// GGUF with `--no-jinja`, so the numbered contract is a plain-text request the
/// model answers with syntactically valid but *shifted* numbering, which
/// persisted each Chinese line under the NEXT English cue. One cue per request
/// removes the numbering contract entirely.
const kLocalFullTranslateBatchSize = 1;

/// In-flight requests for the local per-cue path. llama-server serializes
/// generation anyway; two keeps a reply decoding while the next is queued.
const kLocalFullTranslateConcurrency = 2;

/// Cache version stamped on an AI track translated by the local per-cue path.
const kLocalFullTranslateCacheVersion = 'local-native-cue-v2';

/// Whether [stamp] marks a local cache the per-cue path must rewrite.
///
/// Only stamps written by a local path are eligible, and only when they are not
/// the current [kLocalFullTranslateCacheVersion] — an absent stamp (cloud runs,
/// manual imports, pre-stamp installs) is never rewritten behind the user's
/// back. `translateAll(force: true)` remains the explicit repair.
bool isAffectedLocalTranslateCache(String? stamp) {
  if (stamp == null || stamp.isEmpty) return false;
  return stamp.startsWith('local-') && stamp != kLocalFullTranslateCacheVersion;
}

/// Phases of the manual full-video translation job (banner drives off this).
enum FullTranslatePhase {
  /// No run yet for this media (banner shows the call-to-action).
  idle,

  /// Batches in flight; [FullTranslateUiState.translatedCount] grows per
  /// persisted batch.
  running,

  /// Stopped before completion (user cancel / batches failed) — cached
  /// progress stays usable, "continue translation" resumes from the first
  /// untranslated line.
  paused,

  /// Every line has cached text; reopening the media shows translations
  /// directly.
  done,
}

/// Why a full-video translation run is paused / refused. UI maps these to
/// l10n strings — the controller carries no user-facing text.
enum FullTranslateBlockReason {
  /// No LLM configured (cloud) or capability unavailable.
  noLlm,

  /// Guard failures: no native language, no primary track, same language.
  noTranslatableSource,

  /// Track creation failed.
  trackFailed,

  /// Some batches failed; [FullTranslateUiState.failedCount] says how many.
  partialFailure,

  /// User stopped the run; continue translation resumes.
  stopped,

  /// Translation is configured to run on the managed local TranslateGemma
  /// server, but its runtime/model components are not installed. Distinct from
  /// [noLlm]: the profile is set, only the offline components are missing.
  localComponentsMissing,
}

/// Decides why full-video translation cannot run, from an already-hydrated
/// [config] plus the two environment facts the decision needs.
///
/// Pure on purpose: the hydration bug this guards against lived in *when* the
/// config was read, so the rule itself must be testable without a provider
/// container — and it must never consult a capability provider that could
/// still be holding defaults.
///
/// Returns `null` when the persisted endpoint is usable. `noLlm` means the
/// endpoint/key is missing; [FullTranslateBlockReason.localComponentsMissing]
/// means the endpoint *is* the managed local TranslateGemma but its offline
/// runtime/model are not installed. No fallback and no mode switch: the
/// endpoint the user persisted is the one judged.
FullTranslateBlockReason? fullTranslateBlockerFor({
  required AIServiceConfig config,
  required bool hasApiKey,
  required Map<ComponentKind, bool> installedComponents,
}) {
  final llm = config.llmByok;
  if (llm == null) return FullTranslateBlockReason.noLlm;
  if (!isLocalLlmEndpoint(llm.baseUrl)) {
    return hasApiKey ? null : FullTranslateBlockReason.noLlm;
  }
  final ready =
      installedComponents[ComponentKind.mtRuntime] == true &&
      installedComponents[ComponentKind.mtModel] == true;
  return ready ? null : FullTranslateBlockReason.localComponentsMissing;
}

/// UI state for the full-video translation banner. Progress is derived from
/// the AI track itself (empty text = untranslated, non-empty = cached), so a
/// crash or force-kill never loses more than the batch in flight.
class FullTranslateUiState {
  const FullTranslateUiState({
    this.phase = FullTranslatePhase.idle,
    this.translatedCount = 0,
    this.totalCount = 0,
    this.lastTranslatedStartMs = 0,
    this.failedCount = 0,
    this.blockReason,
  });

  final FullTranslatePhase phase;
  final int translatedCount;
  final int totalCount;

  /// Start position of the furthest translated line — powers the
  /// "已翻译到视频第 X 分钟" meta line without re-reading the DB per batch.
  final int lastTranslatedStartMs;

  final int failedCount;
  final FullTranslateBlockReason? blockReason;

  bool get isComplete =>
      phase == FullTranslatePhase.done ||
      (totalCount > 0 && translatedCount >= totalCount);

  FullTranslateUiState copyWith({
    FullTranslatePhase? phase,
    int? translatedCount,
    int? totalCount,
    int? lastTranslatedStartMs,
    int? failedCount,
    FullTranslateBlockReason? blockReason,
    bool clearBlockReason = false,
  }) {
    return FullTranslateUiState(
      phase: phase ?? this.phase,
      translatedCount: translatedCount ?? this.translatedCount,
      totalCount: totalCount ?? this.totalCount,
      lastTranslatedStartMs:
          lastTranslatedStartMs ?? this.lastTranslatedStartMs,
      failedCount: failedCount ?? this.failedCount,
      blockReason: clearBlockReason ? null : (blockReason ?? this.blockReason),
    );
  }
}
