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
}

void main() {
  testWidgets(
    'one toolbar action starts, pauses and resumes on a narrow panel',
    (tester) async {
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
      expect(find.text('Translate again'), findsOneWidget);
      expect(bar, findsNothing);
      await tester.tap(action);
      await tester.pump();
      expect(job.lastForce, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
