import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_display_controls.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _FakePanelTranslation extends TranscriptPanelTranslation {
  _FakePanelTranslation(this.initial);

  final bool initial;

  @override
  Future<bool> build() async => initial;

  @override
  Future<void> setVisible(bool visible) async => state = AsyncData(visible);
}

class _FakeCaptions extends CaptionOverlaySettings {
  @override
  Future<CaptionOverlayMode> build() async => CaptionOverlayMode.both;

  @override
  Future<void> setMode(CaptionOverlayMode mode) async =>
      state = AsyncData(mode);
}

Widget _harness({required Widget child, List<Override> overrides = const []}) {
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

void main() {
  testWidgets('the translation toggle is one 文 glyph, not a mode switch', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        overrides: [
          transcriptPanelTranslationProvider.overrideWith(
            () => _FakePanelTranslation(false),
          ),
        ],
        child: const SizedBox(
          width: 420,
          child: Center(child: SubtitleTranslationToggle()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('文'), findsOneWidget);
    expect(find.byIcon(EnjoyIcons.translate), findsNothing);
    expect(find.text('Original'), findsNothing);
    expect(find.text('Bilingual'), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('tapping the glyph persists the list translation both ways', (
    tester,
  ) async {
    final prefs = _FakePanelTranslation(false);
    await tester.pumpWidget(
      _harness(
        overrides: [
          transcriptPanelTranslationProvider.overrideWith(() => prefs),
        ],
        child: const SizedBox(
          width: 420,
          child: Center(child: SubtitleTranslationToggle()),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('文'));
    await tester.pump();
    expect(prefs.state.value, isTrue);

    await tester.tap(find.text('文'));
    await tester.pump();
    expect(prefs.state.value, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('the full-translation row leaves the caption mode alone', (
    tester,
  ) async {
    final captions = _FakeCaptions();
    await tester.pumpWidget(
      _harness(
        overrides: [
          transcriptPanelTranslationProvider.overrideWith(
            () => _FakePanelTranslation(false),
          ),
          captionOverlaySettingsProvider.overrideWith(() => captions),
        ],
        child: const SizedBox(
          width: 420,
          child: SubtitleDisplayControls(
            translationAction: Text('Translate full video'),
          ),
        ),
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SubtitleDisplayControls)),
    );
    await container.read(captionOverlaySettingsProvider.future);

    await tester.tap(find.text('Translate full video'));
    await tester.pump();

    expect(
      container.read(captionOverlaySettingsProvider).value,
      CaptionOverlayMode.both,
    );
    expect(
      find.byKey(const ValueKey('subtitle-rail-toggle-translation')),
      findsNothing,
      reason: 'the glyph floats over the list, not in this row',
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
