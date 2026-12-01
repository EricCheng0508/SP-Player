import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_captions_pip.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';

/// In-memory caption mode: the real notifier writes to Drift.
class _FakeCaptionSettings extends CaptionOverlaySettings {
  _FakeCaptionSettings(this.initial);

  final CaptionOverlayMode initial;

  @override
  Future<CaptionOverlayMode> build() async => initial;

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
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('nextCaptionOverlayMode', () {
    test('cycles off → original → bilingual → off', () {
      expect(
        nextCaptionOverlayMode(CaptionOverlayMode.off),
        CaptionOverlayMode.original,
      );
      expect(
        nextCaptionOverlayMode(CaptionOverlayMode.original),
        CaptionOverlayMode.both,
      );
      expect(
        nextCaptionOverlayMode(CaptionOverlayMode.both),
        CaptionOverlayMode.off,
      );
    });

    test('folds translation-only into bilingual', () {
      expect(
        nextCaptionOverlayMode(CaptionOverlayMode.translation),
        CaptionOverlayMode.both,
      );
    });
  });

  testWidgets('CC button shows the current mode in its tooltip', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(
            () => _FakeCaptionSettings(CaptionOverlayMode.off),
          ),
        ],
        child: const DockCaptionsCycleButton(),
      ),
    );
    await tester.pump();

    final l10n = AppLocalizations.of(
      tester.element(find.byType(DockCaptionsCycleButton)),
    )!;
    expect(
      find.byTooltip(
        l10n.playerCaptionsCycleHint(
          l10n.subtitlesCaptionModeOff,
          l10n.subtitlesCaptionModeOriginal,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('tapping CC advances the persisted mode', (tester) async {
    final settings = _FakeCaptionSettings(CaptionOverlayMode.original);
    await tester.pumpWidget(
      _harness(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(() => settings),
        ],
        child: const DockCaptionsCycleButton(),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('dock-captions-cycle')));
    await tester.pump();

    expect(settings.state.value, CaptionOverlayMode.both);
  });

  testWidgets('Dictate disables CC without writing the saved mode', (
    tester,
  ) async {
    final settings = _FakeCaptionSettings(CaptionOverlayMode.both);
    await tester.pumpWidget(
      _harness(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(() => settings),
        ],
        child: const DockCaptionsCycleButton(),
      ),
    );
    await tester.pump();
    final cc = find.byKey(const ValueKey('dock-captions-cycle'));
    final blur = ProviderScope.containerOf(
      tester.element(cc),
    ).read(transcriptBlurModeProvider.notifier);
    blur.activate();
    await tester.pump();
    expect(tester.widget<EnjoyPressable>(cc).onTap, isNull);
    await tester.tap(cc);
    expect(settings.state.value, CaptionOverlayMode.both);
    blur.deactivate();
    await tester.pump();
    expect(tester.widget<EnjoyPressable>(cc).onTap, isNotNull);
  });

  testWidgets('PiP button toggles the floating card state', (tester) async {
    await tester.pumpWidget(
      _harness(
        overrides: [
          captionOverlaySettingsProvider.overrideWith(
            () => _FakeCaptionSettings(CaptionOverlayMode.off),
          ),
        ],
        child: const DockPipButton(),
      ),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(DockPipButton)),
    );
    expect(container.read(playerPipActiveProvider), isFalse);

    await tester.tap(find.byKey(const ValueKey('dock-pip')));
    await tester.pump();
    expect(container.read(playerPipActiveProvider), isTrue);

    await tester.tap(find.byKey(const ValueKey('dock-pip')));
    await tester.pump();
    expect(container.read(playerPipActiveProvider), isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
