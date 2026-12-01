import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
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

class _Panel extends TranscriptPanelTranslation {
  @override
  Future<bool> build() async => false;
  @override
  Future<void> setVisible(bool visible) async {
    state = AsyncData(visible);
  }
}

void main() {
  test('panel override no longer leaks into the video overlay mode', () {
    for (final value in [null, false, true]) {
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.off, value),
        CaptionOverlayMode.off,
      );
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.both, value),
        CaptionOverlayMode.both,
      );
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.original, value),
        CaptionOverlayMode.original,
      );
      expect(
        resolvedSubtitleOverlayMode(CaptionOverlayMode.translation, value),
        CaptionOverlayMode.translation,
      );
    }
  });
  test(
    'a panel setting change clears the temporary display override',
    () async {
      final container = ProviderContainer(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(_Captions.new),
          transcriptPanelTranslationProvider.overrideWith(_Panel.new),
        ],
      );
      addTearDown(container.dispose);
      await container.read(transcriptPanelTranslationProvider.future);
      container
          .read(subtitleTranslationOverrideProvider.notifier)
          .setVisible(false);
      expect(container.read(subtitleTranslationVisibleProvider), isFalse);
      // 面板持久设置变化后,临时 override 让位给新设置。
      await container
          .read(transcriptPanelTranslationProvider.notifier)
          .setVisible(true);
      expect(container.read(subtitleTranslationOverrideProvider), isNull);
      expect(container.read(subtitleTranslationVisibleProvider), isTrue);
      // 覆盖字幕模式变化与面板开关彻底解耦,不再清 override。
      await container
          .read(captionOverlaySettingsProvider.notifier)
          .setMode(CaptionOverlayMode.original);
      expect(container.read(subtitleTranslationVisibleProvider), isTrue);
    },
  );
  testWidgets(
    'the 文 glyph toggles the list and the panel offers no dictation hint',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(_Captions.new),
          transcriptPanelTranslationProvider.overrideWith(_Panel.new),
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
            home: const Scaffold(
              body: Column(
                children: [
                  SubtitleDisplayControls(),
                  Expanded(child: Text('cue body')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(
        find.byTooltip(l10n.playerDictationShowHint),
        findsNothing,
        reason: 'the dictation hint affordance is gone for good',
      );
      expect(find.byType(SubtitleTranslationToggle), findsNothing);
      expect(
        tester.getTopLeft(find.text('cue body')).dy,
        0,
        reason: 'no action row means no reserved toolbar space',
      );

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
            home: const Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: SubtitleTranslationToggle(),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(
        const ValueKey('subtitle-rail-toggle-translation'),
      );
      expect(toggle, findsOneWidget);
      expect(find.text('文'), findsOneWidget);
      expect(
        tester.getCenter(find.text('文')),
        tester.getCenter(toggle),
        reason: 'the glyph is the whole toggle, centred in its pill',
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(container.read(subtitleTranslationVisibleProvider), isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(container.read(subtitleTranslationVisibleProvider), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
