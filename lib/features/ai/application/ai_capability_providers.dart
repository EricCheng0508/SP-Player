import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:enjoy_player/data/api/api_client_provider.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_asr_azure_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_asr_openai_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_assessment_azure_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_contextual_translation_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_dictionary_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_llm_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_line_explanation_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_tts_azure_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_tts_openai_capability.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_translation_capability.dart';
import 'package:enjoy_player/features/ai/data/local/local_assessment_capability.dart';
import 'package:enjoy_player/features/ai/data/local/local_tts_capability.dart';
import 'package:enjoy_player/features/ai/data/local_subgen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/stub_ai_capabilities.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/asr_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/assessment_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/contextual_translation_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/dictionary_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/line_explanation_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/translation_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/tts_capability.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';

part 'ai_capability_providers.g.dart';

AsrCapability resolveAsrCapability(Ref ref, AIServiceConfig config) {
  switch (config.provider) {
    case AIProvider.byok:
      final speechByok = config.speechByok;
      if (speechByok == null) {
        // Offline subtitles are Whisper large-v3-turbo only. The Qwen path was
        // dropped after measuring the result: its 60 s chunks are treated as
        // one sentence each, so every subtitle line became a 60 s paragraph
        // (see asr_segmentation_quality_test). When the components are missing
        // the capability answers with an actionable install message instead of
        // silently degrading to a worse engine.
        return LocalSubgenAsrCapability(
          httpClient: ref.read(httpClientProvider),
        );
      }
      return switch (speechByok.kind) {
        SpeechByokKind.openAiCompatible => ByokAsrOpenAiCapability(
          config: speechByok,
          secrets: ref.read(byokSecretStoreProvider),
          httpClient: ref.read(httpClientProvider),
        ),
        SpeechByokKind.azureSpeech => ByokAsrAzureCapability(
          config: speechByok,
          secrets: ref.read(byokSecretStoreProvider),
        ),
      };
  }
}

LlmCapability resolveLlmCapability(Ref ref, AIServiceConfig config) {
  switch (config.provider) {
    case AIProvider.byok:
      final llmByok = config.llmByok;
      if (llmByok == null) return const ByokNotConfiguredLlmCapability();
      return ByokLlmCapability(llmByok, ref.read(byokSecretStoreProvider));
  }
}

TranslationCapability resolveTranslationCapability(
  Ref ref,
  AIServiceConfig config,
) {
  switch (config.provider) {
    case AIProvider.byok:
      return ByokTranslationCapability(resolveLlmCapability(ref, config));
  }
}

/// The effective configuration shared by batch and line translation.
AIServiceConfig translationConfigOf(AiModalityConfigs configs) =>
    configs.translation.llmByok == null && configs.llm.llmByok != null
    ? configs.llm
    : configs.translation;

/// Whether the active translation endpoint is the managed local llama-server
/// (TranslateGemma) rather than a cloud profile.
bool isLocalTranslationConfig(AIServiceConfig config) {
  final baseUrl = config.llmByok?.baseUrl;
  return baseUrl != null && isLocalLlmEndpoint(baseUrl);
}

DictionaryCapability resolveDictionaryCapability(
  Ref ref,
  AIServiceConfig config,
) {
  switch (config.provider) {
    case AIProvider.byok:
      return ByokDictionaryCapability(resolveLlmCapability(ref, config));
  }
}

ContextualTranslationCapability resolveContextualTranslationCapability(
  Ref ref,
  AIServiceConfig config,
) {
  switch (config.provider) {
    case AIProvider.byok:
      return ByokContextualTranslationCapability(
        resolveLlmCapability(ref, config),
      );
  }
}

TtsCapability resolveTtsCapability(Ref ref, AIServiceConfig config) {
  switch (config.provider) {
    case AIProvider.byok:
      final speechByok = config.speechByok;
      if (speechByok == null) {
        // 本地版：TTS 未配置时默认走 Windows SAPI 本地合成，零配置可用；
        // 配置了 Azure / OpenAI 兼容语音的用户仍以配置为准。
        return const LocalTtsCapability();
      }
      return switch (speechByok.kind) {
        SpeechByokKind.openAiCompatible => ByokTtsOpenAiCapability(
          config: speechByok,
          secrets: ref.read(byokSecretStoreProvider),
          httpClient: ref.read(httpClientProvider),
        ),
        SpeechByokKind.azureSpeech => ByokTtsAzureCapability(
          config: speechByok,
          secrets: ref.read(byokSecretStoreProvider),
        ),
      };
  }
}

AssessmentCapability resolveAssessmentCapability(
  Ref ref,
  AIServiceConfig config,
) {
  switch (config.provider) {
    case AIProvider.byok:
      final speechByok = config.speechByok;
      if (speechByok == null) {
        // 本地版：发音评分未配置 Azure 时默认走本地评估
        // (faster-whisper 识别 + 单词对齐算分)，零配置可用；
        // 配置了 Azure 的用户仍以配置为准(音素级诊断)。
        return LocalAssessmentCapability(
          httpClient: ref.read(httpClientProvider),
        );
      }
      return ByokAssessmentAzureCapability(
        config: speechByok,
        secrets: ref.read(byokSecretStoreProvider),
      );
  }
}

@Riverpod(keepAlive: true)
AiModalityConfigs aiModalityConfigs(Ref ref) {
  return ref.watch(aiModalityConfigCtrlProvider);
}

@Riverpod(keepAlive: true)
AsrCapability asrCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return resolveAsrCapability(ref, c.asr);
}

@Riverpod(keepAlive: true)
LlmCapability llmCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return resolveLlmCapability(ref, c.llm);
}

@Riverpod(keepAlive: true)
TranslationCapability translationCapability(Ref ref) {
  final config = translationConfigOf(ref.watch(aiModalityConfigsProvider));
  return resolveTranslationCapability(ref, config);
}

@Riverpod(keepAlive: true)
DictionaryCapability dictionaryCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  final config = c.dictionary.llmByok == null && c.llm.llmByok != null
      ? c.llm
      : c.dictionary;
  return resolveDictionaryCapability(ref, config);
}

@Riverpod(keepAlive: true)
ContextualTranslationCapability contextualTranslationCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return resolveContextualTranslationCapability(ref, c.llm);
}

@Riverpod(keepAlive: true)
LineExplanationCapability lineExplanationCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return ByokLineExplanationCapability(resolveLlmCapability(ref, c.llm));
}

@Riverpod(keepAlive: true)
TtsCapability ttsCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return resolveTtsCapability(ref, c.tts);
}

@Riverpod(keepAlive: true)
AssessmentCapability assessmentCapability(Ref ref) {
  final c = ref.watch(aiModalityConfigsProvider);
  return resolveAssessmentCapability(ref, c.assessment);
}
