/// The player's subtitle rail — the right-hand column of the play page.
///
/// The play page is two independent columns: the left one owns the title bar,
/// the video and the transport dock; this one owns its own header (the
/// "Subtitles" title plus track / collapse / fullscreen actions), the
/// original-vs-bilingual switch, the scrolling transcript, and a footer with
/// the language direction and the show/hide-translation toggle.
///
/// Being a real column rather than a panel under the left column's chrome is
/// what lets the transcript run from the very top of the window to the very
/// bottom with the transport bar never cutting across it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/presentation/language_labels.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/core/window/desktop_window.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sheet.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_panel.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Height of the rail's own header — matches the left column's title bar so
/// the two columns read as one horizontal band.
const double kSubtitleRailHeaderHeight = 44;

/// Height of the rail's footer.
const double kSubtitleRailFooterHeight = 44;

/// Share of the page the rail takes before the user drags it.
const double kSubtitleRailDefaultShare = 0.28;

/// Resolved rail width for a page of [totalWidth] px.
///
/// Reuses the video-column tokens so the rail opens at the same width the
/// side-by-side split always used, and clamps to half the page.
double subtitleRailWidthFor(
  BuildContext context,
  double totalWidth,
  double? widthPx,
) {
  final t = EnjoyThemeTokens.of(context);
  final maxW = totalWidth * 0.5;
  final minW = t.videoColumnMin < maxW ? t.videoColumnMin : maxW;
  final defaultW = (totalWidth * kSubtitleRailDefaultShare).clamp(
    t.videoColumnMin,
    t.videoColumnMax,
  );
  return (widthPx ?? defaultW).clamp(minW, maxW);
}

/// The right column: its own header, caption switch, list and footer.
class SubtitleRail extends ConsumerStatefulWidget {
  const SubtitleRail({
    required this.mediaId,
    required this.onToggleRail,
    super.key,
  });

  final String mediaId;

  /// Hides the rail, handing the whole page back to the video.
  final VoidCallback onToggleRail;

  @override
  ConsumerState<SubtitleRail> createState() => _SubtitleRailState();
}

class _SubtitleRailState extends ConsumerState<SubtitleRail> {
  bool _pickerOpen = false;

  Future<void> _openSubtitles() async {
    if (_pickerOpen) return;
    setState(() => _pickerOpen = true);
    try {
      await showSubtitleTrackPicker(context, ref, widget.mediaId);
    } finally {
      if (mounted) setState(() => _pickerOpen = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final translated = ref.watch(subtitleTranslationVisibleProvider);

    return ColoredBox(
      color: t.paper,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _RailHeader(
            pickerOpen: _pickerOpen,
            onSubtitles: () => unawaited(_openSubtitles()),
            onToggleRail: widget.onToggleRail,
          ),
          const SubtitleRailCaptionSwitch(),
          Expanded(child: TranscriptPanel(mediaId: widget.mediaId)),
          const _RailFooter(),
        ],
      ),
    );
  }
}

/// Header: `Subtitles` on the left, actions on the right.
class _RailHeader extends ConsumerWidget {
  const _RailHeader({
    required this.pickerOpen,
    required this.onSubtitles,
    required this.onToggleRail,
  });

  final bool pickerOpen;
  final VoidCallback onSubtitles;
  final VoidCallback onToggleRail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tt = Theme.of(context).textTheme;
    final fullscreen = ref.watch(windowFullscreenProvider);

    return Container(
      height: kSubtitleRailHeaderHeight,
      padding: const EdgeInsets.only(left: 16, right: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          Text(
            l10n.subtitlesSectionSubtitles,
            style: tt.labelLarge?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: t.ink,
            ),
          ),
          const Spacer(),
          _RailIcon(
            key: const ValueKey('subtitle-rail-subtitles'),
            icon: EnjoyIcons.tune,
            tooltip: l10n.subtitlesPanelTitle,
            busy: pickerOpen,
            onTap: pickerOpen ? null : onSubtitles,
          ),
          _RailIcon(
            key: const ValueKey('subtitle-rail-hide'),
            icon: EnjoyIcons.sidebar,
            tooltip: l10n.playerRailHide,
            onTap: onToggleRail,
          ),
          if (isDesktop)
            _RailIcon(
              key: const ValueKey('subtitle-rail-fullscreen'),
              icon: fullscreen
                  ? EnjoyIcons.fullscreenExit
                  : EnjoyIcons.fullscreen,
              tooltip: fullscreen
                  ? l10n.transportExitFullscreen
                  : l10n.transportFullscreen,
              onTap: () => unawaited(
                ref.read(windowFullscreenProvider.notifier).toggle(),
              ),
            ),
        ],
      ),
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.busy = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    if (busy) {
      return const SizedBox(
        width: 34,
        height: 34,
        child: Center(
          child: SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
        ),
      );
    }
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 18),
      color: t.ink2,
      style: IconButton.styleFrom(
        fixedSize: const Size(34, 34),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(t.radiusControl),
        ),
      ),
      onPressed: onTap,
    );
  }
}

/// Footer: `English → 简体中文` on the left, show/hide translation on the right.
class _RailFooter extends ConsumerWidget {
  const _RailFooter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tt = Theme.of(context).textTheme;
    final chrome = ref.watch(playerControllerProvider.select(playbackChromeOf));
    final translated = ref.watch(subtitleTranslationVisibleProvider);

    final source = languageEndonymLabel(chrome?.language);
    final native = languageEndonymLabel(
      ref.read(appPreferencesCtrlProvider).valueOrNull?.effectiveNativeLanguage,
    );
    final direction = source == null || native == null || source == native
        ? (source ?? native ?? '')
        : '$source → $native';

    final label = translated
        ? l10n.playerRailHideTranslation
        : l10n.playerRailShowTranslation;

    return Container(
      height: kSubtitleRailFooterHeight,
      padding: const EdgeInsets.only(left: 16, right: 8),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              direction,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.bodySmall?.copyWith(fontSize: 12.5, color: t.ink3),
            ),
          ),
          Tooltip(
            message: label,
            child: EnjoyPressable(
              key: const ValueKey('subtitle-rail-toggle-translation'),
              onTap: () => unawaited(
                ref
                    .read(transcriptPanelTranslationProvider.notifier)
                    .setVisible(!translated),
              ),
              borderRadius: BorderRadius.circular(t.radiusControl),
              washColor: t.sunk,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(EnjoyIcons.translate, size: 15, color: t.ink2),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: tt.labelMedium?.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: t.ink2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The rail's 原文 / 双语 switch: two equal halves across the full rail
/// width, matching the play page design.
class SubtitleRailCaptionSwitch extends ConsumerWidget {
  const SubtitleRailCaptionSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final translated = ref.watch(subtitleTranslationVisibleProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      child: EnjoySegmentedControl<bool>(
        segments: [
          EnjoySegment<bool>(
            value: false,
            label: l10n.subtitlesCaptionModeOriginal,
          ),
          EnjoySegment<bool>(value: true, label: l10n.subtitlesCaptionModeBoth),
        ],
        value: translated,
        compact: true,
        expand: true,
        onChanged: (v) => unawaited(
          ref.read(transcriptPanelTranslationProvider.notifier).setVisible(v),
        ),
      ),
    );
  }
}
