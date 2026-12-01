import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/presentation/widgets/fullscreen_transport_bar.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeCaptionSettings extends CaptionOverlaySettings {
  _FakeCaptionSettings(this.initial);

  final CaptionOverlayMode initial;

  @override
  Future<CaptionOverlayMode> build() async => initial;

  @override
  Future<void> setMode(CaptionOverlayMode mode) async =>
      state = AsyncData(mode);
}

class _BlurOn extends TranscriptBlurMode {
  @override
  bool build() => true;
}

Widget _harness({
  required Widget child,
  required CaptionOverlayMode mode,
  TranscriptBlurMode Function()? blur,
}) {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF003366));
  return ProviderScope(
    overrides: [
      captionOverlaySettingsProvider.overrideWith(
        () => _FakeCaptionSettings(mode),
      ),
      if (blur != null) transcriptBlurModeProvider.overrideWith(blur),
    ],
    child: MaterialApp(
      theme: ThemeData(
        colorScheme: scheme,
        extensions: [EnjoyThemeTokens.build(scheme)],
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: child),
      ),
    ),
  );
}

void main() {
  const ccKey = ValueKey('fullscreen-captions-cycle');

  testWidgets('fullscreen CC cycles the on-video caption mode', (tester) async {
    await tester.pumpWidget(
      _harness(
        mode: CaptionOverlayMode.off,
        child: const FullscreenCaptionsCycleButton(),
      ),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byKey(ccKey)),
    );

    await tester.tap(find.byKey(ccKey));
    await tester.pump();
    expect(
      container.read(captionOverlaySettingsProvider).value,
      CaptionOverlayMode.original,
    );

    await tester.tap(find.byKey(ccKey));
    await tester.pump();
    expect(
      container.read(captionOverlaySettingsProvider).value,
      CaptionOverlayMode.both,
    );

    await tester.tap(find.byKey(ccKey));
    await tester.pump();
    expect(
      container.read(captionOverlaySettingsProvider).value,
      CaptionOverlayMode.off,
    );
  });

  testWidgets('fullscreen CC dims and stops cycling while dictating', (
    tester,
  ) async {
    final settings = _FakeCaptionSettings(CaptionOverlayMode.both);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(() => settings),
          transcriptBlurModeProvider.overrideWith(_BlurOn.new),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: Center(child: FullscreenCaptionsCycleButton()),
          ),
        ),
      ),
    );
    await tester.pump();

    final cc = find.byKey(ccKey);
    expect(tester.widget<EnjoyPressable>(cc).onTap, isNull);
    await tester.tap(cc);
    await tester.pump();
    expect(settings.state.value, CaptionOverlayMode.both);
  });

  testWidgets('fullscreen CC tooltip names the current and next mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        mode: CaptionOverlayMode.original,
        child: const FullscreenCaptionsCycleButton(),
      ),
    );
    await tester.pump();

    final l10n = AppLocalizations.of(tester.element(find.byKey(ccKey)))!;
    expect(
      find.byTooltip(
        l10n.playerCaptionsCycleHint(
          l10n.subtitlesCaptionModeOriginal,
          l10n.subtitlesCaptionModeBoth,
        ),
      ),
      findsOneWidget,
    );
  });
}
