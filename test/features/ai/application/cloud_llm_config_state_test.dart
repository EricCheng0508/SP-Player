import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/ai_modality_config_repository.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySecrets implements ByokSecretStoreBase {
  final keys = <ModalityKind, String>{};
  int writes = 0;
  bool unreadable = false;

  @override
  Future<void> deleteApiKey(ModalityKind modality) async =>
      keys.remove(modality);

  @override
  Future<bool> hasApiKey(ModalityKind modality) async =>
      keys[modality]?.isNotEmpty ?? false;

  @override
  Future<String?> readApiKey(ModalityKind modality) async {
    if (unreadable) throw StateError('fake storage unavailable');
    return keys[modality];
  }

  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async {
    writes++;
    keys[modality] = apiKey;
  }
}

class _DelayedRepository extends AiModalityConfigRepository {
  _DelayedRepository(super.db, super.secrets, super.validator);

  Completer<void>? gate;

  @override
  Future<AiModalityConfigs> load() async {
    await gate?.future;
    return super.load();
  }
}

const _profile = CloudLlmProfile(
  id: 'proxy',
  name: 'Fake proxy',
  endpoint: 'http://127.0.0.1:3425/v1',
  model: 'xnova/gpt-6.2-sol',
  hasKey: true,
);

const _config = AIServiceConfig(
  provider: AIProvider.byok,
  llmByok: LlmByokConfig(
    apiSpec: LlmApiSpec.openAiCompatible,
    baseUrl: 'http://127.0.0.1:3425/v1/',
    model: 'xnova/gpt-6.2-sol',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _MemorySecrets secrets;
  late _DelayedRepository repo;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    secrets = _MemorySecrets();
    repo = _DelayedRepository(db, secrets, const ByokConfigValidator());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        byokSecretStoreProvider.overrideWithValue(secrets),
        aiModalityConfigRepositoryProvider.overrideWithValue(repo),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> seed({
    CloudProfiles profiles = const CloudProfiles(llm: [_profile]),
  }) async {
    await repo.saveModality(
      modality: ModalityKind.llm,
      config: _config,
      apiKey: 'fake-cloud-key',
    );
    await db.settingsDao.writeSetting(
      SettingsKeys.aiCloudProfilesV1,
      jsonEncode(profiles.toJson()),
    );
  }

  Future<CloudLlmConfigState> readState() {
    final subscription = container.listen(
      cloudLlmConfigStateProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    return container.read(cloudLlmConfigStateProvider.future);
  }

  for (final configFirst in [true, false]) {
    test(
      'reactive state handles ${configFirst ? 'config' : 'profiles'} loading first',
      () async {
        await seed();
        final configGate = Completer<void>();
        final listGate = Completer<CloudProfiles>();
        repo.gate = configGate;
        container.dispose();
        container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            deviceGlobalAppDatabaseProvider.overrideWithValue(db),
            byokSecretStoreProvider.overrideWithValue(secrets),
            aiModalityConfigRepositoryProvider.overrideWithValue(repo),
            cloudProfilesProvider.overrideWith((ref) => listGate.future),
          ],
        );
        final subscription = container.listen(
          cloudLlmConfigStateProvider,
          (_, _) {},
        );
        addTearDown(subscription.close);
        expect(container.read(cloudLlmConfigStateProvider).isLoading, isTrue);
        if (configFirst) {
          configGate.complete();
          await container.read(aiModalityConfigCtrlProvider.notifier).hydrated;
        } else {
          listGate.complete(const CloudProfiles(llm: [_profile]));
          await container.read(cloudProfilesProvider.future);
        }
        expect(container.read(cloudLlmConfigStateProvider).isLoading, isTrue);
        if (configFirst) {
          listGate.complete(const CloudProfiles(llm: [_profile]));
        } else {
          configGate.complete();
        }
        final state = await readState();
        expect(state.configured, isTrue);
        expect(state.isLocal, isFalse);
        expect(state.profile?.id, 'proxy');
      },
    );
  }

  test(
    'historical hasKey cannot configure a missing or unreadable secret',
    () async {
      await seed();
      secrets.keys.clear();
      expect((await readState()).configured, isFalse);
      secrets.keys[ModalityKind.llm] = 'fake-key';
      secrets.unreadable = true;
      container.invalidate(cloudLlmConfigStateProvider);
      expect((await readState()).configured, isFalse);
    },
  );

  test('valid unbookmarked config remains configured', () async {
    await seed(profiles: const CloudProfiles());
    final state = await readState();
    expect(state.configured, isTrue);
    expect(state.profile, isNull);
    expect(state.summary, contains('127.0.0.1:3425/v1'));
    expect(state.summary, contains('xnova/gpt-6.2-sol'));
  });

  test(
    'matching includes model and normalizes trailing slash and Azure endpoint',
    () {
      expect(cloudLlmProfileMatches(_profile, _config.llmByok), isTrue);
      expect(
        cloudLlmProfileMatches(
          _profile.copyWith(model: 'another-model'),
          _config.llmByok,
        ),
        isFalse,
      );
      final azure = _profile.copyWith(
        vendor: CloudVendor.azure,
        endpoint: '',
        region: 'fake-resource',
      );
      final config = _config.llmByok!.copyWith(
        baseUrl: 'https://fake-resource.openai.azure.com/openai/v1/',
      );
      expect(cloudLlmProfileMatches(azure, config), isTrue);
      expect(
        cloudLlmProfileMatches(azure.copyWith(region: 'resource'), config),
        isFalse,
      );
    },
  );

  test(
    'valid save refreshes immediately and invalid save preserves config and key',
    () async {
      await seed();
      await readState();
      final actions = container.read(cloudLlmConfigActionsProvider);
      final changed = _profile.copyWith(model: 'new-model');
      final valid = await actions.apply(changed, apiKey: 'fake-replacement');
      expect(valid.isValid, isTrue);
      final state = await readState();
      expect(state.configured, isTrue);
      expect(state.config?.model, 'new-model');
      expect(state.profile, isNull);
      final writes = secrets.writes;
      final invalid = await actions.apply(
        changed.copyWith(endpoint: 'invalid'),
        apiKey: 'fake-invalid-key',
      );
      expect(invalid.isValid, isFalse);
      expect(secrets.writes, writes);
      expect(secrets.keys[ModalityKind.llm], 'fake-replacement');
      expect(
        container.read(aiModalityConfigCtrlProvider).llm.llmByok?.model,
        'new-model',
      );
    },
  );

  test(
    'another endpoint requires reentry even when historical hasKey is true',
    () async {
      await seed();
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .apply(_profile.copyWith(endpoint: 'https://unknown.example/v1'));
      expect(result.errors, contains(ByokValidationError.apiKeyRequired));
      expect(secrets.writes, 1);
      expect(container.read(aiModalityConfigCtrlProvider).llm, _config);
    },
  );

  for (final spec in [
    LlmApiSpec.anthropicCompatible,
    LlmApiSpec.googleCompatible,
  ]) {
    test('same endpoint empty key edit preserves ${spec.name}', () async {
      await seed();
      await repo.saveModality(
        modality: ModalityKind.llm,
        config: _config.copyWith(
          llmByok: _config.llmByok!.copyWith(
            apiSpec: spec,
            presetId: 'preserved-preset',
          ),
        ),
      );
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .apply(_profile.copyWith(model: 'edited-model'));
      expect(result.isValid, isTrue);
      expect(
        container.read(aiModalityConfigCtrlProvider).llm.llmByok?.apiSpec,
        spec,
      );
      expect(
        container.read(aiModalityConfigCtrlProvider).llm.llmByok?.presetId,
        'preserved-preset',
      );
      expect(secrets.writes, 1);
      expect(secrets.keys[ModalityKind.llm], 'fake-cloud-key');
    });
  }

  test(
    'bookmark removal invalidation preserves active config and speech family',
    () async {
      const speech = CloudSpeechProfile(id: 'speech', name: 'Fake speech');
      await seed(
        profiles: const CloudProfiles(llm: [_profile], speech: [speech]),
      );
      await readState();
      await db.settingsDao.writeSetting(
        SettingsKeys.aiCloudProfilesV1,
        jsonEncode(const CloudProfiles(speech: [speech]).toJson()),
      );
      container.invalidate(cloudProfilesProvider);
      final state = await readState();
      expect(state.profile, isNull);
      expect(state.configured, isTrue);
      expect(container.read(aiModalityConfigCtrlProvider).llm, _config);
      expect(
        (await container.read(cloudProfilesProvider.future)).speech.single.id,
        'speech',
      );
      expect(secrets.keys[ModalityKind.llm], 'fake-cloud-key');
    },
  );

  for (final spec in LlmApiSpec.values) {
    test(
      'explicit ${spec.name} wins over owner and survives local and reload',
      () async {
        await seed();
        final profile = _profile.copyWith(
          apiSpec: spec,
          presetId: 'custom',
          model: 'custom-model',
        );
        final actions = container.read(cloudLlmConfigActionsProvider);
        expect((await actions.apply(profile)).isValid, isTrue);
        expect(secrets.writes, 1);
        final saved = (await repo.load()).llm.llmByok!;
        expect(saved.apiSpec, spec);
        expect(saved.presetId, 'custom');
        expect(saved.model, 'custom-model');
        await db.settingsDao.writeSetting(
          SettingsKeys.aiCloudProfilesV1,
          jsonEncode(CloudProfiles(llm: [profile]).toJson()),
        );
        container.invalidate(cloudProfilesProvider);
        expect((await readState()).isCurrent(profile), isTrue);
        expect((await actions.useLocal()).isValid, isTrue);
        expect((await actions.apply(profile)).isValid, isTrue);
        expect((await readState()).config?.apiSpec, spec);
        expect(secrets.writes, 1);
        container.invalidate(aiModalityConfigCtrlProvider);
        final restored = await readState();
        expect(restored.profile?.apiSpec, spec);
        expect(restored.config?.presetId, 'custom');
        expect(restored.configured, isTrue);
        expect(secrets.keys[ModalityKind.llm], 'fake-cloud-key');
      },
    );
  }

  for (final preset in llmPresets.where(
    (preset) => preset.apiSpec != LlmApiSpec.openAiCompatible,
  )) {
    test(
      '${preset.id} preset activates its explicit protocol on a new endpoint',
      () async {
        await seed();
        final profile = CloudLlmProfile(
          id: preset.id,
          name: preset.label,
          endpoint: preset.baseUrl,
          model: preset.model,
          apiSpec: preset.apiSpec,
          presetId: preset.id,
        );
        expect(
          (await container
                  .read(cloudLlmConfigActionsProvider)
                  .apply(profile, apiKey: 'new-fixture-key'))
              .isValid,
          isTrue,
        );
        final active = container
            .read(aiModalityConfigCtrlProvider)
            .llm
            .llmByok!;
        expect(active.apiSpec, preset.apiSpec);
        expect(active.presetId, preset.id);
        expect(active.model, preset.model);
        expect(active.baseUrl, preset.baseUrl);
      },
    );
  }

  test(
    'legacy provider-looking profile with no owner still defaults to OpenAI',
    () async {
      const profile = CloudLlmProfile(
        id: 'legacy-anthropic',
        name: 'Anthropic',
        endpoint: 'https://api.anthropic.com/v1',
        model: 'claude-custom',
      );
      expect(
        (await container
                .read(cloudLlmConfigActionsProvider)
                .apply(profile, apiKey: 'legacy-fixture-key'))
            .isValid,
        isTrue,
      );
      expect(
        container.read(aiModalityConfigCtrlProvider).llm.llmByok?.apiSpec,
        LlmApiSpec.openAiCompatible,
      );
    },
  );

  test(
    'saved-active matching distinguishes protocols but not legacy profiles',
    () {
      final anthropic = _profile.copyWith(
        apiSpec: LlmApiSpec.anthropicCompatible,
      );
      final google = _profile.copyWith(apiSpec: LlmApiSpec.googleCompatible);
      final config = _config.llmByok!.copyWith(
        apiSpec: LlmApiSpec.anthropicCompatible,
      );
      expect(cloudLlmProfileMatches(anthropic, config), isTrue);
      expect(cloudLlmProfileMatches(google, config), isFalse);
      expect(cloudLlmProfileMatches(_profile, config), isTrue);
    },
  );

  test('fresh local translation can start without a cloud key', () async {
    final result = await container
        .read(cloudLlmConfigActionsProvider)
        .useLocal();
    expect(result.isValid, isTrue);
    expect(secrets.keys[ModalityKind.llm], 'local');
    expect((await readState()).isLocal, isTrue);
    expect((await readState()).configured, isFalse);
  });

  test(
    'local translation never overwrites cloud key and synchronizes dependents',
    () async {
      await seed();
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .useLocal();
      expect(result.isValid, isTrue);
      expect(secrets.writes, 1);
      expect(secrets.keys[ModalityKind.llm], 'fake-cloud-key');
      final configs = container.read(aiModalityConfigCtrlProvider);
      expect(configs.llm.llmByok?.baseUrl, kLocalLlmBaseUrl);
      expect(configs.translation, configs.llm);
      expect(configs.dictionary, configs.llm);
      final state = await readState();
      expect(state.isLocal, isTrue);
      expect(state.configured, isFalse);
      expect(state.profile, isNull);
    },
  );
}
