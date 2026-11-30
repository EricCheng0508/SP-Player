import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

enum LiveCaptionEngine {
  /// Native Qwen3-ASR 1.7B streaming session (same weights as batch ASR).
  qwen;

  /// Any persisted legacy value (Nemotron/Whisper) resolves to the only
  /// engine the app ships.
  static LiveCaptionEngine fromSetting(String value) => qwen;

  List<ComponentKind> get components => const [
    ComponentKind.qwenAsrRuntime,
    ComponentKind.qwenAsrModel,
  ];
}

enum LiveEngineStatus { ready, missingComponents, loadFailed }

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
  const LiveEngineProbe({required this.isInstalled, required this.loadEngine});

  final bool Function(ComponentKind) isInstalled;
  final bool Function() loadEngine;

  Future<LiveEngineReadiness> check(LiveCaptionEngine engine) async {
    try {
      final missing = engine.components.where((k) => !isInstalled(k)).toList();
      if (missing.isNotEmpty) {
        return LiveEngineReadiness(
          engine: engine,
          status: LiveEngineStatus.missingComponents,
          missing: missing,
        );
      }
      return LiveEngineReadiness(
        engine: engine,
        status: loadEngine()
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
