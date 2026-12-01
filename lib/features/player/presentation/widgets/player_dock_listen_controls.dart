/// Listen-mode controls row for the Duet player dock (ADR-0093).
library;

import 'package:flutter/material.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_dock_primitives.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_captions_pip.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_volume_button.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Replay/skip/play cluster with speed, volume, and fullscreen on the right;
/// the phone layout drops to replay + center cluster + speed.
class DockListenControls extends StatelessWidget {
  const DockListenControls({
    super.key,
    this.showVideoTools = false,
    this.supportsPip = false,
    required this.mediaId,
    required this.phone,
    required this.recording,
    required this.showLineMeta,
    required this.echoAvailable,
    required this.playing,
    required this.buffering,
    required this.playbackRate,
    required this.onPrev,
    required this.onNext,
    required this.onReplay,
    required this.onTogglePlay,
    required this.onSpeed,
  });

  final String mediaId;
  final bool showVideoTools;
  final bool supportsPip;
  final bool phone;
  final bool recording;
  final bool showLineMeta;
  final bool echoAvailable;
  final bool playing;
  final bool buffering;
  final double playbackRate;
  final Future<void> Function() onPrev;
  final Future<void> Function() onNext;
  final Future<void> Function() onReplay;
  final VoidCallback onTogglePlay;
  final void Function(BuildContext anchor) onSpeed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final speed = DockSpeedButton(rate: playbackRate, onOpen: onSpeed);
    final replay = DockIconButton(
      icon: EnjoyIcons.replay,
      tooltip: l10n.replayLine,
      enabled: !buffering,
      onTap: onReplay,
    );
    return SizedBox(
      height: 52,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 560;
          final roomy = !phone && !narrow;
          final center = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (roomy) replay,
              DockIconButton(
                icon: EnjoyIcons.skipBack,
                tooltip: l10n.previousLine,
                enabled: !buffering,
                onTap: onPrev,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: DockPlayButton(
                  playing: playing,
                  buffering: buffering,
                  phone: phone,
                  onToggle: onTogglePlay,
                ),
              ),
              DockIconButton(
                icon: EnjoyIcons.skipForward,
                tooltip: l10n.nextLine,
                enabled: !buffering,
                onTap: onNext,
              ),
              if (roomy) const DockRepeatButton(),
            ],
          );
          return DockControlsRow(
            center: center,
            left: phone
                ? replay
                : narrow
                ? null
                : DockReadout(
                    mediaId: mediaId,
                    recording: recording,
                    showHint: showLineMeta,
                  ),
            right: phone
                ? speed
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showVideoTools) const DockCaptionsCycleButton(),
                      speed,
                      if (roomy) ...[
                        const SizedBox(width: 4),
                        const TransportVolumeButton(),
                      ],
                      if (supportsPip) const DockPipButton(),
                    ],
                  ),
          );
        },
      ),
    );
  }
}
