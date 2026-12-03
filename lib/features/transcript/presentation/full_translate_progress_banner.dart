import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_display_controls.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class FullTranslateProgressBanner extends ConsumerWidget {
  const FullTranslateProgressBanner({required this.mediaId, super.key});

  final String mediaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = fullTranslateCtrlProvider(mediaId);
    final state = ref.watch(provider);
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final running = state.phase == FullTranslatePhase.running;
    final count = state.translatedCount;
    final total = state.totalCount;
    final complete =
        state.phase == FullTranslatePhase.done && total > 0 && count >= total;
    final message = switch (state.blockReason) {
      FullTranslateBlockReason.noLlm => l10n.fullTranslateBannerErrorConfig,
      // Local TranslateGemma profile is set but the offline components are not
      // installed: a different fix from the cloud-config message above. Both
      // strings already exist, so no new ARB key is needed.
      FullTranslateBlockReason.localComponentsMissing =>
        '${l10n.settingsSectionLocalComponents} · '
            '${l10n.localComponentMissing}',
      FullTranslateBlockReason.partialFailure =>
        l10n.fullTranslateBannerPausedFailure(state.failedCount),
      FullTranslateBlockReason.noTranslatableSource ||
      FullTranslateBlockReason.trackFailed =>
        l10n.fullTranslateBannerErrorGeneric,
      _ => null,
    };
    final progress = !running || count == 0 || total == 0
        ? null
        : (count / total).clamp(0.0, 1.0);
    final actionLabel = running
        ? l10n.pause
        : state.phase == FullTranslatePhase.paused || (count > 0 && !complete)
        ? l10n.fullTranslateBannerContinue
        : l10n.fullTranslateBannerCta;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SubtitleDisplayControls(
          translationAction: complete
              ? null
              : TextButton.icon(
                  key: const ValueKey('subtitle-translate-action'),
                  icon: Icon(
                    running ? EnjoyIcons.pause : EnjoyIcons.translate,
                    size: 16,
                  ),
                  label: Text(actionLabel),
                  onPressed: () {
                    final ctrl = ref.read(provider.notifier);
                    if (running) {
                      ctrl.cancel();
                    } else {
                      if (!ref.read(subtitleTranslationVisibleProvider)) {
                        unawaited(
                          ref
                              .read(transcriptPanelTranslationProvider.notifier)
                              .setVisible(true),
                        );
                      }
                      unawaited(ctrl.translateAll());
                    }
                  },
                ),
        ),
        if (running || message != null || count > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (running)
                  LinearProgressIndicator(
                    value: progress,
                    minHeight: 2,
                    semanticsLabel: l10n.fullTranslateBannerRunningTitle(
                      count,
                      total,
                    ),
                  ),
                if (running || count > 0)
                  Padding(
                    padding: EdgeInsets.only(top: running ? 4 : 0),
                    child: Text(
                      running
                          ? (total == 0
                                ? l10n.loading
                                : l10n.fullTranslateBannerRunningTitle(
                                    count,
                                    total,
                                  ))
                          : complete
                          ? l10n.fullTranslateBannerDoneProgress(count, total)
                          : l10n.fullTranslateBannerCachedProgress(
                              count,
                              total,
                            ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: complete ? theme.colorScheme.onSurface : null,
                      ),
                    ),
                  ),
                if (message != null)
                  Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
