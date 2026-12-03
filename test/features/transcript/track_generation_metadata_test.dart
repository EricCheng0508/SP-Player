import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_track.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_generation_info.dart';
import 'package:enjoy_player/features/transcript/presentation/track_generation_metadata.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

void main() {
  testWidgets('completion details use stored provenance, not current engine', (
    tester,
  ) async {
    final track = TranscriptTrack(
      id: 'track',
      targetType: 'Video',
      targetId: 'video',
      language: 'zh-CN',
      source: 'ai',
      label: '',
      referenceId: 'original',
      createdAt: DateTime.utc(2025, 1, 1),
    );
    final info = TranscriptGenerationInfo(
      kind: 'translation',
      origin: 'local',
      completedAt: DateTime(2026, 12, 2, 15, 17),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transcriptGenerationInfoProvider(
            'track',
          ).overrideWith((ref) => Stream.value(info)),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(child: TrackGenerationMetadata(track: track)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Local · Translated'), findsOneWidget);
    expect(find.textContaining('12-02 15:17'), findsOneWidget);
    expect(find.textContaining('Added'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'legacy track shows added time without guessed local or cloud origin',
    (tester) async {
      final track = TranscriptTrack(
        id: 'old',
        targetType: 'Video',
        targetId: 'video',
        language: 'en',
        source: 'ai',
        label: '',
        createdAt: DateTime(2025, 1, 1, 12),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            transcriptGenerationInfoProvider(
              'old',
            ).overrideWith((ref) => Stream.value(null)),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(child: TrackGenerationMetadata(track: track)),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(
          AppLocalizations.of(
            tester.element(find.byType(TrackGenerationMetadata)),
          )!.subtitlesGeneratedTrack,
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Added'), findsOneWidget);
      expect(find.textContaining('Local'), findsNothing);
      expect(find.textContaining('Cloud'), findsNothing);
    },
  );
}
