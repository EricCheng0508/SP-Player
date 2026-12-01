import 'package:ai_sdk_anthropic/ai_sdk_anthropic.dart';
import 'package:ai_sdk_google/ai_sdk_google.dart';
import 'package:ai_sdk_openai_compatible/ai_sdk_openai_compatible.dart';
import 'package:ai_sdk_provider/ai_sdk_provider.dart';
import 'package:dio/dio.dart';

import 'package:enjoy_player/core/validation/byok_http.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';

export 'package:enjoy_player/core/validation/byok_http.dart'
    show normalizeByokBaseUrl;

/// Socket boundaries for every OpenAI-compatible LLM call.
///
/// The provider's default client (ai_sdk's `defaultClientFactory`) sets no
/// timeouts at all, so a half-open socket or a server that stopped answering
/// left the request future pending forever. Nothing above it could react: the
/// craft rewrite stayed on「改写中」with its buttons disabled, batch translation
/// never finished, and a cancelled run could not be unblocked. Bounding the
/// socket makes a hang surface as a normal error the callers already map.
const kLlmConnectTimeout = Duration(seconds: 10);
const kLlmSendTimeout = Duration(seconds: 30);

/// Cloud replies stream their first token quickly; two minutes covers a long
/// reasoning completion without ever waiting forever.
const kLlmReceiveTimeout = Duration(seconds: 120);

/// A local llama-server loads a multi-gigabyte GGUF on the first call, so its
/// first byte can take far longer than a cloud endpoint — but it still needs a
/// ceiling, otherwise a crashed server hangs the UI indefinitely.
const kLocalLlmReceiveTimeout = Duration(minutes: 3);

Dio _buildLlmDio({
  required String baseUrl,
  required Map<String, String> headers,
  required Duration receiveTimeout,
}) {
  return Dio(
    BaseOptions(
      baseUrl: baseUrl,
      headers: {'Content-Type': 'application/json', ...headers},
      responseType: ResponseType.json,
      connectTimeout: kLlmConnectTimeout,
      sendTimeout: kLlmSendTimeout,
      receiveTimeout: receiveTimeout,
    ),
  );
}

/// Builds an [LanguageModelV3] for BYOK LLM calls from persisted config + key.
LanguageModelV3 createByokLanguageModel({
  required LlmByokConfig config,
  required String apiKey,
}) {
  final baseUrl = normalizeByokBaseUrl(config.baseUrl);
  return switch (config.apiSpec) {
    // Built directly on the shared OpenAI-compatible model so the HTTP client
    // can carry timeouts; `OpenAIProvider` does not expose its clientFactory.
    LlmApiSpec.openAiCompatible => OpenAICompatibleChatLanguageModel(
      modelId: config.model,
      config: OpenAICompatibleConfig(
        provider: 'openai',
        baseUrl: baseUrl,
        headers: () => {'Authorization': 'Bearer $apiKey'},
        clientFactory: ({required baseUrl, required headers}) => _buildLlmDio(
          baseUrl: baseUrl,
          headers: headers,
          receiveTimeout: isLocalLlmEndpoint(baseUrl)
              ? kLocalLlmReceiveTimeout
              : kLlmReceiveTimeout,
        ),
      ),
    ),
    LlmApiSpec.anthropicCompatible => AnthropicProvider(
      apiKey: apiKey,
      baseUrl: baseUrl,
    )(config.model),
    LlmApiSpec.googleCompatible => GoogleGenerativeAIProvider(
      apiKey: apiKey,
      baseUrl: baseUrl,
    )(config.model),
  };
}
