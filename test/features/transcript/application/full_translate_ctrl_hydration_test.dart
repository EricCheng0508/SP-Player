/// Regression for「翻译全片」falsely reporting "AI not configured" on the FIRST
/// click and working on the second.
///
/// Root cause: `AiModalityConfigCtrl.build` returns `AiModalityConfigs.defaults`
/// synchronously and only hydrates the persisted config in a microtask, while
/// `FullTranslateCtrl._translate` read `translationCapabilityProvider` with a
/// plain `ref.read`. On the first click of a session that read landed on the
/// defaults (no `llmByok`), so the run paused with `noLlm`; by the second click
/// hydration had finished and the very same config translated fine.
///
/// Two layers are pinned here:
///  1. `fullTranslateBlockerFor` — the pure rule, including the local/cloud
///     split and "no fallback, no mode switch".
///  2. The controller with hydration deliberately gated, so every assertion
///     describes the FIRST click of a session. `translationCapabilityProvider`
///     is intentionally NOT overridden: overriding it would hide the very race
///     being tested.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/data/ai_modality_config_repository.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';
import 'package:enjoy_player/features/transcript/data/transcript_repository.dart';
import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';

const _mediaId = 'media-full-translate';
const _cloudUrl = 'https://example.test/v1';

AIServiceConfig _config(String? baseUrl) => baseUrl == null
    ? const AIServiceConfig(provider: AIProvider.byok)
    : AIServiceConfig(
        provider: AIProvider.byok,
        llmByok: LlmByokConfig(
          apiSpec: LlmApiSpec.openAiCompatible,
          baseUrl: baseUrl,
          model: 'fixture-model',
        ),
      );

/// Hydration finishes only when the test releases it, so every assertion is
/// made while the config provider still holds `AiModalityConfigs.defaults`.
class _GatedRepository extends AiModalityConfigRepository {
  _GatedRepository(super.db, super.secrets, super.validator);

  Completer<void>? gate;

  @override
  Future<AiModalityConfigs> load() async {
    await gate?.future;
    return super.load();
  }
}

class _MemorySecrets implements ByokSecretStoreBase {
  final keys = <ModalityKind, String>{};

  @override
  Future<void> deleteApiKey(ModalityKind modality) async =>
      keys.remove(modality);

  @override
  Future<bool> hasApiKey(ModalityKind modality) async =>
      keys[modality]?.isNotEmpty ?? false;

  @override
  Future<String?> readApiKey(ModalityKind modality) async => keys[modality];

  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async =>
      keys[modality] = apiKey;
}

class _NativePrefsCtrl extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial
      .copyWith(nativeLanguage: 'zh-CN', learningLanguage: 'en-US');
}

