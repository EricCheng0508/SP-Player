import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_controller.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/data/asr_audio_extractor.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/transcript/application/transcript_repository_provider.dart';

void main() {
  final env = Platform.environment;
  final modelRoot = env['SP_QWEN_MODEL_ROOT'];
  final bundleRoot = env['SP_QWEN_BUNDLE_ROOT'];
  final audioPath = env['SP_QWEN_AUDIO'];
  test(
    'real bundled Qwen generates and persists audio-aligned word subtitles',
    () async {
      final source = File(audioPath!);
      expect(source.existsSync(), isTrue);
      final store = ComponentStore(
        rootOverride: modelRoot!,
        bundledRootOverride: bundleRoot!,
      );
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final service = QwenAsrService(store: store, port: port);
      service.activate();
      final db = AppDatabase(executor: NativeDatabase.memory());
      final repository = TranscriptRepository(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          transcriptRepositoryProvider.overrideWithValue(repository),
          asrCapabilityProvider.overrideWithValue(
            LocalQwenAsrCapability(resolveService: () async => service),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await service.stop();
        service.client.close();
        await db.close();
      });
      final asrOnly = await service.ensure(requireAlignment: false);
      expect(asrOnly['runtime_version'], 'qwen-runtime-v2');
      expect(asrOnly['aligner_loaded'], isFalse);
      expect(
        qwenAsrHealthIsReady(
          asrOnly,
          modelDir: service.modelDir,
          requireAlignment: false,
        ),
        isTrue,
      );
      await service.ensure();
      final invalidTask = await service.client.post(
        Uri.parse('${service.baseUrl}/audio/transcriptions'),
        headers: service.headers,
        body: 'not multipart audio',
      );
      expect(invalidTask.statusCode, 422);
      final recovered = await service.ensure();
      expect(
        qwenAsrHealthIsReady(
          recovered,
          modelDir: service.modelDir,
          alignerDir: service.alignerDir,
        ),
        isTrue,
      );
      final now = DateTime.now();
      await db.audioDao.insertRow(
        AudioRow(
          id: 'qwen-real-audio',
          aid: 'qwen-real-audio',
          provider: 'user',
          title: 'Qwen integration fixture',
          description: null,
          thumbnailUrl: null,
          durationSeconds: 8,
          language: 'en',
          translationKey: null,
          sourceText: null,
          voice: null,
          source: null,
          localUri: source.uri.toString(),
          md5: null,
          size: source.lengthSync(),
          mediaUrl: null,
          syncStatus: null,
          serverUpdatedAt: null,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final phases = <String>[];
      final subscription = container.listen(
        asrGenerationControllerProvider('qwen-real-audio'),
        (_, value) {
          final phase = value.valueOrNull?.phase.name;
          if (phase != null && (phases.isEmpty || phases.last != phase)) {
            phases.add(phase);
          }
        },
      );
      addTearDown(subscription.close);
      final watch = Stopwatch()..start();
      final job = await container
          .read(asrGenerationControllerProvider('qwen-real-audio').notifier)
          .generateTranscript(
            language: 'en',
            mediaSourceUri: source.path,
            kind: MediaKind.audio,
          );
      expect(job?.phase, AsrGenerationPhase.success, reason: job?.errorMessage);
      expect(job?.engineName, 'Qwen3-ASR');
      final rows = await db.transcriptDao.listForTarget(
        'Audio',
        'qwen-real-audio',
      );
      expect(rows, hasLength(1));
      final lines = repository.linesForRow(rows.single);
      expect(lines, isNotEmpty);
      final words = lines.expand((line) => line.timeline ?? []).toList();
      expect(words.length, greaterThan(3));
      expect(
        words.every(
          (word) =>
              word.startMs != null &&
              word.startMs! >= 0 &&
              word.durationMs != null &&
              word.durationMs! > 0,
        ),
        isTrue,
      );
      expect(
        words.map((word) => word.durationMs).toSet().length,
        greaterThan(1),
      );
      final session = await db.echoSessionDao.getLatestForTarget(
        'Audio',
        'qwen-real-audio',
      );
      expect(session?.transcriptId, rows.single.id);
      final health = await service.probe();
      expect(health, isNotNull);
      expect(
        qwenAsrHealthIsReady(
          health!,
          modelDir: service.modelDir,
          alignerDir: service.alignerDir,
        ),
        isTrue,
      );
      final resultPath = env['SP_QWEN_RESULT'];
      if (resultPath != null) {
        await File(resultPath).writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'success': true,
            'sampleKind': 'provided-audio',
            'elapsedMs': watch.elapsedMilliseconds,
            'engine': kQwenAsrEngine,
            'alignment': kQwenAlignmentEngine,
            'bundleRoot': bundleRoot,
            'asrOnlyHealth': asrOnly,
            'health': health,
            'phases': phases,
            'savedTrackId': rows.single.id,
            'wordCount': words.length,
            'timeline': lines.map((line) => line.toJson()).toList(),
          }),
        );
      }
    },
    skip:
        !Platform.isWindows ||
            modelRoot == null ||
            bundleRoot == null ||
            audioPath == null
        ? 'Requires SP_QWEN_MODEL_ROOT, SP_QWEN_BUNDLE_ROOT and SP_QWEN_AUDIO.'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
