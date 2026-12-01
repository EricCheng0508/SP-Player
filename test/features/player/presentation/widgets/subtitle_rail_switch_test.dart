import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/features/player/presentation/widgets/subtitle_rail.dart';
import 'package:enjoy_player/features/transcript/application/subtitle_translation_visibility.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _FakePanelTranslation extends TranscriptPanelTranslation {
  _FakePanelTranslation(this.initial);

  final bool initial;

  @override
  Future<bool> build() async => initial;

  @override
  Future<void> setVisible(bool visible) async => state = AsyncData(visible);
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
  testWidgets('rail caption switch splits the rail into two equal halves', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        overrides: [
          transcriptPanelTranslationProvider.overrideWith(
            () => _FakePanelTranslation(false),
          ),
        ],
        child: const SizedBox(width: 420, child: SubtitleRailCaptionSwitch()),
      ),
    );
    await tester.pump();

    final original = tester.getRect(find.text('Original'));
    final bilingual = tester.getRect(find.text('Bilingual'));
    final control = tester.getRect(find.byType(EnjoySegmentedControl<bool>));

    // The control spans the rail (minus its 14 px side padding) instead of
    // the old fixed 168 px strip pinned to the left.
    expect(control.width, closeTo(420 - 28, 1));
    // Each label is centred in its own half.
    expect(
      bilingual.center.dx - original.center.dx,
      closeTo(control.width / 2, 4),
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('tapping the second half persists bilingual', (tester) async {
    final prefs = _FakePanelTranslation(false);
    await tester.pumpWidget(
      _harness(
        overrides: [
          transcriptPanelTranslationProvider.overrideWith(() => prefs),
        ],
        child: const SizedBox(width: 420, child: SubtitleRailCaptionSwitch()),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Bilingual'));
    await tester.pump();

    expect(prefs.state.value, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
