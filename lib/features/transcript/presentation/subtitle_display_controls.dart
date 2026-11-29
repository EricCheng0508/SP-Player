import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_button.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/features/transcript/application/dictate_hint_visibility.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class SubtitleDisplayControls extends ConsumerWidget {
  const SubtitleDisplayControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final translated = ref.watch(subtitleTranslationVisibleProvider);
    final blurred = ref.watch(transcriptBlurModeProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Row(
        children: [
          SizedBox(
            width: 168,
            child: EnjoySegmentedControl<bool>(
              segments: [
                EnjoySegment<bool>(
                  value: false,
                  label: l10n.subtitlesCaptionModeOriginal,
                ),
                EnjoySegment<bool>(
                  value: true,
                  label: l10n.subtitlesCaptionModeBoth,
                ),
              ],
              value: translated,
              compact: true,
              onChanged: ref
                  .read(subtitleTranslationOverrideProvider.notifier)
                  .setVisible,
            ),
          ),
          const Spacer(),
          if (blurred)
            EnjoyIconButton(
              icon: EnjoyIcons.info,
              tooltip: l10n.playerDictationShowHint,
              onPressed: ref.read(dictateHintVisibleProvider.notifier).restore,
            ),
        ],
      ),
    );
  }
}
