import 'dart:convert';

import 'package:drift/native.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/data/ai_modality_config_repository.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSecretStore implements ByokSecretStoreBase {
  final _keys = <ModalityKind, String>{};

  @override
  Future<void> deleteApiKey(ModalityKind modality) async {
    _keys.remove(modality);
  }

  @override
  Future<bool> hasApiKey(ModalityKind modality) async {
    final value = _keys[modality];
    return value != null && value.isNotEmpty;
  }

  @override
  Future<String?> readApiKey(ModalityKind modality) async => _keys[modality];

  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async {
    _keys[modality] = apiKey;
  }
}

void main() {
  late AppDatabase db;
  late _FakeSecretStore secrets;
  late AiModalityConfigRepository repo;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    secrets = _FakeSecretStore();
    repo = AiModalityConfigRepository(db, secrets, const ByokConfigValidator());
  });

  tearDown(() async {
    await db.close();
  });

  const cloudA = AIServiceConfig(
    provider: AIProvider.byok,
    llmByok: LlmByokConfig(
      apiSpec: LlmApiSpec.openAiCompatible,
      baseUrl: 'https://proxy-a.invalid/v1',
      model: 'model-a',
      presetId: 'saved-a',
    ),
  );
  const cloudB = AIServiceConfig(
    provider: AIProvider.byok,
    llmByok: LlmByokConfig(
      apiSpec: LlmApiSpec.openAiCompatible,
      baseUrl: 'https://proxy-b.invalid/v1',
      model: 'model-b',
    ),
  );
  const local = AIServiceConfig(
    provider: AIProvider.byok,
    llmByok: LlmByokConfig(
      apiSpec: LlmApiSpec.openAiCompatible,
      baseUrl: kLocalLlmBaseUrl,
      model: kLocalLlmModelId,
    ),
  );

  test(
    'retained cloud protocol and endpoint survive local mode without persisting keys',
    () async {
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
          apiKey: 'fixture-key-a',
        )).isValid,
        isTrue,
      );
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: local,
        )).isValid,
        isTrue,
      );
      final loaded = await repo.load();
      expect(loaded.llm.llmByok!.baseUrl, kLocalLlmBaseUrl);
      expect(loaded.retainedCloudLlm, cloudA.llmByok);
      final raw = await db.settingsDao.getValue(
        SettingsKeys.aiModalityConfigsV1.name,
      );
      expect(raw, isNot(contains('fixture-key-a')));
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
        )).isValid,
        isTrue,
      );
      expect((await repo.load()).llm.llmByok!.presetId, 'saved-a');
    },
  );

  test(
    'retained key cannot be reassigned to another endpoint without a new key',
    () async {
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: cloudA,
        apiKey: 'fixture-key-a',
      );
      await repo.saveModality(modality: ModalityKind.llm, config: local);
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudB,
        )).isValid,
        isFalse,
      );
      expect(await secrets.readApiKey(ModalityKind.llm), 'fixture-key-a');
      expect((await repo.load()).retainedCloudLlm, cloudA.llmByok);
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: cloudB,
        apiKey: 'fixture-key-b',
      );
      await repo.saveModality(modality: ModalityKind.llm, config: local);
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
        )).isValid,
        isFalse,
      );
      expect(await secrets.readApiKey(ModalityKind.llm), 'fixture-key-b');
      expect((await repo.load()).retainedCloudLlm, cloudB.llmByok);
    },
  );

  test(
    'removing LLM configuration also removes its retained association',
    () async {
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: cloudA,
        apiKey: 'fixture-key-a',
      );
      await repo.saveModality(modality: ModalityKind.llm, config: local);
      await repo.removeByok(ModalityKind.llm);
      expect((await repo.load()).retainedCloudLlm, isNull);
      expect(await secrets.hasApiKey(ModalityKind.llm), isFalse);
    },
  );

  test(
    'a local placeholder never inherits an old cloud endpoint association',
    () async {
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: cloudA,
        apiKey: 'fixture-key-a',
      );
      await secrets.deleteApiKey(ModalityKind.llm);
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: local,
        apiKey: 'local',
      );
      expect((await repo.load()).retainedCloudLlm, isNull);
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
        )).isValid,
        isFalse,
      );
    },
  );

  test(
    'unrelated modality saves preserve the retained cloud configuration',
    () async {
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: cloudA,
        apiKey: 'fixture-key-a',
      );
      await repo.saveModality(modality: ModalityKind.llm, config: local);
      await repo.saveModality(
        modality: ModalityKind.assessment,
        config: const AIServiceConfig(
          provider: AIProvider.byok,
          speechByok: SpeechByokConfig(
            kind: SpeechByokKind.azureSpeech,
            region: 'eastus',
          ),
        ),
        apiKey: 'fixture-assessment-key',
      );
      expect((await repo.load()).retainedCloudLlm, cloudA.llmByok);
    },
  );

  test(
    'legacy snapshots capture their active endpoint on the first local switch',
    () async {
      await secrets.writeApiKey(ModalityKind.llm, 'legacy-fixture-key');
      await db.settingsDao.writeSetting(SettingsKeys.aiModalityConfigsV1, {
        'llm': {
          'provider': 'byok',
          'llmByok': {
            'apiSpec': cloudA.llmByok!.apiSpec.toJsonKey(),
            'baseUrl': cloudA.llmByok!.baseUrl,
            'model': 'model-a',
          },
        },
      });
      expect((await repo.load()).retainedCloudLlm, isNull);
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: local,
        )).isValid,
        isTrue,
      );
      expect(
        (await repo.load()).retainedCloudLlm!.baseUrl,
        cloudA.llmByok!.baseUrl,
      );
      expect(
        (await repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
        )).isValid,
        isTrue,
      );
    },
  );

  test(
    'malformed optional retained metadata does not invalidate the active configuration',
    () async {
      await db.settingsDao.writeSetting(SettingsKeys.aiModalityConfigsV1, {
        'llm': {
          'provider': 'byok',
          'llmByok': {
            'apiSpec': cloudA.llmByok!.apiSpec.toJsonKey(),
            'baseUrl': cloudA.llmByok!.baseUrl,
            'model': 'model-a',
          },
        },
        'retainedCloudLlm': {
          'apiSpec': 1,
          'baseUrl': ['bad'],
          'model': null,
        },
      });
      final loaded = await repo.load();
      expect(loaded.llm.llmByok!.baseUrl, cloudA.llmByok!.baseUrl);
      expect(loaded.retainedCloudLlm, isNull);
    },
  );

  test(
    'concurrent modality mutations merge instead of overwriting one another',
    () async {
      await Future.wait([
        repo.saveModality(
          modality: ModalityKind.llm,
          config: cloudA,
          apiKey: 'fixture-key-a',
        ),
        repo.saveModality(
          modality: ModalityKind.assessment,
          config: const AIServiceConfig(
            provider: AIProvider.byok,
            speechByok: SpeechByokConfig(
              kind: SpeechByokKind.azureSpeech,
              region: 'eastus',
            ),
          ),
          apiKey: 'fixture-assessment-key',
        ),
      ]);
      final loaded = await repo.load();
      expect(loaded.llm.llmByok, cloudA.llmByok);
      expect(loaded.assessment.speechByok!.region, 'eastus');
    },
  );

  test('load returns defaults when Drift key absent', () async {
    final configs = await repo.load();
    expect(configs, AiModalityConfigs.defaults);
  });

  test('saveModality round-trips LLM BYOK without secrets in Drift', () async {
    const config = AIServiceConfig(
      provider: AIProvider.byok,
      llmByok: LlmByokConfig(
        apiSpec: LlmApiSpec.openAiCompatible,
        baseUrl: 'https://api.deepseek.com/v1',
        model: 'deepseek-chat',
        presetId: 'deepseek',
      ),
    );

    final result = await repo.saveModality(
      modality: ModalityKind.llm,
      config: config,
      apiKey: 'sk-secret',
    );
    expect(result.isValid, isTrue);

    final raw = await db.settingsDao.getValue(
      SettingsKeys.aiModalityConfigsV1.name,
    );
    expect(raw, isNotNull);
    expect(raw!, isNot(contains('sk-secret')));
    expect(raw, isNot(contains('apiKey')));

    final map = jsonDecode(raw) as Map<String, dynamic>;
    final llm = map['llm'] as Map<String, dynamic>;
    expect(llm['provider'], 'byok');
    expect(llm['llmByok']['model'], 'deepseek-chat');

    final loaded = await repo.load();
    expect(loaded.llm.provider, AIProvider.byok);
    expect(loaded.llm.llmByok?.model, 'deepseek-chat');
    expect(loaded.translation.provider, AIProvider.byok);
    expect(await secrets.hasApiKey(ModalityKind.llm), isTrue);
  });

  test('removeByok clears secret and resets modality to enjoy', () async {
    await repo.saveModality(
      modality: ModalityKind.assessment,
      config: const AIServiceConfig(
        provider: AIProvider.byok,
        speechByok: SpeechByokConfig(
          kind: SpeechByokKind.azureSpeech,
          region: 'eastus',
        ),
      ),
      apiKey: 'azure-key',
    );

    await repo.removeByok(ModalityKind.assessment);

    final loaded = await repo.load();
    expect(loaded.assessment.provider, AIProvider.byok);
    expect(await secrets.hasApiKey(ModalityKind.assessment), isFalse);
  });

  test('removeByok clears secrets for all speech modalities', () async {
    for (final modality in [
      ModalityKind.llm,
      ModalityKind.asr,
      ModalityKind.tts,
    ]) {
      await repo.removeByok(modality);
    }

    for (final modality in ModalityKind.values) {
      expect(await secrets.hasApiKey(modality), isFalse);
    }
  });

  test('saveModality rotates API key when a new key is provided', () async {
    const config = AIServiceConfig(
      provider: AIProvider.byok,
      llmByok: LlmByokConfig(
        apiSpec: LlmApiSpec.openAiCompatible,
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
      ),
    );

    await repo.saveModality(
      modality: ModalityKind.llm,
      config: config,
      apiKey: 'sk-old',
    );
    await repo.saveModality(
      modality: ModalityKind.llm,
      config: config,
      apiKey: 'sk-new',
    );

    expect(await secrets.readApiKey(ModalityKind.llm), 'sk-new');
  });

  test('LLM BYOK does not change assessment Enjoy config', () async {
    await repo.saveModality(
      modality: ModalityKind.llm,
      config: const AIServiceConfig(
        provider: AIProvider.byok,
        llmByok: LlmByokConfig(
          apiSpec: LlmApiSpec.openAiCompatible,
          baseUrl: 'https://api.openai.com/v1',
          model: 'gpt-4o-mini',
        ),
      ),
      apiKey: 'sk-test',
    );

    final loaded = await repo.load();
    expect(loaded.llm.provider, AIProvider.byok);
    expect(loaded.assessment.provider, AIProvider.byok);
    expect(loaded.asr.provider, AIProvider.byok);
  });
}
