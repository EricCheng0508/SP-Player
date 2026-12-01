/// Compact single-row transport bar for OS fullscreen — the standard
/// "controls pinned to the bottom edge" every desktop player ships.
///
/// Deliberately minimal (play, progress ruler, CC, rate, volume, fullscreen
/// exit): the learning-focused rows live in the windowed [PlayerDock].
///
/// The bar floats over the video, so anything the stage draws at its bottom
/// edge — the on-video captions above all — must stay clear of it. The height
/// below is the single source for that clearance
/// ([fullscreenDockCaptionInset] feeds `playerCaptionBottomInsetProvider`,
/// which `VideoCaptionFrame` applies to the shared caption overlay path).
library;

import 'dart:async';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_preferences_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/sentence_ruler.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_captions_pip.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_play_ring_button.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_playback_rate_sheet.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_volume_button.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';

/// Rendered height of the floating fullscreen transport row.
const double kFullscreenTransportBarHeight = 52;

/// Clearance kept between the dock's top edge and the lowest caption line.
const double kFullscreenDockCaptionGap = 12;

/// Bottom inset (logical px, screen space) the floating fullscreen dock
/// covers while it is on screen, caption gap included.
///
/// `0` whenever the dock is hidden (idle auto-hide) so the captions drop back
/// to the picture's bottom edge instead of floating in mid-frame.
double fullscreenDockCaptionInset({required bool dockVisible}) =>
    dockVisible ? kFullscreenTransportBarHeight + kFullscreenDockCaptionGap : 0;

class FullscreenTransportBar extends ConsumerWidget {
  const FullscreenTransportBar({required this.chrome, super.key});

  final PlaybackChrome chrome;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playerIsPlayingProvider);
    final buffering = ref.watch(playerIsBufferingProvider);
    final playbackRate = ref.watch(
      playerPreferencesCtrlProvider.select((p) => p.playbackRate),
    );

    final rateLabel =
        '${playbackRate == playbackRate.roundToDouble() ? playbackRate.toStringAsFixed(1) : playbackRate.toString()}倍';

    // Material ancestor: this bar mounts directly in the shell Stack with no
    // Scaffold above it — without a Material (which provides the ambient
    // DefaultTextStyle) every Text here renders Flutter's yellow
    // double-underline "missing default style" debug decoration.
    return Material(
      type: MaterialType.transparency,
      child: Container(
        height: kFullscreenTransportBarHeight,
        color: Colors.black.withValues(alpha: 0.55),
        padding: const EdgeInsets.fromLTRB(14, 4, 10, 6),
        child: Row(
          children: [
            TransportPlayRingButton(
              playing: playing,
              buffering: buffering,
              tooltip: playing ? '暂停' : '播放',
              onPressed: () =>
                  ref.read(playerControllerProvider.notifier).togglePlay(),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: SentenceRuler(chrome: chrome, bright: true),
              ),
            ),
            const FullscreenCaptionsCycleButton(),
            _RateChip(label: rateLabel, rate: playbackRate),
            const TransportVolumeButton(),
            IconButton(
              tooltip: '退出全屏',
              icon: const Icon(EnjoyIcons.fullscreenExit, size: 20),
              color: Colors.white,
              onPressed: () =>
                  ref.read(windowFullscreenProvider.notifier).toggle(),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fullscreen twin of the dock's CC button: one key cycles the on-video
/// caption mode (off → original → bilingual → off) instead of opening a
/// picker. Track selection stays in the Subtitles sheet on the top bar.
///
/// Dictate (transcript blur) suppresses captions without touching the saved
/// mode, so the button dims and stops cycling exactly like the dock's.
class FullscreenCaptionsCycleButton extends ConsumerWidget {
  const FullscreenCaptionsCycleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final savedMode = ref.watch(captionOverlaySettingsProvider).valueOrNull;
    final blurred = ref.watch(transcriptBlurModeProvider);
    final mode = blurred
        ? CaptionOverlayMode.off
        : savedMode ?? CaptionOverlayMode.off;
    final next = nextCaptionOverlayMode(mode);
    final on = mode != CaptionOverlayMode.off;
    final l10n = AppLocalizations.of(context)!;
    final tooltip = l10n.playerCaptionsCycleHint(
      captionOverlayModeLabel(l10n, mode),
      captionOverlayModeLabel(l10n, next),
    );

    return Tooltip(
      message: tooltip,
      child: EnjoyPressable(
        key: const ValueKey('fullscreen-captions-cycle'),
        onTap: blurred || savedMode == null
            ? null
            : () => unawaited(
                ref.read(captionOverlaySettingsProvider.notifier).setMode(next),
              ),
        borderRadius: BorderRadius.circular(8),
        washColor: Colors.white,
        selected: on,
        semanticsLabel: tooltip,
        child: SizedBox(
          width: 34,
          height: 30,
          child: Center(
            child: Text(
              'CC',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: on ? Colors.white : Colors.white38,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Text chip opening the playback-rate sheet, mirroring the dock's speed
/// control in a fullscreen-friendly size.
class _RateChip extends ConsumerWidget {
  const _RateChip({required this.label, required this.rate});

  final String label;
  final double rate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    bool rateEquals(double a, double b) => (a - b).abs() < 0.01;
    return Tooltip(
      message: '倍速',
      child: RateMenuHoverRegion(
        child: EnjoyPressable(
          borderRadius: BorderRadius.circular(8),
          onTap: () => showPlaybackRatePicker(
            context: context,
            ref: ref,
            anchor: context,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: rateEquals(rate, 1.0) ? Colors.white70 : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Screen-space bottom clearance (logical px) the floating fullscreen dock
/// occupies over the picture, caption gap included.
///
/// Owned by `RootShell` — it is the only place that knows whether the dock is
/// on screen (it auto-hides on idle) — and read by `VideoCaptionFrame`, the one
/// caption layer every video layout mounts. `0` outside fullscreen and while
/// the dock is hidden, so captions never float in mid-frame.
final playerCaptionBottomInsetProvider = StateProvider<double>((ref) => 0);
