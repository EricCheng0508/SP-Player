/// Side-effecting flows owned by the subtitle track picker's action list
/// (refresh, delete).
///
/// Import, extract, and generate have their own modules
/// ([`import_subtitle_file.dart`], `transcript_embedded_extract.dart`,
/// `asr_generation_launcher.dart`) shared with the transcript empty state.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_modal.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import '../application/transcript_fetch_controller.dart';
import '../application/transcript_repository_provider.dart';
import '../domain/transcript_fetch_status.dart';
import '../domain/transcript_track.dart';

/// Re-fetches cloud transcripts for [mediaId], surfacing a success notice
/// unless the fetch controller ended in the error state.
Future<void> refreshCloudTranscripts(
  BuildContext context,
  WidgetRef ref,
  String mediaId,
) async {
  final l10n = AppLocalizations.of(context)!;
  await ref
      .read(transcriptFetchCtrlProvider(mediaId).notifier)
      .refreshFromCloud();
  if (context.mounted) {
    final status = ref.read(transcriptFetchStatusProvider(mediaId));
    if (status.status != TranscriptFetchStatus.error) {
      AppNotice.success(context, l10n.subtitlesRefreshDone);
    }
  }
}

/// Confirms, then deletes [track] from the repository.
///
/// [displayName] is what the picker shows for [track]; the confirmation repeats
/// it so a user with several tracks knows exactly which one goes.
Future<void> confirmAndDeleteTranscriptTrack(
  BuildContext context,
  WidgetRef ref,
  TranscriptTrack track, {
  String? displayName,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final repository = ref.read(transcriptRepositoryProvider);
  final name = (displayName == null || displayName.isEmpty)
      ? (track.label.isEmpty ? track.id : track.label)
      : displayName;
  final confirmed = await showEnjoyConfirmDialog(
    context: context,
    title: l10n.subtitlesDeleteTrack,
    message: name,
    confirmLabel: MaterialLocalizations.of(context).deleteButtonTooltip,
    destructive: true,
  );
  if (confirmed != true) return;
  try {
    final deleted = await repository.deleteTranscript(track.id);
    if (!context.mounted) return;
    if (!deleted) {
      // The row is gone from the store already, or the picker held a stale id.
      // Surface it instead of leaving the track on screen with no explanation.
      AppNotice.error(context, l10n.errorGenericLoadFailed);
    }
  } on Object catch (error, stack) {
    logNamed(
      'transcript',
    ).warning('delete track failed: ${track.id}', error, stack);
    if (context.mounted) {
      AppNotice.error(context, l10n.errorGenericLoadFailed);
    }
  }
}
