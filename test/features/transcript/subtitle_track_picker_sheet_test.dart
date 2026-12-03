// ignore_for_file: scoped_providers_should_specify_dependencies
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/skeleton.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/features/transcript/application/active_transcript_provider.dart';
import 'package:enjoy_player/features/transcript/application/all_transcripts_provider.dart';
import 'package:enjoy_player/features/transcript/application/auto_translate_selection_providers.dart';
import 'package:enjoy_player/features/transcript/application/transcript_display_readiness_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_fetch_controller.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';
import 'package:enjoy_player/features/transcript/data/transcript_repository.dart';
import 'package:enjoy_player/features/transcript/application/video_row_for_media_provider.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_fetch_status.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_track.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sheet.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sections.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_tiles.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_primitives.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_display_settings_sheet.dart';
import 'package:enjoy_player/features/transcript/application/local_translated_track_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/settings/application/karaoke_highlight_settings.dart';
import '../../helpers/transcript_settings_overrides.dart';

const _mediaId = 'media-picker-test';

/// Minimal [PlayerController] that reports no open session, so the picker
/// renders without a video target / media_kit engine.
class _NoSessionPlayerController extends PlayerController {
  @override
  PlaybackSession? build() => null;
}

class _SpyRepo extends TranscriptRepository {
  _SpyRepo() : super(AppDatabase(executor: NativeDatabase.memory()));

  int ensureCalls = 0;
  final List<String?> secondaryIds = [];

  @override
  Future<String?> ensureAutoTranslateTrack({
    required String mediaId,
    required String primaryTranscriptId,
    required String targetLanguage,
    required List<TranscriptLine> primaryLines,
  }) async {
    ensureCalls += 1;
    return 'ai-created-id';
  }

  @override
  Future<void> setSecondaryTranscript(String mediaId, String? id) async {
    secondaryIds.add(id);
  }

  @override
  Future<TranscriptRow?> primaryTranscriptRowForMedia(String mediaId) async =>
      TranscriptRow(
        id: 'primary-1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        timelineJson: '[]',
        label: 'primary',
        createdAt: DateTime.utc(2026, 11, 28),
        updatedAt: DateTime.utc(2026, 11, 28),
      );
}

List<Override> _pickerOverrides({
  required List<TranscriptTrack> tracks,
  _SpyRepo? repo,
}) => [
  playerControllerProvider.overrideWith(() => _NoSessionPlayerController()),
  if (repo != null) transcriptRepositoryProvider.overrideWithValue(repo),
  allTranscriptsForMediaProvider(
    _mediaId,
  ).overrideWith((ref) => Stream.value(tracks)),
  activeTranscriptIdProvider(_mediaId).overrideWith(
    (ref) => Stream.value(tracks.isEmpty ? null : tracks.first.id),
  ),
  secondaryTranscriptIdProvider(
    _mediaId,
  ).overrideWith((ref) => Stream.value(null)),
  transcriptLinesForMediaProvider(
    _mediaId,
  ).overrideWith((ref) => Stream.value(const [])),
  videoRowForMediaProvider(_mediaId).overrideWith((ref) async => null),
  canTrustWordTimesProvider(_mediaId).overrideWith((ref) async => false),
  transcriptFetchStatusProvider(_mediaId).overrideWithValue(
    const TranscriptFetchUiState(status: TranscriptFetchStatus.idle),
  ),
  autoTranslateSelectionIdProvider(
    _mediaId,
  ).overrideWith((ref) async => 'ai-selection-id'),
  localTranslatedTrackProvider.overrideWith((ref, id) async => false),
  appPreferencesCtrlProvider.overrideWith(() => _ZhNativePrefsCtrl()),
  ...transcriptIpaOverlayOffOverrides(),
  karaokeHighlightSettingsProvider.overrideWith(
    () => KaraokeHighlightSettingsOverride(false),
  ),
];

class _ZhNativePrefsCtrl extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial
      .copyWith(nativeLanguage: 'zh-CN', learningLanguage: 'en-US');
}

