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
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/typography.dart';
import 'package:enjoy_player/data/subtitle/subtitle_text_content.dart';
import 'package:enjoy_player/features/settings/application/transcript_typeface_settings.dart';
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
    // 覆盖字幕独立控制:只跟持久化的 overlay 模式走(含关闭),
    // 转录面板的 原文/双语 开关不再影响这里。
    final mode = resolvedSubtitleOverlayMode(storedMode, null);
    if (mode == CaptionOverlayMode.off) return const SizedBox.shrink();

    // 盲听模式（transcript 模糊）联动：覆盖字幕一并隐藏，避免漏答案。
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
    final typeface =
        ref.watch(transcriptTypefaceSettingsProvider).valueOrNull ??
        TranscriptTypeface.clean;
    final captionTypography = TranscriptTypographyTokens.build(
      useSerif: typeface == TranscriptTypeface.book,
      base: Theme.of(context).textTheme,
      scheme: Theme.of(context).colorScheme,
    );
    final hasTranslation = translationText.isNotEmpty;

    final showOriginal =
        mode == CaptionOverlayMode.original || mode == CaptionOverlayMode.both;
    final showTranslation =
        mode == CaptionOverlayMode.translation ||
        mode == CaptionOverlayMode.both;

    final hasContent = cue >= 0 && (originalText.isNotEmpty || hasTranslation);

    // Classic hard-edged video subtitle stroke: stack 8 black copies of the
    // text offset around the white original — crisper than soft Shadows,
    // matching the look of burned-in player subs. Both lines use a thin
    // stroke (user: "黑边太大") — the original line is Segoe UI (w500), the
    // translation line is Microsoft YaHei (微软黑体). Font sizes scale with
    // the video stage width instead of being fixed px.
    Widget captionText(
      String text,
      double size,
      Color color, {
      required String fontFamily,
      required FontWeight fontWeight,
      double strokeScale = 0.11,
    }) {
      final stroke = (size * strokeScale).clamp(2.5, 7.0).toDouble();
      final base = captionTypography.bodyStyle.copyWith(
        inherit: false,
        fontSize: size,
        height: 1.3,
        fontWeight: fontWeight,
        letterSpacing: 0.2,
        color: color,
        decoration: TextDecoration.none,
        fontFamily: fontFamily,
        fontFamilyFallback: const ['Segoe UI', 'Microsoft YaHei UI', 'Arial'],
      );
      return Stack(
        alignment: Alignment.center,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: base.copyWith(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = stroke
                ..strokeJoin = StrokeJoin.round
                ..color = Colors.black,
            ),
          ),
          Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: base,
          ),
        ],
      );
    }

    final content = hasContent
        ? KeyedSubtree(
            key: ValueKey('caption-$cue'),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 14),
                child: IgnorePointer(
                  // 字号随视频渲染宽度自适应（用户：按视频分辨率动态调整）：
                  // 原文约 stage 宽的 3.3%，译文为其 76%。
                  child: LayoutBuilder(
                    builder: (context, stage) {
                      final stageWidth = stage.maxWidth;
                      final originalSize = (stageWidth * 0.033)
                          .clamp(18.0, 46.0)
                          .toDouble();
                      final translationSize = originalSize * 0.76;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showOriginal && originalText.isNotEmpty)
                            captionText(
                              originalText,
                              originalSize,
                              Colors.white,
                              fontFamily: 'Segoe UI',
                              fontWeight: FontWeight.w500,
                              strokeScale: 0.11,
                            ),
                          if (showTranslation && hasTranslation) ...[
                            if (showOriginal && originalText.isNotEmpty)
                              const SizedBox(height: 6),
                            captionText(
                              translationText,
                              translationSize,
                              Colors.white.withValues(alpha: 0.94),
                              fontFamily: 'Microsoft YaHei UI',
                              fontWeight: FontWeight.w600,
                              strokeScale: 0.11,
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          )
        : const SizedBox.shrink(key: ValueKey('caption-hidden'));

    // 淡入淡出走统一 motionFast token：同一句显示期间 child 不变（完全稳定）；
    // 句子说完或换句时才触发过渡——淡出只会发生在语音结束之后。
    return AnimatedSwitcher(
      duration: EnjoyThemeTokens.of(context).motionFast,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: content,
    );
  }
}
