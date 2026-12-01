import 'package:drift/native.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/application/display_position_provider.dart';
import 'package:enjoy_player/features/player/application/echo_mode_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/settings/application/karaoke_highlight_settings.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_line_recording_counts_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_playback_highlight_provider.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_echo_region_merged_card.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_scrollable_list.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/transcript_settings_overrides.dart';

const _mediaId = 'media-lens-switch';

final class _FixedPlaying extends PlayerIsPlayingNotifier {
  @override
  bool build() => true;
}

class _KaraokeOff extends KaraokeHighlightSettings {
  @override
  Future<bool> build() async => false;
}

class _EchoOnLine40 extends EchoMode {
  @override
  EchoState build() => const EchoState(
    active: true,
    startLineIndex: 40,
    endLineIndex: 40,
    startTimeSeconds: 40,
    endTimeSeconds: 41,
  );
}

List<TranscriptLine> _lines(int count) => List.generate(
  count,
  (i) => TranscriptLine(
    text: 'Transcript line $i',
    startMs: i * 1000,
    durationMs: 1000,
  ),
);

List<Override> _overrides(AppDatabase db, {required bool echoActive}) => [
  appDatabaseProvider.overrideWithValue(db),
  deviceGlobalAppDatabaseProvider.overrideWithValue(db),
  playerIsPlayingProvider.overrideWith(_FixedPlaying.new),
  echoModeProvider.overrideWith(echoActive ? _EchoOnLine40.new : EchoMode.new),
  secondaryTranscriptLinesForMediaProvider(
    _mediaId,
  ).overrideWith((ref) => Stream.value(const <TranscriptLine>[])),
  transcriptLineRecordingCountsProvider(_mediaId).overrideWithValue(const {}),
  transcriptPlaybackHighlightProvider(
    _mediaId,
  ).overrideWith((ref) => (cueIndex: 40, visibleCueIndex: 40, wordIndex: null)),
  displayPositionProvider.overrideWith((ref) => const Stream<Duration>.empty()),
  karaokeHighlightSettingsProvider.overrideWith(_KaraokeOff.new),
  ...transcriptWordPracticeOffOverrides(),
];

Widget _harness({required List<Override> overrides, required Widget child}) {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF003366));
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: ThemeData(
        colorScheme: scheme,
        extensions: [EnjoyThemeTokens.build(scheme)],
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

/// Pumps a bounded number of frames: the Dictate subtree holds a blinking
/// text caret, so `pumpAndSettle` never settles there.
Future<void> _pumpAnchorFrames(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets(
    'switching Echo to Dictate from a deep scroll position pins the loop frame '
    'just under the rail header',
    (tester) async {
      final db = AppDatabase(executor: NativeDatabase.memory());
      addTearDown(db.close);
      final lines = _lines(80);

      await tester.pumpWidget(
        _harness(
          overrides: _overrides(db, echoActive: true),
          child: SizedBox(
            height: 480,
            width: 420,
            child: TranscriptScrollableList(mediaId: _mediaId, lines: lines),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(TranscriptScrollableList)),
      );
      final list = find.descendant(
        of: find.byType(TranscriptScrollableList),
        matching: find.byType(ListView),
      );
      final viewport = tester.getRect(list);

      await tester.drag(list, const Offset(0, -2000));
      await tester.pumpAndSettle();
      final controller = tester.widget<ListView>(list).controller!;
      expect(
        controller.offset,
        greaterThan(0),
        reason: 'the user is somewhere deep in the transcript',
      );
      final card = find.byType(EchoRegionMergedCard);
      if (card.evaluate().isNotEmpty) {
        expect(
          tester.getRect(card).top,
          lessThan(viewport.top),
          reason: 'the loop frame has scrolled away above the viewport',
        );
      }

      container.read(transcriptBlurModeProvider.notifier).activate();
      await _pumpAnchorFrames(tester);

      final frame = find.byType(EchoRegionMergedCard);
      expect(frame, findsOneWidget);
      expect(
        tester.getRect(frame).top,
        closeTo(viewport.top, 1.5),
        reason:
            'the Dictate exercise frame must sit flush under the rail header '
            'even when the previous scroll position was deep',
      );
      expect(
        tester.getRect(frame).top,
        greaterThanOrEqualTo(viewport.top - 0.5),
        reason: 'the frame is not scrolled above the header',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'switching Listen to Dictate anchors the frame the same way as Echo',
    (tester) async {
      final db = AppDatabase(executor: NativeDatabase.memory());
      addTearDown(db.close);
      final lines = _lines(80);

      await tester.pumpWidget(
        _harness(
          overrides: _overrides(db, echoActive: false),
          child: SizedBox(
            height: 480,
            width: 420,
            child: TranscriptScrollableList(mediaId: _mediaId, lines: lines),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(TranscriptScrollableList)),
      );
      final list = find.descendant(
        of: find.byType(TranscriptScrollableList),
        matching: find.byType(ListView),
      );
      final viewport = tester.getRect(list);

      container
          .read(echoModeProvider.notifier)
          .activate(
            startLineIndex: 40,
            endLineIndex: 40,
            startTimeSeconds: lines[40].startSeconds,
            endTimeSeconds: lines[40].endSeconds,
          );
      await tester.pumpAndSettle();

      await tester.drag(list, const Offset(0, -1200));
      await tester.pumpAndSettle();

      container.read(transcriptBlurModeProvider.notifier).activate();
      await _pumpAnchorFrames(tester);

      final frame = find.byType(EchoRegionMergedCard);
      expect(frame, findsOneWidget);
      expect(tester.getRect(frame).top, closeTo(viewport.top, 1.5));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
