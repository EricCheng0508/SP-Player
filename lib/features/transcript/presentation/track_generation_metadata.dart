import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database_provider.dart';
import '../../../data/db/settings_keys.dart';
import '../domain/transcript_generation_info.dart';
import '../domain/transcript_track.dart';
import '../../../l10n/app_localizations.dart';
import 'subtitle_track_picker_helpers.dart';

final transcriptGenerationInfoProvider = StreamProvider.autoDispose
    .family<TranscriptGenerationInfo?, String>((ref, id) {
      final db = ref.watch(appDatabaseProvider);
      return db.settingsDao
          .watchSetting(SettingsKeys.transcriptGenerationInfo.keyFor(id))
          .map(TranscriptGenerationInfo.parse);
    });

class TrackGenerationMetadata extends ConsumerWidget {
  const TrackGenerationMetadata({
    required this.track,
    this.localFallback = false,
    super.key,
  });

  final TranscriptTrack track;
  final bool localFallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final info = ref
        .watch(transcriptGenerationInfoProvider(track.id))
        .asData
        ?.value;
    final origin = info?.origin == 'local' || (info == null && localFallback)
        ? l10n.subtitlesSourceLocal
        : info?.origin == 'cloud'
        ? l10n.subtitlesSourceCloud
        : '';
    final action = info == null
        ? (track.referenceId != null
              ? l10n.subtitlesAutoTranslate
              : l10n.subtitlesGeneratedTrack)
        : info.kind == 'recognition'
        ? l10n.subtitlesRecognitionComplete
        : l10n.subtitlesTranslationComplete;
    final at = info?.completedAt ?? track.createdAt;
    final date = at == null ? '' : trackCreatedAtLabel(context, at);
    final label = origin.isEmpty ? action : '$origin · $action';
    final detail = info == null && date.isNotEmpty
        ? '${l10n.subtitlesTrackAddedAt} $date'
        : date;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 152),
      child: Tooltip(
        message: [
          label,
          if (info?.engine != null) info!.engine!,
          detail,
        ].where((s) => s.isNotEmpty).join('\n'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall,
            ),
            if (detail.isNotEmpty)
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