Widget _harness({required List<Override> overrides}) {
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
      home: const Scaffold(
        body: SizedBox(
          width: 800,
          height: 600,
          child: Center(
            child: SubtitleTrackPickerSheet(
              mediaId: _mediaId,
              presentation: SubtitleTrackPickerPresentation.dialog,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Mirrors the desktop popover route: the sheet mounts under a plain
/// DecoratedBox with no Material ancestor of its own.
Widget _popoverHarness({required List<Override> overrides}) {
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
      home: const SizedBox(
        width: 800,
        height: 600,
        child: Center(
          child: SubtitleTrackPickerSheet(
            mediaId: _mediaId,
            presentation: SubtitleTrackPickerPresentation.dialog,
          ),
        ),
      ),
    ),
  );
}

late final AppLocalizations l10n;

void main() {
  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  testWidgets('renders the no-tracks hint when no transcripts are available', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(overrides: _pickerOverrides(tracks: const [])),
    );
    await tester.pump();
    tester.takeException();
    await tester.pumpAndSettle();

    expect(find.byType(CollapsibleTrackSection), findsNWidgets(1));
    expect(find.text(l10n.noTranscriptHint), findsOneWidget);
  });

  testWidgets(
    'renders primary and translation sections when a track is available',
    (tester) async {
      const track = TranscriptTrack(
        id: 't1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        label: 'English',
        trackIndex: null,
      );
      await tester.pumpWidget(
        _harness(overrides: _pickerOverrides(tracks: const [track])),
      );
      await tester.pump();
      tester.takeException();
      await tester.pumpAndSettle();

      expect(find.byType(CollapsibleTrackSection), findsNWidgets(2));
      expect(find.text(l10n.subtitlesPrimary), findsOneWidget);
      expect(find.text(l10n.subtitlesTranslation), findsOneWidget);
      expect(find.byType(TranscriptDisplaySettingsSection), findsOneWidget);
      expect(find.byType(TranscriptTypefacePicker), findsOneWidget);
      // No nested words / phones on this track, so neither switch is offered.
      expect(find.byType(SubtitleToggleTile), findsNothing);
      expect(find.text(l10n.subtitlesHighlightSpokenWord), findsNothing);
      expect(find.text(l10n.subtitlesIpaUnderWords), findsNothing);
      expect(find.text(l10n.subtitlesCaptionOverlay), findsNothing);
      expect(find.text(l10n.transcriptBlurDisplayTitle), findsNothing);
      expect(find.text(l10n.subtitlesManageFromMore), findsNothing);
    },
  );

  testWidgets(
    'shows Auto translate and keeps generated AI tracks in the primary list',
    (tester) async {
      const track = TranscriptTrack(
        id: 't1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        label: 'English',
        trackIndex: null,
      );
      const aiTrack = TranscriptTrack(
        id: 'ai-track',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'zh-CN',
        source: 'ai',
        label: 'Stored AI zh',
        trackIndex: null,
      );
      await tester.pumpWidget(
        _harness(overrides: _pickerOverrides(tracks: const [track, aiTrack])),
      );
      await tester.pump();
      tester.takeException();
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.subtitlesPrimary));
      await tester.pumpAndSettle();
      expect(
        find.text('Stored AI zh'),
        findsOneWidget,
        reason: 'a generated track is a selectable source subtitle',
      );

      await tester.tap(find.text(l10n.subtitlesTranslation));
      await tester.pumpAndSettle();
      expect(find.byType(AutoTranslateOptionTile), findsOneWidget);
      expect(find.text('Stored AI zh'), findsNothing);
    },
  );

  testWidgets('hides an auto-translate reference track from both lists', (
    tester,
  ) async {
    const track = TranscriptTrack(
      id: 't1',
      targetType: 'Video',
      targetId: _mediaId,
      language: 'en',
      source: 'user',
      label: 'English',
      trackIndex: null,
    );
    const translated = TranscriptTrack(
      id: 'ai-selection-id',
      targetType: 'Video',
      targetId: _mediaId,
      language: 'zh-CN',
      source: 'ai',
      label: 'Auto translate (zh-CN)',
      referenceId: 't1',
      trackIndex: null,
    );
    await tester.pumpWidget(
      _harness(overrides: _pickerOverrides(tracks: const [track, translated])),
    );
    await tester.pump();
    tester.takeException();
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.subtitlesPrimary));
    await tester.pumpAndSettle();
    expect(find.byType(TrackOptionTile<String>), findsOneWidget);

    await tester.tap(find.text(l10n.subtitlesTranslation));
    await tester.pumpAndSettle();
    expect(find.byType(AutoTranslateOptionTile), findsOneWidget);
    expect(
      tester
          .widgetList<TrackOptionTile<String?>>(
            find.byType(TrackOptionTile<String?>),
          )
          .every((tile) => tile.track.id != translated.id),
      isTrue,
    );
  });

  testWidgets('tapping Auto translate selects via the nullable radio group', (
    tester,
  ) async {
    const track = TranscriptTrack(
      id: 't1',
      targetType: 'Video',
      targetId: _mediaId,
      language: 'en',
      source: 'user',
      label: 'English',
      trackIndex: null,
    );
    final spy = _SpyRepo();
    await tester.pumpWidget(
      _harness(
        overrides: _pickerOverrides(tracks: const [track], repo: spy),
      ),
    );
    await tester.pump();
    tester.takeException();
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.subtitlesTranslation));
    await tester.pumpAndSettle();

    expect(find.byType(AutoTranslateOptionTile), findsOneWidget);
    await tester.tap(find.text(l10n.subtitlesAutoTranslate));
    await tester.pumpAndSettle();

    expect(spy.ensureCalls, 1);
    expect(spy.secondaryIds, ['ai-created-id']);
  });

  testWidgets(
    'disabled Auto translate does not select when no primary is chosen',
    (tester) async {
      final spy = _SpyRepo();
      await tester.pumpWidget(
        _harness(
          overrides: _pickerOverrides(tracks: const [], repo: spy),
        ),
      );
      await tester.pump();
      tester.takeException();
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.subtitlesTranslation));
      await tester.pumpAndSettle();

      expect(find.byType(AutoTranslateOptionTile), findsOneWidget);
      await tester.tap(find.text(l10n.subtitlesAutoTranslate));
      await tester.pumpAndSettle();

      expect(spy.ensureCalls, 0);
      expect(spy.secondaryIds, isEmpty);
    },
  );

  testWidgets('expanded radio rows render without a Material ancestor', (
    tester,
  ) async {
    const track = TranscriptTrack(
      id: 't1',
      targetType: 'Video',
      targetId: _mediaId,
      language: 'en',
      source: 'user',
      label: 'English',
      trackIndex: null,
    );
    await tester.pumpWidget(
      _popoverHarness(overrides: _pickerOverrides(tracks: const [track])),
    );
    await tester.pump();
    tester.takeException();
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.subtitlesPrimary));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Radio<String>), findsWidgets);
  });

  testWidgets('keeps each caption row compact so the picker fits many tracks', (
    tester,
  ) async {
    const tracks = [
      TranscriptTrack(
        id: 't1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        label: 'English',
        trackIndex: null,
      ),
      TranscriptTrack(
        id: 't2',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'zh-CN',
        source: 'official',
        label: '简体中文',
        trackIndex: null,
      ),
      TranscriptTrack(
        id: 't3',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'ja',
        source: 'auto',
        label: '日本語 (auto)',
        trackIndex: null,
      ),
      TranscriptTrack(
        id: 't4',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'ko',
        source: 'ai',
        label: '한국어',
        trackIndex: null,
      ),
    ];
    await tester.pumpWidget(
      _harness(overrides: _pickerOverrides(tracks: tracks)),
    );
    await tester.pump();
    tester.takeException();
    await tester.pumpAndSettle();

    final primaryHeader = find.text(l10n.subtitlesPrimary);
    expect(primaryHeader, findsOneWidget);
    await tester.tap(primaryHeader);
    await tester.pumpAndSettle();

    expect(find.byType(TrackOptionTile<String>), findsNWidgets(4));
    final firstTileSize = tester.getSize(
      find.byType(TrackOptionTile<String>).first,
    );
    expect(
      firstTileSize.height,
      lessThanOrEqualTo(60),
      reason: 'compact single-line tile should stay under 60px tall',
    );
  });

  testWidgets('renders the skeleton while tracksAsync is loading', (
    tester,
  ) async {
    final overrides = <Override>[
      playerControllerProvider.overrideWith(() => _NoSessionPlayerController()),
      allTranscriptsForMediaProvider(
        _mediaId,
      ).overrideWith((ref) => const Stream.empty()),
      activeTranscriptIdProvider(
        _mediaId,
      ).overrideWith((ref) => const Stream.empty()),
      secondaryTranscriptIdProvider(
        _mediaId,
      ).overrideWith((ref) => const Stream.empty()),
      transcriptLinesForMediaProvider(
        _mediaId,
      ).overrideWith((ref) => const Stream.empty()),
      videoRowForMediaProvider(_mediaId).overrideWith((ref) async => null),
      canTrustWordTimesProvider(_mediaId).overrideWith((ref) async => false),
      transcriptFetchStatusProvider(_mediaId).overrideWithValue(
        const TranscriptFetchUiState(status: TranscriptFetchStatus.idle),
      ),
      autoTranslateSelectionIdProvider(
        _mediaId,
      ).overrideWith((ref) async => 'ai-selection-id'),
      appPreferencesCtrlProvider.overrideWith(() => _ZhNativePrefsCtrl()),
      ...transcriptIpaOverlayOffOverrides(),
      karaokeHighlightSettingsProvider.overrideWith(
        () => KaraokeHighlightSettingsOverride(false),
      ),
    ];
    await tester.pumpWidget(_harness(overrides: overrides));
    await tester.pump();

    expect(find.byType(Skeleton), findsWidgets);
  });
}
