import 'package:drift/native.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_more_menu.dart';
import 'package:enjoy_player/features/player/presentation/widgets/subtitle_rail.dart';
import 'package:enjoy_player/features/transcript/application/transcript_fetch_controller.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/video_row_for_media_provider.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_fetch_status.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _mediaId = 'rail-media';
final _epoch = DateTime.utc(2024);

Widget _wrap(ProviderContainer container) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const Scaffold(
          body: SizedBox(width: 360, child: SubtitleRail(mediaId: _mediaId)),
        ),
      ),
    ],
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
    ),
  );
}

ProviderContainer _containerFor(AppDatabase db) {
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      deviceGlobalAppDatabaseProvider.overrideWithValue(db),
      transcriptLinesForMediaProvider(
        _mediaId,
      ).overrideWith((ref) => Stream.value(const <TranscriptLine>[])),
      transcriptFetchStatusProvider(_mediaId).overrideWith(
        (ref) =>
            const TranscriptFetchUiState(status: TranscriptFetchStatus.idle),
      ),
      videoRowForMediaProvider(_mediaId).overrideWith(
        (ref) async => VideoRow(
          createdAt: _epoch,
          updatedAt: _epoch,
          id: _mediaId,
          vid: 'v1',
          provider: 'local',
          title: 'Rail',
          durationSeconds: 60,
          language: 'en',
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  late AppDatabase db;

  setUpAll(() {
    db = AppDatabase(executor: NativeDatabase.memory());
  });

  tearDownAll(() async {
    await db.close();
  });

  testWidgets('the rail header drops the text title and keeps its controls', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(_containerFor(db)));
    await tester.pumpAndSettle();

    expect(find.text('Subtitles'), findsNothing);
    expect(
      find.byKey(const ValueKey('subtitle-rail-subtitles')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('subtitle-rail-more')), findsOneWidget);
  });

  testWidgets('the empty header band stays draggable with no text in it', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(_containerFor(db)));
    await tester.pumpAndSettle();

    final headerRow = find.ancestor(
      of: find.byKey(const ValueKey('subtitle-rail-subtitles')),
      matching: find.byWidgetPredicate(
        (w) => w is Row && w.children.any((child) => child is Spacer),
      ),
    );
    expect(headerRow, findsOneWidget);
    expect(
      find.descendant(of: headerRow, matching: find.byType(Text)),
      findsNothing,
    );
  });

  testWidgets('the rail ⋯ drops the duplicate subtitle entry', (tester) async {
    await tester.pumpWidget(_wrap(_containerFor(db)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('subtitle-rail-more')));
    await tester.pumpAndSettle();

    expect(find.byType(PlayerMoreMenuPanel), findsOneWidget);
    expect(
      find.byKey(const ValueKey('player-more-subtitles')),
      findsNothing,
      reason: 'the rail already has the dedicated subtitles button',
    );
    expect(
      find.descendant(
        of: find.byType(PlayerMoreMenuPanel),
        matching: find.text('TRANSCRIPT'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('player-more-edit-details')),
      findsOneWidget,
    );
    expect(find.text('Keyboard shortcuts'), findsOneWidget);
  });
}
