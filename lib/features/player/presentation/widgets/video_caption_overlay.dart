/// Transparent subtitle line rendered over the bottom of the video area.
///
/// Mirrors classic player captions: white text with a dark outline, no
/// background box. Display mode (off / original / translation / both) comes
/// from [captionOverlaySettingsProvider]; the active line follows the same
/// playback highlight the transcript side panel uses, so auto-translate
/// merged secondary lines show up here too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/typography.dart';
import 'package:enjoy_player/data/subtitle/subtitle_text_content.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/application/transcript_line_alignment.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_playback_highlight_provider.dart';

class VideoCaptionOverlay extends ConsumerWidget {
  const VideoCaptionOverlay({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final storedMode =
        ref.watch(captionOverlaySettingsProvider).valueOrNull ??
        CaptionOverlayMode.off;
    final translationOverride = ref.watch(subtitleTranslationOverrideProvider);
    final mode = resolvedSubtitleOverlayMode(storedMode, translationOverride);
    if (mode == CaptionOverlayMode.off) return const SizedBox.shrink();
    if (ref.watch(transcriptBlurModeProvider)) return const SizedBox.shrink();

    final chrome = ref.watch(playerControllerProvider.select(playbackChromeOf));
    final mediaId = chrome?.mediaId;
    if (mediaId == null || mediaId.isEmpty) return const SizedBox.shrink();

    final cue = ref.watch(
      transcriptPlaybackHighlightProvider(
        mediaId,
      ).select((h) => h.visibleCueIndex),
    );

    final lines =
        ref.watch(transcriptLinesForMediaProvider(mediaId)).value ?? const [];
    final secondary =
        ref.watch(secondaryTranscriptLinesForMediaProvider(mediaId)).value ??
        const [];
    final primaryLine = cue >= 0 && cue < lines.length ? lines[cue] : null;
    final contentParts = SubtitleTextContent.parse(primaryLine?.text ?? '');
    final secondaryLine = primaryLine == null
        ? null
        : transcriptMatchSecondary(primaryLine, secondary);
    final translationText = SubtitleTextContent.parse(
      secondaryLine?.text ?? contentParts.translation ?? '',
    ).plainOriginal;
    final originalText = contentParts.plainOriginal;
    final hasTranslation = translationText.isNotEmpty;

    final showOriginal =
        mode == CaptionOverlayMode.original || mode == CaptionOverlayMode.both;
    final showTranslation =
        mode == CaptionOverlayMode.translation ||
        mode == CaptionOverlayMode.both;

    final hasContent = cue >= 0 && (originalText.isNotEmpty || hasTranslation);

    Widget captionText(String text, double size, Color color) =>
        VideoCaptionText(text: text, fontSize: size, color: color);

    final content = hasContent
        ? KeyedSubtree(
            key: ValueKey('caption-$cue'),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 14),
                child: IgnorePointer(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showOriginal && originalText.isNotEmpty)
                        captionText(originalText, 30, Colors.white),
                      if (showTranslation && hasTranslation) ...[
                        if (showOriginal && originalText.isNotEmpty)
                          const SizedBox(height: 6),
                        captionText(
                          translationText,
                          23,
                          Colors.white.withValues(alpha: 0.94),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          )
        : const SizedBox.shrink(key: ValueKey('caption-hidden'));

    return content;
  }
}

class VideoCaptionText extends StatelessWidget {
  const VideoCaptionText({
    super.key,
    required this.text,
    required this.fontSize,
    required this.color,
  });

  final String text;
  final double fontSize;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      inherit: false,
      fontFamily: kSubtitleSansFamily,
      fontSize: fontSize,
      height: 1.3,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.5,
      decoration: TextDecoration.none,
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(
          child: Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: base.copyWith(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 4.4
                ..strokeJoin = StrokeJoin.round
                ..color = Colors.black,
              shadows: [
                Shadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  offset: const Offset(0, 1.5),
                  blurRadius: 3,
                ),
              ],
            ),
          ),
        ),
        Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: base.copyWith(color: color),
        ),
      ],
    );
  }
}
