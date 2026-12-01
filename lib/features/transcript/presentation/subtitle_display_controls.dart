import 'dart:async';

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
  const SubtitleDisplayControls({super.key, this.translationAction});

  final Widget? translationAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // 面板自己的 原文/双语 开关:只控制转录列表,不影响视频覆盖字幕
    // (覆盖字幕在显示设置里独立开关,含关闭)。
    final translated = ref.watch(subtitleTranslationVisibleProvider);
    final blurred = ref.watch(transcriptBlurModeProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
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
              onChanged: (v) => unawaited(
                ref
                    .read(transcriptPanelTranslationProvider.notifier)
                    .setVisible(v),
              ),
            ),
          ),
          if (translationAction case final action?) action,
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
