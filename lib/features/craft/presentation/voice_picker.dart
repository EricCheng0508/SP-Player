/// Voice picker for the synthesize surfaces — shows only the voices the TTS
/// engine that will actually run synthesis accepts.
///
/// The Azure Neural catalog used to be offered unconditionally, which made the
/// control a lie on two of the three engines: the zero-config local Windows
/// SAPI path ignores `voice` (it picks an installed system voice by language)
/// and an OpenAI-compatible `/audio/speech` endpoint rejects Azure ids. This
/// widget renders, per `craftVoiceCatalogProvider`:
///
/// - local system engine → a truthful, non-interactive default state (the
///   engine picks the system voice), no dropdown;
/// - Azure Speech → the Azure Neural voices for the language;
/// - OpenAI-compatible speech → the OpenAI speech voice names.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/craft/application/craft_voice_provider.dart';
import 'package:enjoy_player/features/craft/domain/craft_voice.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class VoicePicker extends ConsumerWidget {
  const VoicePicker({
    super.key,
    required this.language,
    required this.selectedVoice,
    required this.onChanged,
  });

  final String language;
  final String? selectedVoice;
  final void Function(String) onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final t = EnjoyThemeTokens.of(context);
    final catalog = ref.watch(craftVoiceCatalogProvider);
    final voices = catalog.optionsFor(language);
    final effectiveVoice = catalog.isSelectable(selectedVoice, language)
        ? selectedVoice
        : null;

    return Row(
      children: [
        Icon(EnjoyIcons.speak, size: 18, color: t.brandInk),
        SizedBox(width: t.space8),
        Text(
          l10n.craftVoiceLabel,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(width: t.space12),
        Expanded(
          child: switch (catalog.engine) {
            // The engine ignores any id we send, so there is nothing to choose.
            CraftTtsEngine.localSystem => Text(
              l10n.settingsAiEngineLocal,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w500,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            _ when voices.isEmpty => Text(
              l10n.craftNoVoicesForLanguage,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
            _ => DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: effectiveVoice,
                hint: Text(
                  catalog.labelFor(catalog.defaultVoiceFor(language)) ??
                      l10n.craftVoiceLabel,
                  overflow: TextOverflow.ellipsis,
                ),
                isExpanded: true,
                borderRadius: BorderRadius.circular(t.radiusMd),
                items: voices.map((v) {
                  return DropdownMenuItem(
                    value: v.id,
                    child: Text(v.label, overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: (v) {
                  if (v != null) onChanged(v);
                },
              ),
            ),
          },
        ),
      ],
    );
  }
}
