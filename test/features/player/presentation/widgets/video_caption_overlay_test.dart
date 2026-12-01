import 'package:enjoy_player/core/theme/typography.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_caption_overlay.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_playback_highlight_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _mediaId = 'caption-test';

class _Cue extends Notifier<int> {
  @override
  int build() => 0;
  void selectCue(int value) => state = value;
}

final _cueProvider = NotifierProvider<_Cue, int>(_Cue.new);

class _CaptionSession extends PlayerController {
  @override
  PlaybackSession? build() => PlaybackSession(
    mediaId: _mediaId,
    dexieTargetType: 'Video',
    mediaType: 'video',
    mediaTitle: 'Caption test',
    durationSeconds: 10,
    currentTimeSeconds: 0,
    currentSegmentIndex: 0,
    language: 'en',
    startedAt: DateTime(2026),
    lastActiveAt: DateTime(2026),
  );
}

class _CaptionMode extends CaptionOverlaySettings {
  @override
  Future<CaptionOverlayMode> build() async => CaptionOverlayMode.both;
}

class _PanelTranslation extends SubtitleTranslationVisibility {
  @override
  bool? build() => null;
}

void main() {
  testWidgets('overlay shrinks a fitting caption and wraps a longer one', (
    tester,
  ) async {
    Future<Text> render(String text) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: VideoCaptionText(
                  text: text,
                  fontSize: 25,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      );
      return tester.widgetList<Text>(find.text(text)).last;
    }

    final single = await render('one two three');
    expect(single.maxLines, 1);
    expect(single.style!.fontSize, lessThan(25));
    final wrapped = await render(
      'a long caption that really ought to wrap rather than shrink below a readable size',
    );
    expect(wrapped.maxLines, 3);
    expect(wrapped.style!.fontSize, 25);
  });
  for (final brightness in Brightness.values) {
    testWidgets(
      'captions use a real stroke with original typography in $brightness',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 340,
                  child: VideoCaptionText(
                    text: 'Long English caption with 中文译文 to wrap across lines',
                    fontSize: 30,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        );
        final texts = tester.widgetList<Text>(find.byType(Text)).toList();
        expect(texts, hasLength(2));
        final stroke = texts
            .singleWhere((text) => text.style?.foreground != null)
            .style!;
        expect(stroke.foreground!.style, PaintingStyle.stroke);
        expect(stroke.foreground!.strokeWidth, closeTo(4.4, 0.001));
        expect(stroke.foreground!.color, Colors.black);
        expect(stroke.fontFamily, kSubtitleSansFamily);
        expect(stroke.fontSize, 30);
        final fill = texts
            .singleWhere((text) => text.style?.foreground == null)
            .style!;
        expect(fill.color, Colors.white);
        expect(fill.fontSize, 30);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'cue transitions discard old subtitles immediately and blur hides answers',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          playerControllerProvider.overrideWith(_CaptionSession.new),
          captionOverlaySettingsProvider.overrideWith(_CaptionMode.new),
          subtitleTranslationOverrideProvider.overrideWith(
            _PanelTranslation.new,
          ),
          transcriptLinesForMediaProvider(_mediaId).overrideWith(
            (ref) => Stream.value([
              TranscriptLine(
                text: 'Original one',
                startMs: 0,
                durationMs: 1000,
              ),
              TranscriptLine(
                text: 'Original two',
                startMs: 1000,
                durationMs: 1000,
              ),
            ]),
          ),
          secondaryTranscriptLinesForMediaProvider(_mediaId).overrideWith(
            (ref) => Stream.value([
              TranscriptLine(text: '第一句译文', startMs: 0, durationMs: 1000),
              TranscriptLine(text: '第二句译文', startMs: 1000, durationMs: 1000),
            ]),
          ),
          transcriptPlaybackHighlightProvider(_mediaId).overrideWith((ref) {
            final cue = ref.watch(_cueProvider);
            return (cueIndex: cue, visibleCueIndex: cue, wordIndex: null);
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 640,
                height: 400,
                child: VideoCaptionOverlay(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Original one'), findsNWidgets(2));
      expect(find.text('第一句译文'), findsNWidgets(2));
      final captionSizes = tester
          .widgetList<VideoCaptionText>(find.byType(VideoCaptionText))
          .map((caption) => caption.fontSize);
      expect(captionSizes, [25, 19]);
      container.read(_cueProvider.notifier).selectCue(1);
      await tester.pump();
      expect(find.text('Original one'), findsNothing);
      expect(find.text('第一句译文'), findsNothing);
      expect(find.text('Original two'), findsNWidgets(2));
      expect(find.byType(AnimatedSwitcher), findsNothing);
      container.read(transcriptBlurModeProvider.notifier).activate();
      await tester.pump();
      expect(find.byType(VideoCaptionText), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
