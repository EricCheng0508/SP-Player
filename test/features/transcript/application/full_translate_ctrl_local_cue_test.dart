/// Regression for the local TranslateGemma row shift (「翻译全片」with the
/// managed local model).
///
/// The managed llama-server runs the GGUF with `--no-jinja`, so the numbered
/// batch contract was just a plain-text request: TranslateGemma answered with
/// syntactically valid but shifted numbering, and every Chinese line was
/// persisted under the NEXT English cue. The controller now sends ONE cue per
/// request through the native translation prompt whenever the persisted
/// endpoint is the local server.
///
/// These tests drive `FullTranslateCtrl` end to end with a capturing LLM
/// (no network, no llama-server) and assert the contract from the outside:
///  1. every request carries exactly one cue and no numbering,
///  2. each stored translation belongs to its own cue,
///  3. the cloud path still batches and still numbers,
///  4. an absent cache stamp is never rewritten, a proven-affected local stamp
///     is, and the completion stamp is only written for a finished run.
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
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_translation_capability.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';
import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';

const _mediaId = 'media-local-shift';
const _cloudUrl = 'https://example.test/v1';

const _primaryLines = [
  TranscriptLine(text: 'Wake up!', startMs: 0, durationMs: 1000),
  TranscriptLine(text: 'I do not miss it.', startMs: 1000, durationMs: 1000),
  TranscriptLine(text: 'Stop it.', startMs: 2000, durationMs: 1000),
];

/// Answers with a per-cue marker and records the prompt it received.
class _CueLlm implements LlmCapability {
  _CueLlm({this.answer});

  final String Function(String cue)? answer;
  final prompts = <({String? system, String user})>[];
  Completer<void>? requestStarted;
  Completer<void>? releaseRequests;

  @override
  Future<String> generateText({
    String? systemPrompt,
    required String userPrompt,
    double? temperature,
    int? maxTokens,
  }) async {
    prompts.add((system: systemPrompt, user: userPrompt));
    final started = requestStarted;
    if (started != null && !started.isCompleted) started.complete();
    await releaseRequests?.future;
    return answer?.call(userPrompt) ?? '译文:$userPrompt';
  }

  @override
  Future<String> generateChatCompletion({
    required List<ChatMessage> messages,
    double? temperature,
    int? maxTokens,
    Map<String, dynamic>? responseFormat,
  }) => throw UnimplementedError();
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

AIServiceConfig _configFor(String baseUrl) => AIServiceConfig(
  provider: AIProvider.byok,
  llmByok: LlmByokConfig(
    apiSpec: LlmApiSpec.openAiCompatible,
    baseUrl: baseUrl,
    model: 'fixture-model',
  ),
);

class _NativePrefsCtrl extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial
      .copyWith(nativeLanguage: 'zh-CN', learningLanguage: 'en-US');
}