class _Fixture {
  _Fixture() {
    db = AppDatabase(executor: NativeDatabase.memory());
    secrets = _MemorySecrets();
    repo = _GatedRepository(db, secrets, const ByokConfigValidator());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        byokSecretStoreProvider.overrideWithValue(secrets),
        aiModalityConfigRepositoryProvider.overrideWithValue(repo),
        transcriptRepositoryProvider.overrideWithValue(
          TranscriptRepository(db),
        ),
        appPreferencesCtrlProvider.overrideWith(_NativePrefsCtrl.new),
        componentRootSettingProvider.overrideWith((_) async => 'fake-root'),
        componentInstalledProvider.overrideWith((_) => installed),
      ],
    );
    // The controller is autoDispose: keep one listener alive for the whole test
    // so `translateAll` is not torn down mid-run.
    subscription = container.listen(
      fullTranslateCtrlProvider(_mediaId),
      (_, _) {},
    );
  }

  late final AppDatabase db;
  late final _MemorySecrets secrets;
  late final _GatedRepository repo;
  late final ProviderContainer container;
  late final ProviderSubscription<FullTranslateUiState> subscription;
  Map<ComponentKind, bool> installed = {};

  Future<void> seedTranscript() async {
    final now = DateTime.now();
    await db.videoDao.insertRow(
      VideoRow(
        id: _mediaId,
        vid: 'vid12345678',
        provider: 'user',
        title: 'Test',
        description: null,
        thumbnailUrl: null,
        durationSeconds: 60,
        language: 'en',
        source: 'local',
        localUri: '/tmp/test.mp4',
        md5: null,
        size: null,
        mediaUrl: null,
        syncStatus: null,
        serverUpdatedAt: null,
        createdAt: now,
        updatedAt: now,
      ),
    );
    const lines = [
      TranscriptLine(text: 'Hello', startMs: 0, durationMs: 1000),
      TranscriptLine(text: 'World', startMs: 1000, durationMs: 1000),
    ];
    await db.transcriptDao.upsert(
      TranscriptRow(
        id: 'primary-1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        timelineJson: jsonEncode(lines.map((e) => e.toJson()).toList()),
        referenceId: null,
        label: 'English',
        trackIndex: null,
        syncStatus: 'local',
        serverUpdatedAt: null,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.echoSessionDao.updatePrimaryTranscriptForTarget(
      'Video',
      _mediaId,
      'primary-1',
    );
  }

  Future<void> persistLlm(String baseUrl) => repo.saveModality(
    modality: ModalityKind.llm,
    config: _config(baseUrl),
    apiKey: isLocalLlmEndpoint(baseUrl) ? 'local' : 'fixture-cloud-key',
  );

  FullTranslateCtrl ctrl() =>
      container.read(fullTranslateCtrlProvider(_mediaId).notifier);

  FullTranslateUiState get state =>
      container.read(fullTranslateCtrlProvider(_mediaId));

  /// Simulates the first click of a session: hydration is held back until the
  /// returned gate completes, so the controller must wait for the persisted
  /// config instead of deciding from the defaults.
  Future<({Completer<void> gate, Future<void> run})> firstClick() async {
    final gate = Completer<void>();
    repo.gate = gate;
    final run = ctrl().translateAll();
    // Let the pre-config awaits (primary row, AI track) settle so the config
    // decision is the next thing to happen.
    await pumpEventQueue();
    return (gate: gate, run: run);
  }

  void dispose() {
    subscription.close();
    container.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fullTranslateBlockerFor', () {
    test('no persisted endpoint is noLlm', () {
      expect(
        fullTranslateBlockerFor(
          config: _config(null),
          hasApiKey: true,
          installedComponents: const {},
        ),
        FullTranslateBlockReason.noLlm,
      );
    });

    test('cloud endpoint needs a readable key, never the local components', () {
      expect(
        fullTranslateBlockerFor(
          config: _config(_cloudUrl),
          hasApiKey: true,
          installedComponents: const {},
        ),
        isNull,
      );
      expect(
        fullTranslateBlockerFor(
          config: _config(_cloudUrl),
          hasApiKey: false,
          installedComponents: const {},
        ),
        FullTranslateBlockReason.noLlm,
      );
    });

    test('local TranslateGemma is judged by components, not by a key', () {
      // A cloud key is irrelevant here: the local server ignores it.
      expect(
        fullTranslateBlockerFor(
          config: _config(kLocalLlmBaseUrl),
          hasApiKey: true,
          installedComponents: const {
            ComponentKind.mtRuntime: true,
            ComponentKind.mtModel: true,
          },
        ),
        isNull,
      );
      for (final missing in [ComponentKind.mtRuntime, ComponentKind.mtModel]) {
        expect(
          fullTranslateBlockerFor(
            config: _config(kLocalLlmBaseUrl),
            hasApiKey: true,
            installedComponents: {
              ComponentKind.mtRuntime: missing != ComponentKind.mtRuntime,
              ComponentKind.mtModel: missing != ComponentKind.mtModel,
            },
          ),
          FullTranslateBlockReason.localComponentsMissing,
          reason: 'missing $missing',
        );
      }
    });

    test('the two failure kinds stay distinct', () {
      // A cloud profile without a key must never be reported as a missing
      // local component, and vice versa.
      final cloud = fullTranslateBlockerFor(
        config: _config(_cloudUrl),
        hasApiKey: false,
        installedComponents: const {},
      );
      final local = fullTranslateBlockerFor(
        config: _config(kLocalLlmBaseUrl),
        hasApiKey: true,
        installedComponents: const {},
      );
      expect(cloud, FullTranslateBlockReason.noLlm);
      expect(local, FullTranslateBlockReason.localComponentsMissing);
      expect(cloud, isNot(local));
    });
  });

  group('first click waits for the persisted AI config', () {
    late _Fixture f;

    setUp(() async {
      f = _Fixture();
      await f.seedTranscript();
    });

    tearDown(() => f.dispose());

    test(
      'cloud profile with a stored key does not report noLlm mid-hydration',
      () async {
        await f.persistLlm(_cloudUrl);
        final click = await f.firstClick();
        // Hydration is still pending: the old code resolved the capability
        // provider from the defaults here and paused with noLlm.
        expect(f.state.blockReason, isNot(FullTranslateBlockReason.noLlm));
        click.gate.complete();
        await click.run;
        // The run is allowed to reach the network now; in a widget-test binding
        // every HTTP call answers 400, so the batches fail and the run pauses
        // with `partialFailure`. The point is only that the config decision was
        // not a false `noLlm`.
        expect(f.state.blockReason, isNot(FullTranslateBlockReason.noLlm));
        expect(f.state.phase, FullTranslatePhase.paused);
      },
    );

    test('cloud profile without a key is noLlm', () async {
      await f.persistLlm(_cloudUrl);
      f.secrets.keys.clear();
      final click = await f.firstClick();
      click.gate.complete();
      await click.run;
      expect(f.state.phase, FullTranslatePhase.paused);
      expect(f.state.blockReason, FullTranslateBlockReason.noLlm);
    });

    test(
      'local TranslateGemma without components is localComponentsMissing',
      () async {
        await f.persistLlm(kLocalLlmBaseUrl);
        f.installed = {
          ComponentKind.mtRuntime: true,
          ComponentKind.mtModel: false,
        };
        final click = await f.firstClick();
        click.gate.complete();
        await click.run;
        expect(f.state.phase, FullTranslatePhase.paused);
        expect(
          f.state.blockReason,
          FullTranslateBlockReason.localComponentsMissing,
        );
      },
    );

    test('cancel still wins while hydration is pending', () async {
      await f.persistLlm(_cloudUrl);
      final click = await f.firstClick();
      f.ctrl().cancel();
      click.gate.complete();
      await click.run;
      // Waiting for hydration must not resurrect a cancelled run.
      expect(f.state.phase, FullTranslatePhase.paused);
      expect(f.state.blockReason, FullTranslateBlockReason.stopped);
    });
  });
}
