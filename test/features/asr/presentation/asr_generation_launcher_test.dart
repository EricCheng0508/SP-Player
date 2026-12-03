import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_translation_capability.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/asr_capability.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_request.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_controller.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/data/asr_audio_extractor.dart';
import 'package:enjoy_player/features/asr/presentation/asr_generation_launcher.dart';
import 'package:enjoy_player/features/transcript/application/full_translate_ctrl.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';
import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _epoch = DateTime.utc(2024);

Widget _wrap({
  required ProviderContainer container,
  required Widget child,
  String mediaId = 'm1',
}) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child ?? const SizedBox.shrink(),
      ),
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  launchAsrGeneration(context, ref, mediaId: mediaId),
              child: const Text('launch'),
            ),
          ),
        ),
      ),
    ),
  );
}

ProviderContainer _containerFor(
  AppDatabase db,
  TranscriptRepository repo,
  AsrCapability capability,
) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      transcriptRepositoryProvider.overrideWithValue(repo),
      asrCapabilityProvider.overrideWithValue(capability),
    ],
  );
}

Future<VideoRow> _insertVideo(
  AppDatabase db, {
  String id = 'video-1',
  String language = 'en',
  int durationSeconds = 10,
  String vid = 'aaaaaaaaaaa',
  String provider = 'user',
  String? mediaUrl,
  String? source,
  String? localUri,
}) async {
  final row = VideoRow(
    id: id,
    vid: vid,
    provider: provider,
    title: 'Video $id',
    durationSeconds: durationSeconds,
    language: language,
    mediaUrl: mediaUrl,
    source: source,
    localUri: localUri,
    createdAt: _epoch,
    updatedAt: _epoch,
  );
  await db.videoDao.insertRow(row);
  return row;
}

final class _ResultAsrCapability implements AsrCapability {
  _ResultAsrCapability(this.result);
  final AsrResult result;
  AsrRequest? lastRequest;

  @override
  Future<AsrResult> transcribe(AsrRequest request) async {
    lastRequest = request;
    return result;
  }
}

class _ControlledGeneration extends AsrGenerationController {
  final result = Completer<AsrGenerationJob?>();
  bool started = false;

  @override
  Future<AsrGenerationJob?> generateTranscript({
    String? language,
    bool autoDetect = false,
    String? mediaSourceUri,
    MediaKind kind = MediaKind.video,
  }) {
    started = true;
    return result.future;
  }
}

class _TranslationSpy extends FullTranslateCtrl {
  int calls = 0;
  bool? lastForce;

  @override
  FullTranslateUiState build(String mediaId) => const FullTranslateUiState();

  @override
  Future<void> translateAll({bool force = false}) async {
    calls++;
    lastForce = force;
  }
}

