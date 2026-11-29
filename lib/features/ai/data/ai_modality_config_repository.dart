import 'package:enjoy_player/core/validation/byok_http.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';

class AiModalityConfigRepository {
  AiModalityConfigRepository(this._db, this._secrets, this._validator);

  final AppDatabase _db;
  final ByokSecretStoreBase _secrets;
  final ByokConfigValidator _validator;
  Future<void> _mutations = Future.value();

  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _mutations.then((_) => action());
    _mutations = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  Future<AiModalityConfigs> load() async {
    try {
      final map = await _db.settingsDao.readSetting(
        SettingsKeys.aiModalityConfigsV1,
      );
      return map == null ? AiModalityConfigs.defaults : _decodeSnapshot(map);
    } catch (_) {
      return AiModalityConfigs.defaults;
    }
  }

  Future<ByokValidationResult> saveModality({
    required ModalityKind modality,
    required AIServiceConfig config,
    String? apiKey,
  }) => _serialize(() async {
    final current = await load();
    final hasExisting = await _secrets.hasApiKey(modality);
    final llm = config.llmByok;
    final owner = _remoteLlm(current.llm.llmByok) ?? current.retainedCloudLlm;
    final reusable =
        modality != ModalityKind.llm ||
        llm == null ||
        isLocalLlmEndpoint(llm.baseUrl) ||
        owner != null &&
            normalizeByokBaseUrl(owner.baseUrl) ==
                normalizeByokBaseUrl(llm.baseUrl);
    final validation = _validator.validate(
      modality: modality,
      config: config,
      hasExistingApiKey: hasExisting && reusable,
      apiKey: apiKey,
    );
    if (!validation.isValid) return validation;
    final typedKey = apiKey?.trim();
    if (typedKey != null && typedKey.isNotEmpty) {
      await _secrets.writeApiKey(modality, typedKey);
    }
    final updated = _withModality(
      current,
      modality,
      config,
      forgetCloudLlm:
          modality == ModalityKind.llm &&
          llm != null &&
          isLocalLlmEndpoint(llm.baseUrl) &&
          typedKey != null &&
          typedKey.isNotEmpty,
    );
    await _persist(updated);
    return const ByokValidationResult.valid();
  });

  Future<void> removeByok(ModalityKind modality) => _serialize(() async {
    final current = await load();
    await _secrets.deleteApiKey(modality);
    await _persist(
      _withModality(current, modality, _clearedConfigFor(modality)),
    );
  });

  Future<bool> hasApiKey(ModalityKind modality) => _secrets.hasApiKey(modality);

  AIServiceConfig _clearedConfigFor(ModalityKind modality) =>
      const AIServiceConfig(provider: AIProvider.byok);

  LlmByokConfig? _remoteLlm(LlmByokConfig? config) =>
      config != null && !isLocalLlmEndpoint(config.baseUrl) ? config : null;

  AiModalityConfigs _withModality(
    AiModalityConfigs configs,
    ModalityKind modality,
    AIServiceConfig config, {
    bool forgetCloudLlm = false,
  }) {
    final llm = modality == ModalityKind.llm ? config : configs.llm;
    final retained = modality != ModalityKind.llm
        ? configs.retainedCloudLlm
        : forgetCloudLlm || llm.llmByok == null
        ? null
        : _remoteLlm(llm.llmByok) ??
              _remoteLlm(configs.llm.llmByok) ??
              configs.retainedCloudLlm;
    return AiModalityConfigs(
      llm: llm,
      retainedCloudLlm: retained,
      asr: modality == ModalityKind.asr ? config : configs.asr,
      tts: modality == ModalityKind.tts ? config : configs.tts,
      assessment: modality == ModalityKind.assessment
          ? config
          : configs.assessment,
      translation: llm,
      dictionary: llm,
    );
  }

  Future<void> _persist(AiModalityConfigs configs) => _db.settingsDao
      .writeSetting(SettingsKeys.aiModalityConfigsV1, _encodeSnapshot(configs));

