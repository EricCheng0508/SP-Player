import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';
import 'package:enjoy_player/features/transcript/presentation/full_translate_progress_banner.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Job extends FullTranslateCtrl {
  bool lastForce = false;
  @override
  FullTranslateUiState build(String mediaId) => const FullTranslateUiState();

  @override
  Future<void> translateAll({bool force = false}) async {
    lastForce = force;
    state = state.copyWith(phase: FullTranslatePhase.running, totalCount: 309);
  }

  @override
  void cancel() => state = state.copyWith(phase: FullTranslatePhase.paused);

  void receive(int count) {
    state = state.copyWith(
      translatedCount: count,
      phase: count == 309
          ? FullTranslatePhase.done
          : FullTranslatePhase.running,
    );
  }

  void pausePartial(int count) {
    state = state.copyWith(
      translatedCount: count,
      phase: FullTranslatePhase.paused,
      blockReason: FullTranslateBlockReason.partialFailure,
      failedCount: 2,
    );
  }
}

Future<_Job> _pumpBanner(WidgetTester tester) async {
  final provider = fullTranslateCtrlProvider('video');
  final job = _Job();
  final colors = ColorScheme.fromSeed(seedColor: Colors.indigo);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        provider.overrideWith(() => job),
        subtitleTranslationVisibleProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          colorScheme: colors,
          extensions: [EnjoyThemeTokens.build(colors)],
        ),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 290,
              child: FullTranslateProgressBanner(mediaId: 'video'),
            ),
          ),
        ),
      ),
    ),
  );
  return job;
}

void main() {
  testWidgets(
    'one toolbar action starts, pauses and resumes on a narrow panel',
    (tester) async {
      final job = await _pumpBanner(tester);
      final action = find.byKey(const ValueKey('subtitle-translate-action'));
      final bar = find.byType(LinearProgressIndicator);
      expect(action, findsOneWidget);
      expect(find.text('Translate full video'), findsOneWidget);
      await tester.tap(action);
      await tester.pump();
      expect(find.text('Pause'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bar).value, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      job.receive(6);
      await tester.pump();
      expect(
        tester.widget<LinearProgressIndicator>(bar).value,
        closeTo(6 / 309, 0.0001),
      );
      await tester.tap(action);
      await tester.pump();
      expect(find.text('Continue translation'), findsOneWidget);
      expect(bar, findsNothing);
      await tester.tap(action);
      await tester.pump();
      expect(find.text('Pause'), findsOneWidget);
      job.receive(309);
      await tester.pump();
      expect(action, findsNothing);
      expect(find.text('Translate again'), findsNothing);
      expect(bar, findsNothing);
      expect(find.text('Done · 309 / 309 lines'), findsOneWidget);
      expect(find.textContaining('Cached'), findsNothing);
      // Completion is reported in place: no success toast, no extra overlay.
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a paused partial run is never labelled complete', (
    tester,
  ) async {
    final job = await _pumpBanner(tester);
    await tester.tap(find.byKey(const ValueKey('subtitle-translate-action')));
    await tester.pump();
    job.receive(6);
    await tester.pump();
    job.pausePartial(6);
    await tester.pump();

    expect(find.textContaining('Done ·'), findsNothing);
    expect(find.text('Continue translation'), findsOneWidget);
    expect(find.textContaining('Cached 6 / 309'), findsOneWidget);
    expect(find.textContaining('lines failed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
