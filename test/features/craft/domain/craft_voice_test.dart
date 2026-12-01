import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/craft/application/craft_voice_provider.dart';
import 'package:enjoy_player/features/craft/domain/craft_voice.dart';

void main() {
  group('craftTtsEngineFor', () {
    test('no speech BYOK config resolves to the local SAPI engine', () {
      expect(craftTtsEngineFor(null), CraftTtsEngine.localSystem);
    });

    test('Azure Speech resolves to the Azure Neural engine', () {
      expect(
        craftTtsEngineFor(
          const SpeechByokConfig(
            kind: SpeechByokKind.azureSpeech,
            region: 'eastus',
          ),
        ),
        CraftTtsEngine.azureNeural,
      );
    });

    test('OpenAI-compatible speech resolves to the OpenAI speech engine', () {
      expect(
        craftTtsEngineFor(
          const SpeechByokConfig(
            kind: SpeechByokKind.openAiCompatible,
            baseUrl: 'https://api.openai.com/v1',
            model: 'tts-1',
          ),
        ),
        CraftTtsEngine.openAiSpeech,
      );
    });
  });

  group('local SAPI engine', () {
    const catalog = CraftVoiceCatalog(CraftTtsEngine.localSystem);

    test('offers no voice selection at all', () {
      expect(catalog.supportsVoiceSelection, isFalse);
      expect(catalog.optionsFor('en-US'), isEmpty);
      expect(catalog.defaultVoiceFor('en-US'), isNull);
      expect(catalog.isSelectable('en-US-JennyNeural', 'en-US'), isFalse);
      expect(catalog.acceptsVoice('en-US-JennyNeural'), isFalse);
    });

    test('sends no voice id, even when one was remembered', () {
      // The regression this guards: a remembered Azure id must never reach an
      // engine that ignores voice, nor be shown as the current pick.
      expect(
        catalog.effectiveVoice(
          language: 'en-US',
          selected: 'en-US-JennyNeural',
        ),
        isNull,
      );
    });
  });

  group('Azure Neural engine', () {
    const catalog = CraftVoiceCatalog(CraftTtsEngine.azureNeural);

    test('offers the Azure catalog filtered by language', () {
      expect(catalog.supportsVoiceSelection, isTrue);
      final en = catalog.optionsFor('en-US');
      expect(en.map((o) => o.id), contains('en-US-JennyNeural'));
      expect(en.every((o) => o.id.startsWith('en-')), isTrue);
      expect(catalog.optionsFor('xx-XX'), isEmpty);
    });

    test('defaults to the first female voice for the language', () {
      expect(catalog.defaultVoiceFor('en-US'), 'en-US-JennyNeural');
      expect(catalog.defaultVoiceFor('ja-JP'), 'ja-JP-NanamiNeural');
      expect(catalog.defaultVoiceFor('xx-XX'), isNull);
    });

    test('forwards a valid pick and replaces a foreign one', () {
      expect(
        catalog.effectiveVoice(language: 'en-US', selected: 'en-US-GuyNeural'),
        'en-US-GuyNeural',
      );
      // OpenAI names are not Azure voices.
      expect(
        catalog.effectiveVoice(language: 'en-US', selected: 'alloy'),
        'en-US-JennyNeural',
      );
      // A voice for another language falls back to this language's default.
      expect(
        catalog.effectiveVoice(
          language: 'en-US',
          selected: 'zh-CN-XiaoxiaoNeural',
        ),
        'en-US-JennyNeural',
      );
    });

    test('accepts any catalog id regardless of language', () {
      expect(catalog.acceptsVoice('zh-CN-XiaoxiaoNeural'), isTrue);
      expect(catalog.acceptsVoice('alloy'), isFalse);
      expect(catalog.acceptsVoice(null), isFalse);
    });
  });

  group('OpenAI speech engine', () {
    const catalog = CraftVoiceCatalog(CraftTtsEngine.openAiSpeech);

    test('offers the OpenAI speech voice names for every language', () {
      expect(catalog.supportsVoiceSelection, isTrue);
      expect(catalog.optionsFor('en-US').map((o) => o.id), [
        'alloy',
        'echo',
        'fable',
        'onyx',
        'nova',
        'shimmer',
      ]);
      expect(catalog.optionsFor('zh-CN').length, kOpenAiSpeechVoices.length);
      expect(catalog.defaultVoiceFor('zh-CN'), kOpenAiDefaultVoice);
    });

    test('replaces an Azure id with the OpenAI default', () {
      expect(
        catalog.effectiveVoice(
          language: 'en-US',
          selected: 'en-US-JennyNeural',
        ),
        'alloy',
      );
      expect(
        catalog.effectiveVoice(language: 'en-US', selected: 'nova'),
        'nova',
      );
    });

    test('accepts only OpenAI speech ids', () {
      expect(catalog.acceptsVoice('shimmer'), isTrue);
      expect(catalog.acceptsVoice('en-US-JennyNeural'), isFalse);
    });
  });

  group('craftVoiceLabelFor', () {
    test('labels ids from both catalogs and falls back to the id', () {
      expect(craftVoiceLabelFor('en-US-JennyNeural'), 'Jenny (US, Female)');
      expect(craftVoiceLabelFor('alloy'), 'Alloy');
      expect(craftVoiceLabelFor('custom-id'), 'custom-id');
      expect(craftVoiceLabelFor(null), isNull);
      expect(craftVoiceLabelFor(''), isNull);
    });
  });
}
