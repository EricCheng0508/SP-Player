/// Echo-mode controls row for the Duet player dock (ADR-0093).
library;

import 'package:flutter/material.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_dock_primitives.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_volume_button.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_captions_pip.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Phone row and a desktop layout with the sunk stadium pill grouping
/// play/pause + record.
class DockEchoControls extends StatelessWidget {
  const DockEchoControls({
    super.key,
    this.showVideoTools = false,
    this.supportsPip = false,
    this.compactButtons = false,
    required this.mediaId,
    required this.phone,
    required this.recording,
    required this.showLineMeta,
    required this.playbackRate,
    required this.playing,
    required this.onPrev,
    required this.onNext,
    required this.onReplay,
    required this.onTogglePlay,
    required this.onRecord,
    required this.onSpeed,
  });

  final String mediaId;
  final bool showVideoTools;
  final bool supportsPip;
  final bool compactButtons;
  final bool phone;
  final bool recording;
  final bool showLineMeta;
  final double playbackRate;
  final bool playing;
  final Future<void> Function() onPrev;
  final Future<void> Function() onNext;
  final Future<void> Function() onReplay;
  final VoidCallback onTogglePlay;
  final VoidCallback onRecord;
  final void Function(BuildContext anchor) onSpeed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = EnjoyThemeTokens.of(context);
    final compact = phone || compactButtons;
    final playPause = DockPlayPausePill(
      phone: compact,
      playing: playing,
      onToggle: onTogglePlay,
    );
    final record = DockRecordButton(phone: compact, onToggle: onRecord);
    final skipBack = DockIconButton(
      icon: EnjoyIcons.skipBack,
      tooltip: l10n.previousLine,
      onTap: onPrev,
    );
    final skipForward = DockIconButton(
      icon: EnjoyIcons.skipForward,
      tooltip: l10n.nextLine,
      onTap: onNext,
    );
    final center = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        skipBack,
        Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 8),
          child: Container(
            padding: const EdgeInsets.all(5),
            decoration: ShapeDecoration(
              color: t.sunk,
              shape: const StadiumBorder(),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [playPause, const SizedBox(width: 6), record],
            ),
          ),
        ),
        skipForward,
      ],
    );
    final right = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DockSpeedButton(rate: playbackRate, onOpen: onSpeed),
        if (!compact) ...[
          const SizedBox(width: 6),
          const TransportVolumeButton(),
        ],
        if (showVideoTools) const DockCaptionsCycleButton(),
        if (supportsPip) const DockPipButton(),
      ],
    );

    if (phone) {
      return DockControlsRow(
        left: DockIconButton(
          icon: EnjoyIcons.replay,
          tooltip: l10n.replayLine,
          onTap: onReplay,
        ),
        center: center,
        right: DockSpeedButton(rate: playbackRate, onOpen: onSpeed),
      );
    }

    return SizedBox(
      height: 64,
      child: LayoutBuilder(
        builder: (context, constraints) => DockControlsRow(
          center: center,
          left: compact || constraints.maxWidth < 560
              ? null
              : DockReadout(
                  mediaId: mediaId,
                  recording: recording,
                  showHint: showLineMeta,
                ),
          right: right,
        ),
      ),
    );
  }
}