  Map<String, dynamic> _encodeSnapshot(AiModalityConfigs configs) => {
    ModalityKind.llm.toJsonKey(): _encodeConfig(configs.llm),
    ModalityKind.asr.toJsonKey(): _encodeConfig(configs.asr),
    ModalityKind.tts.toJsonKey(): _encodeConfig(configs.tts),
    ModalityKind.assessment.toJsonKey(): _encodeConfig(configs.assessment),
    if (configs.retainedCloudLlm != null)
      'retainedCloudLlm': _encodeLlmByok(configs.retainedCloudLlm!),
  };

  Map<String, dynamic> _encodeConfig(AIServiceConfig config) {
    final map = <String, dynamic>{'provider': config.provider.name};
    if (config.provider == AIProvider.byok) {
      if (config.llmByok != null) {
        map['llmByok'] = _encodeLlmByok(config.llmByok!);
      }
      if (config.speechByok != null) {
        map['speechByok'] = _encodeSpeechByok(config.speechByok!);
      }
    }
    return map;
  }

  Map<String, dynamic> _encodeLlmByok(LlmByokConfig config) => {
    'apiSpec': config.apiSpec.toJsonKey(),
    'baseUrl': config.baseUrl,
    'model': config.model,
    if (config.presetId != null) 'presetId': config.presetId,
  };

  Map<String, dynamic> _encodeSpeechByok(SpeechByokConfig config) => {
    'kind': config.kind.toJsonKey(),
    if (config.baseUrl != null) 'baseUrl': config.baseUrl,
    if (config.model != null) 'model': config.model,
    if (config.region != null) 'region': config.region,
    if (config.presetId != null) 'presetId': config.presetId,
  };

  AiModalityConfigs _decodeSnapshot(Map<String, dynamic> map) {
    final llm = _decodeModality(map[ModalityKind.llm.toJsonKey()]);
    return AiModalityConfigs(
      llm: llm,
      retainedCloudLlm: _decodeRetainedCloudLlm(map['retainedCloudLlm']),
      asr: _decodeModality(map[ModalityKind.asr.toJsonKey()]),
      tts: _decodeModality(map[ModalityKind.tts.toJsonKey()]),
      assessment: _decodeModality(map[ModalityKind.assessment.toJsonKey()]),
      translation: llm,
      dictionary: llm,
    );
  }

  LlmByokConfig? _decodeRetainedCloudLlm(Object? raw) {
    if (raw is! Map<String, dynamic> ||
        raw['apiSpec'] is! String ||
        raw['baseUrl'] is! String ||
        raw['model'] is! String ||
        raw['presetId'] != null && raw['presetId'] is! String) {
      return null;
    }
    return _remoteLlm(_decodeLlmByok(raw));
  }

  AIServiceConfig _decodeModality(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      return const AIServiceConfig(provider: AIProvider.byok);
    }
    LlmByokConfig? llmByok;
    final llmRaw = raw['llmByok'];
    if (llmRaw is Map<String, dynamic>) llmByok = _decodeLlmByok(llmRaw);
    SpeechByokConfig? speechByok;
    final speechRaw = raw['speechByok'];
    if (speechRaw is Map<String, dynamic>) {
      speechByok = _decodeSpeechByok(speechRaw);
    }
    return AIServiceConfig(
      provider: AIProvider.byok,
      llmByok: llmByok,
      speechByok: speechByok,
    );
  }

  LlmByokConfig? _decodeLlmByok(Map<String, dynamic> raw) {
    final apiSpec = LlmApiSpecJson.fromJsonKey(raw['apiSpec'] as String?);
    final baseUrl = raw['baseUrl'] as String?;
    final model = raw['model'] as String?;
    if (apiSpec == null || baseUrl == null || model == null) return null;
    return LlmByokConfig(
      apiSpec: apiSpec,
      baseUrl: baseUrl,
      model: model,
      presetId: raw['presetId'] as String?,
    );
  }

  SpeechByokConfig? _decodeSpeechByok(Map<String, dynamic> raw) {
    final kind = SpeechByokKindJson.fromJsonKey(raw['kind'] as String?);
    if (kind == null) return null;
    return SpeechByokConfig(
      kind: kind,
      baseUrl: raw['baseUrl'] as String?,
      model: raw['model'] as String?,
      region: raw['region'] as String?,
      presetId: raw['presetId'] as String?,
    );
  }
}
