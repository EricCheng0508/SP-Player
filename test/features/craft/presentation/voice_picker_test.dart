import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/craft/presentation/voice_picker.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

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

Widget _harness({
  required SpeechByokKind? ttsKind,
  required String language,
  String? selectedVoice,
  void Function(String)? onChanged,
}) {
  return ProviderScope(
    overrides: [
      aiModalityConfigsProvider.overrideWithValue(_configsFor(ttsKind)),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: VoicePicker(
          language: language,
          selectedVoice: selectedVoice,
          onChanged: onChanged ?? (_) {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'VoicePicker does not assert when selectedVoice is for another language',
    (tester) async {
      await tester.pumpWidget(
        _harness(
          ttsKind: SpeechByokKind.azureSpeech,
          language: 'en-US',
          selectedVoice: 'zh-CN-XiaoxiaoNeural',
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(DropdownButton<String>), findsOneWidget);
    },
  );

  testWidgets(
    'local SAPI engine hides the dropdown and shows the local state',
    (tester) async {
      await tester.pumpWidget(
        _harness(
          ttsKind: null,
          language: 'en-US',
          selectedVoice: 'en-US-JennyNeural',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DropdownButton<String>), findsNothing);
      expect(find.text('Local (default)'), findsOneWidget);
      // No fake catalog label leaks through on the engine that ignores ids.
      expect(find.textContaining('Jenny'), findsNothing);
    },
  );

  testWidgets('OpenAI-compatible engine offers the OpenAI speech voices', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(ttsKind: SpeechByokKind.openAiCompatible, language: 'en-US'),
    );
    await tester.pumpAndSettle();

    final dropdown = tester.widget<DropdownButton<String>>(
      find.byType(DropdownButton<String>),
    );
    expect(dropdown.items!.map((i) => i.value), [
      'alloy',
      'echo',
      'fable',
      'onyx',
      'nova',
      'shimmer',
    ]);
    expect(find.textContaining('Jenny'), findsNothing);
  });

  testWidgets('Azure engine offers the Azure Neural voices for the language', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(ttsKind: SpeechByokKind.azureSpeech, language: 'ja-JP'),
    );
    await tester.pumpAndSettle();

    final dropdown = tester.widget<DropdownButton<String>>(
      find.byType(DropdownButton<String>),
    );
    final values = dropdown.items!.map((i) => i.value).toList();
    expect(values, contains('ja-JP-NanamiNeural'));
    expect(values.every((v) => v!.startsWith('ja-')), isTrue);
  });

  testWidgets('an unselectable remembered voice does not assert', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        ttsKind: SpeechByokKind.openAiCompatible,
        language: 'en-US',
        selectedVoice: 'en-US-JennyNeural',
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final dropdown = tester.widget<DropdownButton<String>>(
      find.byType(DropdownButton<String>),
    );
    expect(dropdown.value, isNull);
  });
}
