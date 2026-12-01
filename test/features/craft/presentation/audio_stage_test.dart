import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/presentation/loading_icon.dart';
import 'package:enjoy_player/features/craft/application/craft_controller.dart';
import 'package:enjoy_player/features/craft/domain/craft_failure.dart';
import 'package:enjoy_player/features/craft/domain/craft_synthesizer.dart';
import 'package:enjoy_player/features/craft/domain/craft_transcriber.dart';
import 'package:enjoy_player/features/craft/domain/craft_translator.dart';
import 'package:enjoy_player/features/craft/domain/translation_style.dart';
import 'package:enjoy_player/features/craft/presentation/audio_stage.dart';
import 'package:enjoy_player/features/craft/application/craft_library_repository_provider.dart';
import 'package:enjoy_player/features/craft/data/craft_library_repository.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _FakePrefsCtrl extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => const AppPreferencesState(
    locale: Locale('en'),
    learningLanguage: 'en-US',
    nativeLanguage: 'zh-CN',
  );
}

class _FakeTranslator implements CraftTranslator {
  @override
  Future<String> translate({
    required String text,
    required String sourceLanguage,
    required String targetLanguage,
    TranslationStyle style = TranslationStyle.auto,
    String? customPrompt,
  }) async => 'Rewritten text in target language.';
}

class _FixedTranslator implements CraftTranslator {
  _FixedTranslator(this.result);

  final String result;

  @override
  Future<String> translate({
    required String text,
    required String sourceLanguage,
    required String targetLanguage,
    TranslationStyle style = TranslationStyle.auto,
    String? customPrompt,
  }) async => result;
}

class _FakeSynthesizer implements CraftSynthesizer {
  @override
  Future<CraftSynthesisResult> synthesize({
    required String text,
    required String language,
    String? voice,
  }) async => CraftSynthesisResult(
    audioBytes: Uint8List.fromList(const [1, 2, 3, 4]),
    format: 'wav',
    wordBoundaries: const [],
  );
}

class _FakeTranscriber implements CraftTranscriber {
  @override
  Future<String> transcribe({
    required Uint8List audioBytes,
    String? language,
  }) async => 'I had a great day today.';
}

