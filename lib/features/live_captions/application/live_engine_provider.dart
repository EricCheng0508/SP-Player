import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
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

/// Language pin for the streaming engine (`auto` / `zh` / `en`).
final liveCaptionsLanguageProvider =
    AsyncNotifierProvider<LiveCaptionsLanguagePreference, String>(
      LiveCaptionsLanguagePreference.new,
    );

class LiveCaptionsLanguagePreference extends AsyncNotifier<String> {
  @override
  Future<String> build() async {
    final db = settingsDatabaseFor(ref, SettingsKeys.liveCaptionsLanguage);
    final value = await db.settingsDao.readSetting(
      SettingsKeys.liveCaptionsLanguage,
    );
    return switch (value) {
      'zh' || 'en' => value,
      _ => 'auto',
    };
  }

  Future<void> persist(String language) async {
    final db = settingsDatabaseFor(ref, SettingsKeys.liveCaptionsLanguage);
    await db.settingsDao.writeSetting(
      SettingsKeys.liveCaptionsLanguage,
      language,
    );
    state = AsyncData(language);
  }
}

final liveEngineProbeProvider = FutureProvider<LiveEngineProbe>((ref) async {
  await ref.watch(componentRootSettingProvider.future);
  final store = ref.watch(componentStoreProvider);
  return LiveEngineProbe(
    isInstalled: (kind) => store.isInstalled(specOf(kind)),
    // Presence check only: the sidecar loads the 1.7B weights when the session
    // opens, and a real load failure surfaces there.
    loadEngine: () => store.isInstalled(specOf(ComponentKind.qwenAsrModel)),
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
    final result = await (await probeFuture).check(engine);
    // Warm the engine isolate in the background so 新会话/开始监听 doesn't
    // wait for the 0.7 GB model load. Failure surfaces at stream open.
    if (result.ready) unawaited(_prewarm());
    return result;
  }

  Future<void> _prewarm() async {
    try {
      await warmUpQwenAsrService(
        store: ref.read(componentStoreProvider),
        requireAlignment: false,
      );
    } on Object catch (e) {
      logNamed('liveCaptions.engine').fine('engine prewarm failed: $e');
    }
  }

  Future<LiveEngineReadiness> refresh() async {
    final revision = ++_revision;
    state = const AsyncLoading();
    final engine = await ref.read(liveCaptionEngineProvider.future);
    final probe = await ref.read(liveEngineProbeProvider.future);
    final result = await probe.check(engine);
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
