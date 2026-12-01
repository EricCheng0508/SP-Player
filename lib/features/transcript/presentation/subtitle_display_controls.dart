import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// The one translation affordance: a floating glyph pinned to the transcript's
/// bottom-right corner, over the list.
class SubtitleTranslationToggle extends ConsumerWidget {
  const SubtitleTranslationToggle({this.size = 36, super.key});

  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final translated = ref.watch(subtitleTranslationVisibleProvider);
    final label = translated
        ? l10n.playerRailHideTranslation
        : l10n.playerRailShowTranslation;
    return Tooltip(
      message: label,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: t.raised,
          shape: const StadiumBorder(),
          shadows: t.shadowLift,
        ),
        child: EnjoyPressable(
          key: const ValueKey('subtitle-rail-toggle-translation'),
          onTap: () => unawaited(
            ref
                .read(transcriptPanelTranslationProvider.notifier)
                .setVisible(!translated),
          ),
          shape: const StadiumBorder(),
          washColor: t.sunk,
          selected: translated,
          semanticsLabel: label,
          child: SizedBox(
            width: size,
            height: size,
            child: Center(
              child: Text(
                '文',
                style: TextStyle(
                  fontSize: 15,
                  height: 1,
                  fontWeight: FontWeight.w600,
                  color: translated ? t.originalInk : t.ink2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The panel's full-translation action row. It owns no space at all when there
/// is no action to offer, so the list keeps the height the rail header leaves.
class SubtitleDisplayControls extends ConsumerWidget {
  const SubtitleDisplayControls({super.key, this.translationAction});

  final Widget? translationAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = translationAction;
    if (action == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [action],
      ),
    );
  }
}
