import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

enum LiveCaptionEngine {
  nemotron,
  whisper;

  static LiveCaptionEngine fromSetting(String value) =>
      value == 'whisper' ? whisper : nemotron;

  List<ComponentKind> get components => switch (this) {
    nemotron => const [ComponentKind.liveAsr],
    whisper => const [ComponentKind.asrRuntime, ComponentKind.asrModel],
  };
}

enum LiveEngineStatus { ready, missingComponents, needsStart, loadFailed }

final class LiveEngineReadiness {
  const LiveEngineReadiness({
    required this.engine,
    required this.status,
    this.missing = const [],
    this.detail,
  });

  final LiveCaptionEngine engine;
  final LiveEngineStatus status;
  final List<ComponentKind> missing;
  final String? detail;

  bool get ready => status == LiveEngineStatus.ready;
}

final class LiveEngineProbe {
  const LiveEngineProbe({
    required this.isInstalled,
    required this.loadNemotron,
    required this.whisperHealth,
    required this.startWhisper,
  });

  final bool Function(ComponentKind) isInstalled;
  final bool Function() loadNemotron;
  final Future<bool> Function() whisperHealth;
  final Future<void> Function() startWhisper;

  Future<LiveEngineReadiness> check(
    LiveCaptionEngine engine, {
    bool activate = false,
  }) async {
    try {
      if (engine == LiveCaptionEngine.whisper && await whisperHealth()) {
        return LiveEngineReadiness(
          engine: engine,
          status: LiveEngineStatus.ready,
        );
      }
      final missing = engine.components.where((k) => !isInstalled(k)).toList();
      if (missing.isNotEmpty) {
        return LiveEngineReadiness(
          engine: engine,
          status: LiveEngineStatus.missingComponents,
          missing: missing,
        );
      }
      if (engine == LiveCaptionEngine.nemotron) {
        return LiveEngineReadiness(
          engine: engine,
          status: loadNemotron()
              ? LiveEngineStatus.ready
              : LiveEngineStatus.loadFailed,
        );
      }
      if (!activate) {
        return LiveEngineReadiness(
          engine: engine,
          status: LiveEngineStatus.needsStart,
        );
      }
      await startWhisper();
      return LiveEngineReadiness(
        engine: engine,
        status: await whisperHealth()
            ? LiveEngineStatus.ready
            : LiveEngineStatus.loadFailed,
      );
    } on Object catch (e) {
      return LiveEngineReadiness(
        engine: engine,
        status: LiveEngineStatus.loadFailed,
        detail: e.toString(),
      );
    }
  }
}

Future<void> switchLiveEngine({
  required Future<void> Function() stop,
  required Future<void> Function() persist,
}) async {
  await stop();
  await persist();
}
