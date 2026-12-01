import 'package:ai_sdk_openai_compatible/ai_sdk_openai_compatible.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/data/byok/byok_llm_model_factory.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';

void main() {
  test(
    'builds the OpenAI-compatible model directly so its socket has timeouts',
    () {
      // Going through `OpenAIProvider` cannot supply a clientFactory, and the
      // ai_sdk default client sets no connect/receive timeout: a hung endpoint
      // then left the request future pending forever (craft stuck on「改写中」,
      // batch translation never finishing, cancel doing nothing).
      final model = createByokLanguageModel(
        config: const LlmByokConfig(
          apiSpec: LlmApiSpec.openAiCompatible,
          baseUrl: 'http://127.0.0.1:8760/v1',
          model: 'local-model',
        ),
        apiKey: 'local',
      );

      expect(model, isA<OpenAICompatibleChatLanguageModel>());
      expect(model.provider, 'openai');
    },
  );
}
