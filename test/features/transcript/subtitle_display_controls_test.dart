import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/transcript/application/dictate_hint_visibility.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/features/transcript/presentation/dictate_hint_pill.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_display_controls.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _Captions extends CaptionOverlaySettings {
  @override
  Future<CaptionOverlayMode> build() async => CaptionOverlayMode.both;
  @override
  Future<void> setMode(CaptionOverlayMode mode) async {
    state = AsyncData(mode);
  }
}

class _Blur extends TranscriptBlurMode {
  @override
  bool build() => true;
}

class _Prefs extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial;
}

void main() {
  test(
    'temporary display never opens an explicitly disabled video overlay',
    () {
      for (final value in [null, false, true]) {
        expect(
          resolvedSubtitleOverlayMode(CaptionOverlayMode.off, value),
          CaptionOverlayMode.off,
        );
      }
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.both, false),
        CaptionOverlayMode.original,
      );
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.original, true),
        CaptionOverlayMode.both,
      );
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.translation, null),
        CaptionOverlayMode.translation,
      );
    },
  );
  test(
    'an explicit mode change clears the temporary display override',
    () async {
      final container = ProviderContainer(
        overrides: [captionOverlaySettingsProvider.overrideWith(_Captions.new)],
      );
      addTearDown(container.dispose);
      await container.read(captionOverlaySettingsProvider.future);
      container
          .read(subtitleTranslationOverrideProvider.notifier)
          .setVisible(false);
      expect(container.read(subtitleTranslationVisibleProvider), isFalse);
      await container
          .read(captionOverlaySettingsProvider.notifier)
          .setMode(CaptionOverlayMode.original);
      expect(container.read(subtitleTranslationOverrideProvider), isNull);
      expect(container.read(subtitleTranslationVisibleProvider), isFalse);
    },
  );
  testWidgets(
    'language controls toggle and dictation hint can close and restore',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(_Captions.new),
          appPreferencesCtrlProvider.overrideWith(_Prefs.new),
          transcriptBlurModeProvider.overrideWith(_Blur.new),
        ],
      );
      addTearDown(container.dispose);
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF5547ED));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              colorScheme: scheme,
              extensions: [EnjoyThemeTokens.build(scheme)],
            ),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => Column(
                  children: [
                    const SubtitleDisplayControls(),
                    if (ref.watch(dictateHintVisibleProvider))
                      const DictateHintPill(),
                    const Expanded(child: Text('cue body')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.tap(find.text(l10n.subtitlesCaptionModeOriginal));
      await tester.pumpAndSettle();
      expect(container.read(subtitleTranslationVisibleProvider), isFalse);
      await tester.tap(find.text(l10n.subtitlesCaptionModeBoth));
      await tester.pumpAndSettle();
      expect(container.read(subtitleTranslationVisibleProvider), isTrue);
      await tester.tap(find.byTooltip(l10n.playerDictationCloseHint));
      await tester.pumpAndSettle();
      expect(find.byType(DictateHintPill), findsNothing);
      await tester.tap(find.byTooltip(l10n.playerDictationShowHint));
      await tester.pumpAndSettle();
      expect(find.byType(DictateHintPill), findsOneWidget);
      expect(
        tester.getBottomLeft(find.byType(DictateHintPill)).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('cue body')).dy),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
