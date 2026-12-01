/// The player's subtitle rail — the right-hand column of the play page.
///
/// The play page is two independent columns: the left one owns the title bar,
/// the video and the transport dock; this one owns its own header (subtitles,
/// more, rail toggle, fullscreen), its caption-mode switch, the scrolling
/// transcript and a footer with rate / CC / volume / picture-in-picture.
///
/// Being a real column rather than a panel under the left column's chrome is
/// what lets the transcript run from the very top of the window to the very
/// bottom with the transport bar never cutting across it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/core/window/desktop_window.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';
import 'package:enjoy_player/features/player/application/player_preferences_provider.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_dock_primitives.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_captions_pip.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_playback_rate_sheet.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_volume_button.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sheet.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_panel.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Height of the rail's own header — matches the left column's title bar so
/// the two columns read as one horizontal band.
const double kSubtitleRailHeaderHeight = 44;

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
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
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
            ),
          ),
          Expanded(child: TranscriptPanel(mediaId: widget.mediaId)),
          const _RailFooter(),
        ],
      ),
    );
  }
}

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
    final fullscreen = ref.watch(windowFullscreenProvider);

    return Container(
      height: kSubtitleRailHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          const Spacer(),
          _RailChip(
            key: const ValueKey('subtitle-rail-subtitles'),
            icon: EnjoyIcons.subtitles,
            label: l10n.subtitles,
            busy: pickerOpen,
            onTap: pickerOpen ? null : onSubtitles,
          ),
          const SizedBox(width: 4),
          _RailIcon(
            key: const ValueKey('subtitle-rail-hide'),
            icon: EnjoyIcons.sidebar,
            tooltip: l10n.playerRailHide,
            onTap: onToggleRail,
          ),
          if (isDesktop) ...[
            const SizedBox(width: 4),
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
        ],
      ),
    );
  }
}

class _RailChip extends StatelessWidget {
  const _RailChip({
    required this.icon,
    required this.label,
    required this.busy,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return Tooltip(
      message: label,
      child: EnjoyPressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(t.radiusControl),
        washColor: t.sunk,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(
            shape: StadiumBorder(side: BorderSide(color: t.line)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: t.ink3,
                  ),
                )
              else
                Icon(icon, size: 16, color: t.ink2),
              const SizedBox(width: 6),
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: t.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 18),
      color: t.ink2,
      style: IconButton.styleFrom(
        fixedSize: const Size(32, 32),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(t.radiusControl),
        ),
      ),
      onPressed: onTap,
    );
  }
}

/// Rail footer: playback rate, CC, volume and picture-in-picture — the
/// controls that belong to the reading pane rather than to the video.
class _RailFooter extends ConsumerWidget {
  const _RailFooter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final rate = ref.watch(
      playerPreferencesCtrlProvider.select((p) => p.playbackRate),
    );
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          const Spacer(),
          DockSpeedButton(
            rate: rate,
            onOpen: (anchor) => unawaited(
              showPlaybackRatePicker(
                context: context,
                ref: ref,
                anchor: anchor,
              ),
            ),
          ),
          const DockCaptionsCycleButton(),
          const TransportVolumeButton(),
          const DockPipButton(),
        ],
      ),
    );
  }
}
