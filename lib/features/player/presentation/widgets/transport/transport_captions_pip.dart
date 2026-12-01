/// The dock's CC button and the picture-in-picture toggle.
///
/// CC cycles the on-video caption mode through one button (original →
/// bilingual → off), matching a classic player's single captions key instead
/// of opening a picker: picking a *track* stays in the Subtitles sheet, which
/// the top bar still owns.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';

/// Mode label shown in the CC tooltip.
String captionOverlayModeLabel(
  AppLocalizations l10n,
  CaptionOverlayMode mode,
) => switch (mode) {
  CaptionOverlayMode.off => l10n.subtitlesCaptionModeOff,
  CaptionOverlayMode.original => l10n.subtitlesCaptionModeOriginal,
  CaptionOverlayMode.translation => l10n.subtitlesCaptionModeTranslation,
  CaptionOverlayMode.both => l10n.subtitlesCaptionModeBoth,
};

/// Single captions button: shows the current on-video caption mode, cycles it
/// on tap, and dims when captions are off.
class DockCaptionsCycleButton extends ConsumerWidget {
  const DockCaptionsCycleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final savedMode = ref.watch(captionOverlaySettingsProvider).valueOrNull;
    final blurred = ref.watch(transcriptBlurModeProvider);
    final mode = blurred
        ? CaptionOverlayMode.off
        : savedMode ?? CaptionOverlayMode.off;
    final next = nextCaptionOverlayMode(mode);
    final on = mode != CaptionOverlayMode.off;
    final tooltip = l10n.playerCaptionsCycleHint(
      captionOverlayModeLabel(l10n, mode),
      captionOverlayModeLabel(l10n, next),
    );

    return Tooltip(
      message: tooltip,
      child: EnjoyPressable(
        key: const ValueKey('dock-captions-cycle'),
        onTap: blurred || savedMode == null
            ? null
            : () => unawaited(
                ref.read(captionOverlaySettingsProvider.notifier).setMode(next),
              ),
        borderRadius: BorderRadius.circular(t.radiusControl),
        washColor: t.sunk,
        selected: on,
        semanticsLabel: tooltip,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: Text(
              'CC',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: on ? t.originalInk : t.ink3,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Toggles the floating picture-in-picture card for the current video.
///
/// Desktop video only: the card hosts the *same* engine surface, so this is a
/// layout switch rather than a second player.
class DockPipButton extends ConsumerWidget {
  const DockPipButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (defaultTargetPlatform != TargetPlatform.windows) {
      return const SizedBox.shrink();
    }
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final active = ref.watch(playerPipActiveProvider);
    final tooltip = active ? l10n.playerPipExit : l10n.playerPipEnter;

    return Tooltip(
      message: tooltip,
      child: EnjoyPressable(
        key: const ValueKey('dock-pip'),
        onTap: () => ref.read(playerPipActiveProvider.notifier).state = !active,
        borderRadius: BorderRadius.circular(t.radiusControl),
        washColor: t.sunk,
        selected: active,
        semanticsLabel: tooltip,
        child: Container(
          width: 40,
          height: 40,
          decoration: ShapeDecoration(
            color: active ? t.originalSoft : Colors.transparent,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(t.radiusControl),
            ),
          ),
          child: CustomPaint(
            painter: _PipGlyph(active ? t.originalInk : t.ink2),
          ),
        ),
      ),
    );
  }
}

class _PipGlyph extends CustomPainter {
  const _PipGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate((size.width - 18) / 2, (size.height - 14) / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 18, 14),
        const Radius.circular(2),
      ),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(9, 6, 6, 5),
        const Radius.circular(1),
      ),
      Paint()..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PipGlyph oldDelegate) => oldDelegate.color != color;
}
