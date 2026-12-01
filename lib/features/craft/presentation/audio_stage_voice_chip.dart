import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_card.dart';
import 'package:enjoy_player/features/craft/application/craft_voice_provider.dart';
import 'package:enjoy_player/features/craft/domain/craft_voice.dart';
import 'package:enjoy_player/features/craft/presentation/voice_picker.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Maps a voice id to its display label, falling back to the id itself.
///
/// Covers both catalogs (Azure Neural and OpenAI speech) so a saved item from
/// either engine still renders its voice name.
String? voiceDisplayLabel(String? voiceId) => craftVoiceLabelFor(voiceId);

class AudioStageVoiceChip extends ConsumerWidget {
  const AudioStageVoiceChip({
    super.key,
    required this.expanded,
    required this.synthLanguage,
    required this.selectedVoice,
    required this.voiceLabel,
    required this.theme,
    required this.onToggle,
    required this.onVoiceChanged,
  });

  final bool expanded;
  final String synthLanguage;
  final String? selectedVoice;
  final String? voiceLabel;
  final ThemeData theme;
  final VoidCallback onToggle;
  final void Function(String) onVoiceChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final t = EnjoyThemeTokens.of(context);
    final scheme = theme.colorScheme;
    final catalog = ref.watch(craftVoiceCatalogProvider);
    // The local SAPI engine picks its own system voice, so there is nothing to
    // expand into — the row stays a plain, truthful status line.
    final selectable = catalog.supportsVoiceSelection;
    final label = catalog.supportsVoiceSelection
        ? (voiceLabel ??
              catalog.labelFor(selectedVoice) ??
              l10n.craftVoiceLabel)
        : l10n.settingsAiEngineLocal;

    final row = Padding(
      padding: EdgeInsets.symmetric(vertical: t.space8, horizontal: t.space12),
      child: Row(
        children: [
          Icon(EnjoyIcons.speak, size: 18, color: t.brandInk),
          SizedBox(width: t.space8),
          Text(
            l10n.craftVoiceLabel,
            style: theme.textTheme.labelLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(width: t.space8),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
                fontWeight: FontWeight.w500,
              ),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
          ),
          if (selectable) ...[
            SizedBox(width: t.space4),
            Icon(
              expanded ? EnjoyIcons.chevronUp : EnjoyIcons.chevronDown,
              size: 18,
              color: t.ink3,
            ),
          ],
        ],
      ),
    );

    return EnjoyCard(
      elevated: false,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (selectable)
            EnjoyPressable(
              onTap: onToggle,
              borderRadius: BorderRadius.circular(t.radiusMd),
              pressedScale: 0.995,
              child: row,
            )
          else
            row,
          if (selectable && expanded)
            Padding(
              padding: EdgeInsets.fromLTRB(t.space12, 0, t.space12, t.space12),
              child: VoicePicker(
                language: synthLanguage,
                selectedVoice: selectedVoice,
                onChanged: onVoiceChanged,
              ),
            ),
        ],
      ),
    );
  }
}
