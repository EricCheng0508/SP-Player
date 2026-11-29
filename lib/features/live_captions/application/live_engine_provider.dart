import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/data/local_subgen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_engine.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

export 'package:enjoy_player/features/live_captions/domain/live_engine.dart';

final liveCaptionEngineProvider =
    AsyncNotifierProvider<LiveCaptionEnginePreference, LiveCaptionEngine>(
      LiveCaptionEnginePreference.new,
    );

class LiveCaptionEnginePreference extends AsyncNotifier<LiveCaptionEngine> {
  @override
  Future<LiveCaptionEngine> build() async {
    final db = settingsDatabaseFor(ref, SettingsKeys.liveCaptionsEngine);
    final value = await db.settingsDao.readSetting(
      SettingsKeys.liveCaptionsEngine,
    );
    return LiveCaptionEngine.fromSetting(value);
  }

  Future<void> persistSelection(LiveCaptionEngine engine) async {
    final db = settingsDatabaseFor(ref, SettingsKeys.liveCaptionsEngine);
    await db.settingsDao.writeSetting(
      SettingsKeys.liveCaptionsEngine,
      engine.name,
    );
    state = AsyncData(engine);
  }
}

final liveEngineProbeProvider = FutureProvider<LiveEngineProbe>((ref) async {
  await ref.watch(componentRootSettingProvider.future);
  final store = ref.watch(componentStoreProvider);
  return LiveEngineProbe(
    isInstalled: (kind) => store.isInstalled(specOf(kind)),
    loadNemotron: () {
      final recognizer = SherpaStreamingAsr.tryCreate(store: store);
      if (recognizer == null) return false;
      recognizer.close();
      return true;
    },
    whisperHealth: isLocalWhisperReady,
    startWhisper: () => ensureLocalWhisperService(store: store),
  );
});

final liveEngineReadinessProvider =
    AsyncNotifierProvider<LiveEngineAvailability, LiveEngineReadiness>(
      LiveEngineAvailability.new,
    );

class LiveEngineAvailability extends AsyncNotifier<LiveEngineReadiness> {
  int _revision = 0;

  @override
  Future<LiveEngineReadiness> build() async {
    _revision++;
    ref.watch(
      componentProgressProvider.select(
        (progress) => progress.entries
            .map((e) => '${e.key.name}:${e.value.phase.name}')
            .join(','),
      ),
    );
    final engineFuture = ref.watch(liveCaptionEngineProvider.future);
    final probeFuture = ref.watch(liveEngineProbeProvider.future);
    final engine = await engineFuture;
    return (await probeFuture).check(engine);
  }

  Future<LiveEngineReadiness> refresh({bool activate = false}) async {
    final revision = ++_revision;
    state = const AsyncLoading();
    final engine = await ref.read(liveCaptionEngineProvider.future);
    final probe = await ref.read(liveEngineProbeProvider.future);
    final result = await probe.check(engine, activate: activate);
    if (ref.mounted && revision == _revision) state = AsyncData(result);
    if (result.status == LiveEngineStatus.loadFailed) {
      logNamed('liveCaptions.engine').warning(
        '${engine.name} unavailable: ${result.detail ?? result.status.name}',
      );
    }
    return result;
  }

  void markFailed(LiveCaptionEngine engine, Object error) {
    _revision++;
    state = AsyncData(
      LiveEngineReadiness(
        engine: engine,
        status: LiveEngineStatus.loadFailed,
        detail: error.toString(),
      ),
    );
  }
}

final liveEngineCanStartProvider = Provider<bool>((ref) {
  final selection = ref.watch(liveCaptionEngineProvider);
  final availability = ref.watch(liveEngineReadinessProvider);
  if (selection.isLoading || availability.isLoading) return false;
  final engine = selection.asData?.value;
  final readiness = availability.asData?.value;
  return engine != null && readiness?.engine == engine && readiness!.ready;
});
