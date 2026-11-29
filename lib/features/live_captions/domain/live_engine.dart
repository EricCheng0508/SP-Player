import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

enum LiveCaptionEngine {
  nemotron;

  static LiveCaptionEngine fromSetting(String value) => nemotron;

  List<ComponentKind> get components => const [ComponentKind.liveAsr];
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
  const LiveEngineProbe({
    required this.isInstalled,
    required this.loadNemotron,
  });

  final bool Function(ComponentKind) isInstalled;
  final bool Function() loadNemotron;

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
        status: loadNemotron()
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