void main() {
  late AppDatabase db;
  late TranscriptRepository repo;
  late Directory tempDir;

  setUp(() async {
    db = AppDatabase(executor: NativeDatabase.memory());
    repo = TranscriptRepository(db);
    tempDir = await Directory.systemTemp.createTemp('asr_launcher_');
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'unsupported source: missing row shows error notice and skips dialog',
    (tester) async {
      final container = _containerFor(
        db,
        repo,
        _ResultAsrCapability(_emptyResult),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrap(container: container, child: const SizedBox()),
      );
      await tester.tap(find.text('launch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(AlertDialog), findsNothing);
      expect(
        container.read(asrGenerationControllerProvider('m1')).valueOrNull,
        isNull,
      );
    },
  );

  testWidgets(
    'unsupported source: YouTube video shows error notice and skips dialog',
    (tester) async {
      await _insertVideo(
        db,
        id: 'yt-1',
        vid: 'dQw4w9WgXcQ',
        provider: 'youtube',
        source: 'youtube',
      );
      final container = _containerFor(
        db,
        repo,
        _ResultAsrCapability(_emptyResult),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrap(container: container, child: const SizedBox(), mediaId: 'yt-1'),
      );
      await tester.tap(find.text('launch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(AlertDialog), findsNothing);
      expect(
        container.read(asrGenerationControllerProvider('yt-1')).valueOrNull,
        isNull,
      );
    },
  );

  testWidgets(
    'unsupported source: local row with an unresolvable file shows the notice',
    (tester) async {
      await _insertVideo(
        db,
        id: 'gone-1',
        localUri: '${tempDir.path}/gone.mp4',
      );
      final container = _containerFor(
        db,
        repo,
        _ResultAsrCapability(_emptyResult),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrap(container: container, child: const SizedBox(), mediaId: 'gone-1'),
      );
      await tester.tap(find.text('launch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(AlertDialog), findsNothing);
      expect(
        container.read(asrGenerationControllerProvider('gone-1')).valueOrNull,
        isNull,
      );
    },
  );

  group('refresh after language dialog', () {
    setUp(() async {
      for (final name in ['refresh.mp4', 'deleted.mp4']) {
        await File(
          '${tempDir.path}/$name',
        ).writeAsBytes(const <int>[0, 1, 2, 3]);
      }
    });

    Future<ProviderContainer> pumpTapAndDialog(
      WidgetTester tester,
      String mediaId,
    ) async {
      final container = _containerFor(
        db,
        repo,
        _ResultAsrCapability(_emptyResult),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _wrap(container: container, child: const SizedBox(), mediaId: mediaId),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('launch'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      return container;
    }

    testWidgets('a duration backfilled while the dialog is open is picked up', (
      tester,
    ) async {
      await _insertVideo(
        db,
        id: 'refresh-1',
        vid: 'local-fingerprint-deadbeefcafebabe1234567890abcdef',
        localUri: '${tempDir.path}/refresh.mp4',
        durationSeconds: 0,
      );

      await pumpTapAndDialog(tester, 'refresh-1');

      final row = await db.videoDao.getById('refresh-1');
      await db.videoDao.insertRow(row!.copyWith(durationSeconds: 1200));

      await tester.runAsync(() async {
        await tester.tap(find.text('OK'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();

      expect(find.text('This may take a while'), findsOneWidget);
    });

    testWidgets(
      'a row deleted while the dialog is open surfaces an error notice',
      (tester) async {
        await _insertVideo(
          db,
          id: 'gone-1',
          vid: 'local-fingerprint-cafebabedeadbeef1234567890abcdef',
          localUri: '${tempDir.path}/deleted.mp4',
          durationSeconds: 10,
        );

        final container = await pumpTapAndDialog(tester, 'gone-1');

        await db.videoDao.deleteId('gone-1');

        await tester.runAsync(() async {
          await tester.tap(find.text('OK'));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();

        expect(find.text('This may take a while'), findsNothing);
        expect(
          container.read(asrGenerationControllerProvider('gone-1')).valueOrNull,
          isNull,
        );
      },
    );
  });

  for (final (label, checked, phase, isPrimary, shouldTranslate) in [
    ('checked success', true, AsrGenerationPhase.success, true, true),
    ('unchecked success', false, AsrGenerationPhase.success, true, false),
    ('checked failure', true, AsrGenerationPhase.error, false, false),
    ('checked cancel', true, AsrGenerationPhase.cancelled, false, false),
    ('changed primary track', true, AsrGenerationPhase.success, false, false),
  ]) {
    testWidgets('translate after recognition: $label', (tester) async {
      const mediaId = 'auto-translate';
      final path = '${tempDir.path}/translate.mp4';
      await tester.runAsync(() async {
        await File(path).writeAsBytes(const [0, 1, 2, 3]);
        await _insertVideo(
          db,
          id: mediaId,
          vid: 'local-fingerprint-deadbeefcafebabe1234567890abcdef',
          localUri: path,
        );
      });
      final generation = _ControlledGeneration();
      final translation = _TranslationSpy();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          transcriptRepositoryProvider.overrideWithValue(repo),
          asrGenerationControllerProvider(
            mediaId,
          ).overrideWith(() => generation),
          fullTranslateCtrlProvider(mediaId).overrideWith(() => translation),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        _wrap(container: container, child: const SizedBox(), mediaId: mediaId),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('launch'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      if (checked) {
        await tester.tap(find.text('Translate after recognition'));
        await tester.pump();
      }
      await tester.runAsync(() async {
        await tester.tap(find.text('OK'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(generation.started, isTrue);
      expect(translation.calls, isZero);
      await tester.pumpWidget(const SizedBox.shrink());

      final trackId = await tester.runAsync(() async {
        return phase == AsrGenerationPhase.success
            ? await repo.upsertAsrGeneratedTrack(
                mediaId: mediaId,
                language: 'en',
                lines: const [
                  TranscriptLine(text: 'Hello.', startMs: 0, durationMs: 1000),
                ],
                activateAsPrimary: isPrimary,
              )
            : null;
      });
      generation.result.complete(
        AsrGenerationJob(
          mediaId: mediaId,
          language: 'en',
          phase: phase,
          trackId: trackId,
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(translation.calls, shouldTranslate ? 1 : 0);
      expect(
        translation.lastForce,
        shouldTranslate ? isTrue : isNull,
        reason: 're-recognition must re-translate a completed cached track',
      );
      expect(tester.takeException(), isNull);
    });
  }

  group('translateAfterRecognition with the real controller', () {
    late AppDatabase cacheDb;
    late TranscriptRepository cacheRepo;
    late ProviderContainer container;
    late ProviderSubscription<FullTranslateUiState> keepAlive;
    late _RecordingLlm llm;
    const mediaId = 'rerecognised';

    setUp(() async {
      cacheDb = AppDatabase(executor: NativeDatabase.memory());
      cacheRepo = TranscriptRepository(cacheDb);
      llm = _RecordingLlm();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(cacheDb),
          deviceGlobalAppDatabaseProvider.overrideWithValue(cacheDb),
          transcriptRepositoryProvider.overrideWithValue(cacheRepo),
          byokSecretStoreProvider.overrideWithValue(_MemorySecrets()),
          appPreferencesCtrlProvider.overrideWith(_NativePrefsCtrl.new),
          translationCapabilityProvider.overrideWithValue(
            ByokTranslationCapability(llm),
          ),
        ],
      );
      keepAlive = container.listen(
        fullTranslateCtrlProvider(mediaId),
        (_, _) {},
      );
      await container
          .read(aiModalityConfigCtrlProvider.notifier)
          .saveModality(
            modality: ModalityKind.llm,
            config: const AIServiceConfig(
              provider: AIProvider.byok,
              llmByok: LlmByokConfig(
                apiSpec: LlmApiSpec.openAiCompatible,
                baseUrl: _cloudTranslationUrl,
                model: 'fixture-model',
              ),
            ),
            apiKey: 'fixture-cloud-key',
          );
    });

    tearDown(() async {
      keepAlive.close();
      container.dispose();
      await cacheDb.close();
    });

    test('a completed cached track is re-translated, not skipped', () async {
      final now = DateTime.utc(2024);
      await cacheDb.videoDao.insertRow(
        VideoRow(
          id: mediaId,
          vid: 'rerecognised',
          provider: 'user',
          title: 'Re-recognised',
          durationSeconds: 10,
          language: 'en',
          source: 'local',
          localUri: '/tmp/rerecognised.mp4',
          createdAt: now,
          updatedAt: now,
        ),
      );
      final trackId = await cacheRepo.upsertAsrGeneratedTrack(
        mediaId: mediaId,
        language: 'en',
        lines: _cachedPrimaryLines,
      );
      expect(trackId, isNotNull);

      await container
          .read(fullTranslateCtrlProvider(mediaId).notifier)
          .translateAll();
      final primedPrompts = llm.prompts.length;
      expect(primedPrompts, greaterThan(0));
      expect(
        container.read(fullTranslateCtrlProvider(mediaId)).phase,
        FullTranslatePhase.done,
      );
      llm.prompts.clear();

      await container
          .read(fullTranslateCtrlProvider(mediaId).notifier)
          .translateAll();
      expect(
        llm.prompts,
        isEmpty,
        reason: 'a plain resume is the no-op this change must not rely on',
      );

      await translateAfterRecognition(
        container: container,
        mediaId: mediaId,
        trackId: trackId!,
      );
      expect(
        llm.prompts,
        hasLength(primedPrompts),
        reason: 'the completed cache must be rewritten after re-recognition',
      );
      final rows = await cacheRepo.transcriptRowsForMedia(mediaId);
      final aiRow = rows.firstWhere((row) => row.referenceId != null);
      expect(cacheRepo.linesForRow(aiRow).map((line) => line.text), [
        '译文:Hello.',
        '译文:Bye.',
      ]);
    });

    test('a track that is no longer primary is left alone', () async {
      final now = DateTime.utc(2024);
      await cacheDb.videoDao.insertRow(
        VideoRow(
          id: mediaId,
          vid: 'rerecognised',
          provider: 'user',
          title: 'Re-recognised',
          durationSeconds: 10,
          language: 'en',
          source: 'local',
          localUri: '/tmp/rerecognised.mp4',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await cacheRepo.upsertAsrGeneratedTrack(
        mediaId: mediaId,
        language: 'en',
        lines: _cachedPrimaryLines,
        activateAsPrimary: false,
      );

      await translateAfterRecognition(
        container: container,
        mediaId: mediaId,
        trackId: 'some-other-track',
      );
      expect(llm.prompts, isEmpty);
    });
  });
}

/// Real `FullTranslateCtrl` over an in-memory DB: the regression the spy cannot
/// see — a completed cached auto-translate track must be rewritten, not
/// no-op'd, when a recognition pass asks for translation.
final class _RecordingLlm implements LlmCapability {
  final prompts = <String>[];

  @override
  Future<String> generateText({
    String? systemPrompt,
    required String userPrompt,
    double? temperature,
    int? maxTokens,
  }) async {
    prompts.add(userPrompt);
    final numbered = <String>[];
    for (final line in userPrompt.split('\n')) {
      final match = RegExp(r'^\s*(\d+)\s*[.)]\s*(.*)$').firstMatch(line);
      if (match == null) return '译文:$userPrompt';
      numbered.add('${match.group(1)}. 译文:${match.group(2)}');
    }
    return numbered.join('\n');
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

class _NativePrefsCtrl extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial
      .copyWith(nativeLanguage: 'zh-CN', learningLanguage: 'en-US');
}

const _cloudTranslationUrl = 'https://example.test/v1';

const _cachedPrimaryLines = [
  TranscriptLine(text: 'Hello.', startMs: 0, durationMs: 1000),
  TranscriptLine(text: 'Bye.', startMs: 1000, durationMs: 1000),
];

const AsrResult _emptyResult = AsrResult(text: '');