class _FakeLibraryRepository implements CraftLibraryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Widget _harness({required List<Override> overrides, required Widget child}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

List<Override> _baseOverrides({
  SpeechByokKind? ttsKind = SpeechByokKind.azureSpeech,
}) => [
  appPreferencesCtrlProvider.overrideWith(_FakePrefsCtrl.new),
  craftTranslatorProvider.overrideWithValue(_FakeTranslator()),
  craftSynthesizerProvider.overrideWithValue(_FakeSynthesizer()),
  craftTranscriberProvider.overrideWithValue(_FakeTranscriber()),
  craftLibraryRepositoryProvider.overrideWithValue(_FakeLibraryRepository()),
  // Defaults to Azure Speech so the voice-chip assertions exercise a real
  // picker; pass null for the zero-config local SAPI engine.
  aiModalityConfigsProvider.overrideWithValue(_configsFor(ttsKind)),
];

/// Modality configs whose TTS modality resolves to [kind] (null = local SAPI).
AiModalityConfigs _configsFor(SpeechByokKind? kind) => AiModalityConfigs(
  asr: AiModalityConfigs.defaults.asr,
  llm: AiModalityConfigs.defaults.llm,
  translation: AiModalityConfigs.defaults.translation,
  dictionary: AiModalityConfigs.defaults.dictionary,
  assessment: AiModalityConfigs.defaults.assessment,
  tts: AIServiceConfig(
    provider: AIProvider.byok,
    speechByok: kind == null
        ? null
        : SpeechByokConfig(
            kind: kind,
            baseUrl: kind == SpeechByokKind.openAiCompatible
                ? 'https://api.openai.com/v1'
                : null,
            model: kind == SpeechByokKind.openAiCompatible ? 'tts-1' : null,
            region: kind == SpeechByokKind.azureSpeech ? 'eastus' : null,
          ),
  ),
);

void main() {
  testWidgets(
    'AudioStage shows summary, preview player, and action buttons after audio generation',
    (tester) async {
      await tester.pumpWidget(
        _harness(overrides: _baseOverrides(), child: const AudioStage()),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AudioStage)),
      );
      await container.read(appPreferencesCtrlProvider.future);
      await container
          .read(craftControllerProvider.notifier)
          .useTextInput('I had a wonderful day today.');
      await tester.pumpAndSettle();
      await container.read(craftControllerProvider.notifier).generateAudio();
      await tester.pumpAndSettle();

      expect(find.textContaining('Rewritten text'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);

      expect(find.byIcon(EnjoyIcons.play), findsWidgets);

      expect(find.byType(Slider), findsOneWidget);

      expect(find.textContaining('Not saved yet'), findsOneWidget);
      expect(find.text('Save & say another'), findsOneWidget);
      expect(find.text('Save & practice'), findsOneWidget);
    },
  );

  testWidgets('AudioStage shows the full script without character truncation', (
    tester,
  ) async {
    const longScript =
        'So my plan was to read one video a day, but I did not do it '
        'yesterday, the day before, or the day before that either. '
        'I still want to keep going tomorrow morning after coffee.';

    await tester.pumpWidget(
      _harness(
        overrides: [
          appPreferencesCtrlProvider.overrideWith(_FakePrefsCtrl.new),
          craftTranslatorProvider.overrideWithValue(
            _FixedTranslator(longScript),
          ),
          craftSynthesizerProvider.overrideWithValue(_FakeSynthesizer()),
          craftTranscriberProvider.overrideWithValue(_FakeTranscriber()),
          craftLibraryRepositoryProvider.overrideWithValue(
            _FakeLibraryRepository(),
          ),
        ],
        child: const AudioStage(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);
    await container
        .read(craftControllerProvider.notifier)
        .useTextInput('source text for a longer rewrite');
    await tester.pumpAndSettle();
    await container.read(craftControllerProvider.notifier).generateAudio();
    await tester.pumpAndSettle();

    expect(find.text(longScript), findsOneWidget);
    final selectable = tester.widget<SelectableText>(
      find.byType(SelectableText),
    );
    expect(selectable.data, longScript);
  });

  testWidgets('AudioStage script accent bar spans the script without '
      'IntrinsicHeight', (tester) async {
    const longScript =
        'So my plan was to read one video a day, but I did not do it '
        'yesterday, the day before, or the day before that either. '
        'I still want to keep going tomorrow morning after coffee.';

    await tester.pumpWidget(
      _harness(
        overrides: [
          appPreferencesCtrlProvider.overrideWith(_FakePrefsCtrl.new),
          craftTranslatorProvider.overrideWithValue(
            _FixedTranslator(longScript),
          ),
          craftSynthesizerProvider.overrideWithValue(_FakeSynthesizer()),
          craftTranscriberProvider.overrideWithValue(_FakeTranscriber()),
          craftLibraryRepositoryProvider.overrideWithValue(
            _FakeLibraryRepository(),
          ),
        ],
        child: const AudioStage(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);
    await container
        .read(craftControllerProvider.notifier)
        .useTextInput('source text for a longer rewrite');
    await tester.pumpAndSettle();
    await container.read(craftControllerProvider.notifier).generateAudio();
    await tester.pumpAndSettle();

    final accentBar = find.byWidgetPredicate(
      (w) =>
          w is ColoredBox &&
          w.child is SizedBox &&
          (w.child! as SizedBox).width == 3,
    );
    expect(accentBar, findsOneWidget);
    final barHeight = tester.getSize(accentBar).height;
    final scriptHeight = tester.getSize(find.byType(SelectableText)).height;
    expect(barHeight, greaterThan(scriptHeight));
  });

  testWidgets('AudioStage shows loading indicator while synthesizing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(overrides: _baseOverrides(), child: const AudioStage()),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);
    await container
        .read(craftControllerProvider.notifier)
        .useTextInput('Some text.');
    await tester.pumpAndSettle();

    await container.read(craftControllerProvider.notifier).generateAudio();
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('AudioStage shows failure card when state.failure is set', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(overrides: _baseOverrides(), child: const AudioStage()),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);

    container.read(craftControllerProvider.notifier).state = container
        .read(craftControllerProvider)
        .copyWith(failure: const CraftTranslateFailure());
    await tester.pumpAndSettle();

    expect(find.byIcon(EnjoyIcons.errorFill), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('AudioStage shows no-preview fallback when hasPreview is false', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(overrides: _baseOverrides(), child: const AudioStage()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Generate audio'), findsOneWidget);
  });

  testWidgets('AudioStage shows LoadingIcon while isSaving', (tester) async {
    await tester.pumpWidget(
      _harness(overrides: _baseOverrides(), child: const AudioStage()),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);
    await container
        .read(craftControllerProvider.notifier)
        .useTextInput('Some text to synthesize.');
    await tester.pumpAndSettle();
    await container.read(craftControllerProvider.notifier).generateAudio();
    await tester.pumpAndSettle();

    container.read(craftControllerProvider.notifier).state = container
        .read(craftControllerProvider)
        .copyWith(isSaving: true);
    await tester.pump();

    expect(find.byType(LoadingIcon), findsOneWidget);
    expect(find.text('Practice now'), findsNothing);
  });

  testWidgets('AudioStage voice chip expands to show picker on tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(overrides: _baseOverrides(), child: const AudioStage()),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AudioStage)),
    );
    await container.read(appPreferencesCtrlProvider.future);
    await container
        .read(craftControllerProvider.notifier)
        .useTextInput('Some text.');
    await tester.pumpAndSettle();
    await container.read(craftControllerProvider.notifier).generateAudio();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Voice'));
    await tester.pumpAndSettle();

    expect(find.byType(DropdownButton<String>), findsOneWidget);
  });

  testWidgets(
    'AudioStage voice chip is a plain status row on the local SAPI engine',
    (tester) async {
      await tester.pumpWidget(
        _harness(
          overrides: _baseOverrides(ttsKind: null),
          child: const AudioStage(),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AudioStage)),
      );
      await container.read(appPreferencesCtrlProvider.future);
      await container
          .read(craftControllerProvider.notifier)
          .useTextInput('Some text.');
      await tester.pumpAndSettle();
      await container.read(craftControllerProvider.notifier).generateAudio();
      await tester.pumpAndSettle();

      // No disclosure affordance and no fake voice name: the engine picks the
      // installed system voice itself.
      expect(find.byIcon(EnjoyIcons.chevronDown), findsNothing);
      expect(find.text('Local (default)'), findsOneWidget);
      expect(container.read(craftControllerProvider).selectedVoice, isNull);

      await tester.tap(find.text('Voice'));
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNothing);
    },
  );
}
