/// Shared UI entry point for local-file ASR generation.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/media_registry_provider.dart';
import 'package:enjoy_player/data/db/media_target_resolver.dart';
import 'package:enjoy_player/features/asr/application/asr_failure_messages.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_controller.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/application/asr_long_media_dialog.dart';
import 'package:enjoy_player/features/asr/data/asr_audio_extractor.dart';
import 'package:enjoy_player/features/library/domain/media.dart'
    as library_media;
import 'package:enjoy_player/features/player/domain/playable_source.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';
import 'package:enjoy_player/features/transcript/presentation/import_subtitle_language_dialog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Starts ASR only for a local library file and surfaces the terminal outcome.
///
/// Unmount safety: the menu sheet that calls this closes while the language /
/// long-media dialogs are up, and by the time generation finishes the sheet's
/// widget is long gone. Everything derived from [ref] is therefore captured
/// **before the first await** — providers, the generation controller notifier,
/// and the [AppLocalizations] instance — and terminal notices go through the
/// global messenger ([AppNotice.successGlobal] etc.). Using `ref` after
/// unmount used to throw "Bad state: Using ref when a widget is about to or
/// has been unmounted" and the whole generation died silently before starting.
///
/// A ticked **Translate after recognition** translates with `force: true`:
/// re-recognition must re-translate even when the previous track's cache is
/// complete, otherwise the run is a silent no-op.
Future<void> launchAsrGeneration(
  BuildContext context,
  WidgetRef ref, {
  required String mediaId,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final db = ref.read(appDatabaseProvider);
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final registry = ref.read(mediaRegistryProvider);
  final controller = ref.read(
    asrGenerationControllerProvider(mediaId).notifier,
  );

  final media = await registry.getById(mediaId);
  final source = await resolvePlayableSource(db, mediaId);
  if (media == null || source is! LocalFilePlayableSource) {
    if (context.mounted) {
      AppNotice.error(context, l10n.asrErrorUnsupportedSource);
    } else {
      AppNotice.errorGlobal(l10n.asrErrorUnsupportedSource);
    }
    return;
  }

  final kind = media.kind == library_media.MediaKind.video
      ? MediaKind.video
      : MediaKind.audio;
  final storedLanguage = media.language;
  if (!context.mounted) return;
  final language = await showAsrLanguageDialog(
    context,
    initialLanguage: storedLanguage,
  );
  if (language == null) return;
  if (!context.mounted) return;
  final refreshed = await registry.getById(mediaId);
  if (refreshed == null) {
    AppNotice.errorGlobal(l10n.asrErrorUnsupportedSource);
    return;
  }
  final durationSeconds = refreshed.durationMs ~/ 1000;
  if (!context.mounted) return;
  final confirmed = await showAsrLongMediaConfirmDialog(
    context,
    mediaDurationSeconds: durationSeconds,
  );
  if (confirmed != true) return;

  final generation = language.translateAfterRecognition
      ? container.listen(asrGenerationControllerProvider(mediaId), (_, _) {})
      : null;
  try {
    final job = await controller.generateTranscript(
      mediaSourceUri: source.uri,
      kind: kind,
      language: language.language,
      autoDetect: language.language == null,
    );

    if (job == null) return;
    if (job.phase == AsrGenerationPhase.success) {
      AppNotice.successGlobal(l10n.asrStatusSuccess);
      final trackId = job.trackId;
      if (generation == null || generation.closed || trackId == null) return;
      await translateAfterRecognition(
        container: container,
        mediaId: mediaId,
        trackId: trackId,
        isCurrent: () => !generation.closed,
      );
    } else if (job.phase == AsrGenerationPhase.error) {
      AppNotice.errorGlobal(asrMessageForKey(l10n, job.errorMessage));
    }
  } finally {
    generation?.close();
  }
}

/// Translates the track a recognition pass just saved, once it is the primary.
///
/// `force: true` is the contract: a re-recognised track usually reproduces the
/// same cues, so the previous cache still matches and a plain resume would
/// translate nothing (see [docs/features/asr.md]).
@visibleForTesting
Future<void> translateAfterRecognition({
  required ProviderContainer container,
  required String mediaId,
  required String trackId,
  bool Function()? isCurrent,
}) async {
  if (isCurrent != null && !isCurrent()) return;
  final repo = container.read(transcriptRepositoryProvider);
  final primary = await repo.primaryTranscriptRowForMedia(mediaId);
  if ((isCurrent != null && !isCurrent()) || primary?.id != trackId) return;
  final provider = fullTranslateCtrlProvider(mediaId);
  final translation = container.listen(provider, (_, _) {});
  try {
    await container.read(provider.notifier).translateAll(force: true);
  } finally {
    translation.close();
  }
}