class _Fixture {
  _Fixture(this.llm) {
    db = AppDatabase(executor: NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        byokSecretStoreProvider.overrideWithValue(_MemorySecrets()),
        transcriptRepositoryProvider.overrideWithValue(
          TranscriptRepository(db),
        ),
        appPreferencesCtrlProvider.overrideWith(_NativePrefsCtrl.new),
        componentRootSettingProvider.overrideWith((_) async => 'fake-root'),
        componentInstalledProvider.overrideWith(
          (_) => const {
            ComponentKind.mtRuntime: true,
            ComponentKind.mtModel: true,
          },
        ),
        translationCapabilityProvider.overrideWithValue(
          ByokTranslationCapability(llm),
        ),
      ],
    );
    subscription = container.listen(
      fullTranslateCtrlProvider(_mediaId),
      (_, _) {},
    );
  }

  final LlmCapability llm;
  late final AppDatabase db;
  late final ProviderContainer container;
  late final ProviderSubscription<FullTranslateUiState> subscription;

  TranscriptRepository get repo => container.read(transcriptRepositoryProvider);

  Future<void> seed() async {
    final now = DateTime.now();
    await db.videoDao.insertRow(
      VideoRow(
        id: _mediaId,
        vid: 'vidlocalshift',
        provider: 'user',
        title: 'Shift',
        description: null,
        thumbnailUrl: null,
        durationSeconds: 60,
        language: 'en',
        source: 'local',
        localUri: '/tmp/shift.mp4',
        md5: null,
        size: null,
        mediaUrl: null,
        syncStatus: null,
        serverUpdatedAt: null,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.transcriptDao.upsert(
      TranscriptRow(
        id: 'primary-1',
        targetType: 'Video',
        targetId: _mediaId,
        language: 'en',
        source: 'user',
        timelineJson: jsonEncode(_primaryLines.map((e) => e.toJson()).toList()),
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

  Future<void> persistEndpoint(String baseUrl) async {
    final config = _configFor(baseUrl);
    await container
        .read(aiModalityConfigCtrlProvider.notifier)
        .saveModality(
          modality: ModalityKind.llm,
          config: config,
          apiKey: isLocalLlmEndpoint(baseUrl) ? 'local' : 'cloud-key',
        );
  }

  FullTranslateCtrl ctrl() =>
      container.read(fullTranslateCtrlProvider(_mediaId).notifier);

  FullTranslateUiState get state =>
      container.read(fullTranslateCtrlProvider(_mediaId));

  Future<String> aiTrackId() async {
    final rows = await repo.transcriptRowsForMedia(_mediaId);
    return rows.firstWhere((r) => r.source == 'ai').id;
  }

  Future<List<TranscriptLine>> aiLines() async {
    final row = await repo.transcriptRowById(await aiTrackId());
    return row == null ? const [] : repo.linesForRow(row);
  }

  Future<String?> stamp() async => db.settingsDao.readSetting(
    SettingsKeys.translationCacheVersions.keyFor(await aiTrackId()),
  );

  Future<void> writeStamp(String value) async => db.settingsDao.writeSetting(
    SettingsKeys.translationCacheVersions.keyFor(await aiTrackId()),
    value,
  );

  Future<void> dispose() async {
    subscription.close();
    container.dispose();
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('local TranslateGemma translates one cue per request', () {
    late _Fixture f;

    setUp(() async {
      f = _Fixture(_CueLlm());
      await f.seed();
      await f.persistEndpoint(kLocalLlmBaseUrl);
    });

    tearDown(() => f.dispose());

    test('every request carries exactly one cue and no numbering', () async {
      await f.ctrl().translateAll();

      final llm = f.llm as _CueLlm;
      expect(llm.prompts, hasLength(_primaryLines.length));
      for (final prompt in llm.prompts) {
        expect(
          prompt.user,
          isNot(matches(RegExp(r'^\s*\d+\s*[.)]', multiLine: true))),
          reason: 'a numbered prompt is what the local model shifts',
        );
        expect(
          prompt.system,
          isNot(contains('numbering')),
          reason: 'the native translation prompt has no numbering contract',
        );
      }
      expect(llm.prompts.map((p) => p.user).toList(), [
        'Wake up!',
        'I do not miss it.',
        'Stop it.',
      ]);
    });

    test('each stored translation belongs to its own cue', () async {
      await f.ctrl().translateAll();
      final lines = await f.aiLines();
      expect(lines, hasLength(_primaryLines.length));
      for (var i = 0; i < _primaryLines.length; i++) {
        expect(lines[i].text, '译文:${_primaryLines[i].text}');
        expect(lines[i].startMs, _primaryLines[i].startMs);
      }
      expect(f.state.phase, FullTranslatePhase.done);
      expect(f.state.translatedCount, _primaryLines.length);
    });

    test('a finished local run stamps the per-cue cache version', () async {
      await f.ctrl().translateAll();
      expect(await f.stamp(), kLocalFullTranslateCacheVersion);
      expect(isAffectedLocalTranslateCache(await f.stamp()), isFalse);
    });

    test('the completion stamp survives a resume with nothing to do', () async {
      await f.ctrl().translateAll();
      final callsAfterFirstRun = (f.llm as _CueLlm).prompts.length;
      await f.ctrl().translateAll();
      expect(
        (f.llm as _CueLlm).prompts.length,
        callsAfterFirstRun,
        reason: 'a completed cache is not re-requested',
      );
      expect(await f.stamp(), kLocalFullTranslateCacheVersion);
    });

    test(
      'a proven-affected local cache is rewritten on the next run',
      () async {
        await f.ctrl().translateAll();
        await f.writeStamp('local-numbered-batches-v1');
        (f.llm as _CueLlm).prompts.clear();

        await f.ctrl().translateAll();

        expect(
          (f.llm as _CueLlm).prompts,
          hasLength(_primaryLines.length),
          reason: 'the shifted cache is retranslated instead of kept',
        );
        expect(await f.stamp(), kLocalFullTranslateCacheVersion);
      },
    );

    test('an absent stamp is not rewritten behind the user', () async {
      await f.ctrl().translateAll();
      await f.db.settingsDao.deleteSetting(
        SettingsKeys.translationCacheVersions.keyFor(await f.aiTrackId()),
      );
      (f.llm as _CueLlm).prompts.clear();

      await f.ctrl().translateAll();

      expect((f.llm as _CueLlm).prompts, isEmpty);
    });

    test('a cloud stamp is never treated as an affected local cache', () async {
      await f.ctrl().translateAll();
      await f.writeStamp('cloud-v1');
      (f.llm as _CueLlm).prompts.clear();

      await f.ctrl().translateAll();

      expect((f.llm as _CueLlm).prompts, isEmpty);
    });

    test('cancel stops the local pool and a repair resumes', () async {
      await f.ctrl().translateAll();
      await f.db.settingsDao.deleteSetting(
        SettingsKeys.translationCacheVersions.keyFor(await f.aiTrackId()),
      );
      final llm = f.llm as _CueLlm;
      llm.prompts.clear();
      final started = llm.requestStarted = Completer<void>();
      final release = llm.releaseRequests = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final run = f.ctrl().translateAll(force: true);
      await started.future.timeout(const Duration(seconds: 3));
      f.ctrl().cancel();
      await run;
      expect(f.state.phase, FullTranslatePhase.paused);
      expect(f.state.blockReason, FullTranslateBlockReason.stopped);
      expect(llm.prompts.length, lessThan(_primaryLines.length));
      expect(await f.stamp(), isNull);
      expect(
        (await f.aiLines()).every((line) => line.sourceKey == null),
        isTrue,
      );
      release.complete();
      llm.releaseRequests = null;
      await f.ctrl().translateAll();
      expect(f.state.phase, FullTranslatePhase.done);
      expect(
        (await f.aiLines()).every((line) => line.sourceKey != null),
        isTrue,
      );
    });
  });

  group('cloud translation keeps the numbered batch contract', () {
    late _Fixture f;

    setUp(() async {
      f = _Fixture(
        _CueLlm(
          answer: (cue) {
            final lines = cue.split('\n');
            return [
              for (var i = 0; i < lines.length; i++)
                '${i + 1}. 译文${lines[i].replaceFirst(RegExp(r'^\d+\.\s*'), '')}',
            ].join('\n');
          },
        ),
      );
      await f.seed();
      await f.persistEndpoint(_cloudUrl);
    });

    tearDown(() => f.dispose());

    test('lines are merged into numbered batches', () async {
      await f.ctrl().translateAll();

      final prompts = (f.llm as _CueLlm).prompts;
      expect(prompts, hasLength(1), reason: '3 cues fit one cloud batch');
      expect(prompts.single.system, contains('numbering'));
      expect(prompts.single.user.split('\n'), [
        '1. Wake up!',
        '2. I do not miss it.',
        '3. Stop it.',
      ]);
    });

    test('the cloud run identifies the cloud cache', () async {
      await f.ctrl().translateAll();
      expect(await f.stamp(), 'cloud-cue-v1');
    });
  });
}
