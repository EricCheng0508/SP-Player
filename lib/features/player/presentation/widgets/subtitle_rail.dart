library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/window/desktop_window.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sheet.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_panel.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/player/presentation/player_page_split.dart';
import 'player_more_menu.dart';
import 'player_window_chrome.dart';

/// The right-hand column: a header with the track / more / fullscreen actions
/// over the transcript list. The list owns the rest of the column edge to edge
/// and floats its own translation glyph, so no footer band is reserved.
class SubtitleRail extends ConsumerStatefulWidget {
  const SubtitleRail({required this.mediaId, super.key});

  final String mediaId;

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
    return ColoredBox(
      color: t.ground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _RailHeader(
            mediaId: widget.mediaId,
            pickerOpen: _pickerOpen,
            onSubtitles: () => unawaited(_openSubtitles()),
          ),
          Expanded(child: TranscriptPanel(mediaId: widget.mediaId)),
        ],
      ),
    );
  }
}

/// Header: an empty draggable band on the left, the rail actions on the right.
class _RailHeader extends ConsumerWidget {
  const _RailHeader({
    required this.mediaId,
    required this.pickerOpen,
    required this.onSubtitles,
  });

  final String mediaId;

  final bool pickerOpen;
  final VoidCallback onSubtitles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final fullscreen = ref.watch(windowFullscreenProvider);

    return Container(
      height: kPlayerPageHeaderHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.line)),
      ),
      child: PlayerWindowDragRegion(
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 8),
          child: Row(
            children: [
              const Spacer(),
              _RailIcon(
                key: const ValueKey('subtitle-rail-subtitles'),
                icon: EnjoyIcons.tune,
                tooltip: l10n.subtitlesPanelTitle,
                busy: pickerOpen,
                onTap: pickerOpen ? null : onSubtitles,
              ),
              _RailIcon(
                key: const ValueKey('subtitle-rail-more'),
                icon: EnjoyIcons.more,
                tooltip: l10n.playerMore,
                // The rail already owns the dedicated subtitles button on
                // its left, so ⋯ keeps only the media / shortcuts actions.
                onTap: () => openPlayerMoreMenu(
                  context,
                  mediaId,
                  showSubtitleEntry: false,
                ),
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
              if (PlayerWindowChrome.of(context)) const PlayerWindowButtons(),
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
