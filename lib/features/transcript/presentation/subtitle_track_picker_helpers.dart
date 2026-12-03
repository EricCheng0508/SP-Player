/// Pure helpers, theme shims, and constants shared across the subtitle track
/// picker modules. No widgets, no state.
library;

import 'package:flutter/material.dart';

import 'package:enjoy_player/core/format/cached_date_format.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_track.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Which collapsible section of the picker is being built.
enum PickerSection { primary, secondary }

/// Max height for an expanded track list before it scrolls internally.
const double kExpandedTrackListMaxHeight = 280;

/// Horizontal inset aligned with section headers and list rows.
double sheetHorizontalPadding(EnjoyThemeTokens t) => t.space16 + t.space4;

/// Inner padding for track options inside a collapsible card.
///
/// Tiles carry their own horizontal padding; this only adds the small vertical
/// breathing room between stacked rows.
EdgeInsetsDirectional trackOptionPadding(EnjoyThemeTokens t) =>
    const EdgeInsetsDirectional.fromSTEB(0, 2, 0, 2);

ThemeData trackPickerRadioTheme(BuildContext context) {
  final cs = Theme.of(context).colorScheme;
  return Theme.of(context).copyWith(
    splashColor: cs.primary.withValues(alpha: 0.08),
    highlightColor: Colors.transparent,
    hoverColor: cs.onSurface.withValues(alpha: 0.04),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return cs.primary;
        return cs.onSurfaceVariant.withValues(alpha: 0.55);
      }),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    listTileTheme: ListTileThemeData(
      tileColor: Colors.transparent,
      selectedTileColor: Colors.transparent,
      iconColor: cs.onSurfaceVariant,
      contentPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: VisualDensity.compact,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          EnjoyThemeTokens.of(context).radiusSm,
        ),
      ),
    ),
  );
}

/// Whether [track] is the auto-translate row derived from another transcript.
///
/// Those rows are translation targets, never selectable source subtitles, so
/// the primary list filters them out and the translation list surfaces them as
/// the auto-translate option instead.
bool isAutoTranslateTrack(TranscriptTrack track) =>
    track.source == 'ai' && track.referenceId != null;

/// Placeholder names the repository writes for generated rows, i.e. not a name
/// the user chose.
bool _isPlaceholderLabel(String label) =>
    label.startsWith('Generated (') || label.startsWith('Auto translate (');

/// Display name for [track].
///
/// A name the user chose wins. Generated rows carry placeholder labels
/// (`Generated (en)`, `Auto translate (zh-CN)`) that repeat the language chip,
/// so they fall back to a neutral localized label instead.
String trackLabel(AppLocalizations l10n, TranscriptTrack track) {
  if (track.label.isNotEmpty && !_isPlaceholderLabel(track.label)) {
    return track.label;
  }
  if (track.source == 'ai') {
    return track.referenceId == null
        ? l10n.subtitlesGeneratedTrack
        : l10n.subtitlesAutoTranslate;
  }
  return track.label.isNotEmpty ? track.label : track.language;
}

/// Localized `created` timestamp shown on the right of a track row.
String trackCreatedAtLabel(BuildContext context, DateTime at) {
  final locale = Localizations.localeOf(context).toLanguageTag();
  return cachedDateFormat('MM-dd HH:mm', locale).format(at.toLocal());
}

TranscriptTrack? findTrack(List<TranscriptTrack> tracks, String? id) {
  if (id == null) return null;
  for (final track in tracks) {
    if (track.id == id) return track;
  }
  return null;
}

String providerLabel(AppLocalizations l10n, String source) {
  switch (source) {
    case 'official':
      return l10n.subtitlesProviderOfficial;
    case 'auto':
      return l10n.subtitlesProviderAuto;
    case 'ai':
      return l10n.subtitlesGeneratedTrack;
    case 'user':
      return l10n.subtitlesImportedTrack;
    default:
      return source.toUpperCase();
  }
}

({Color bg, Color fg}) providerBadgeColors(ColorScheme cs, String source) =>
    (bg: cs.surfaceContainerHighest, fg: cs.onSurfaceVariant);
