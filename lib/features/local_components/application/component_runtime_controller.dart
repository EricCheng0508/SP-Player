import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/component_store.dart';
import '../data/component_runtime_version_reader.dart';
import '../domain/component_catalog.dart';
import '../domain/component_runtime_release.dart';

final runtimeVersionReaderProvider = Provider<RuntimeVersionReader>(
  (ref) => readComponentRuntimeVersion,
);

typedef RuntimeReleaseFetcher =
    Future<ComponentRuntimeRelease> Function(ComponentStore store);
final runtimeReleaseFetcherProvider = Provider<RuntimeReleaseFetcher>(
  (ref) =>
      (store) => store.fetchRuntimeRelease(),
);

final componentRuntimeVersionProvider =
    FutureProvider.family<ComponentRuntimeVersion?, ComponentKind>((
      ref,
      kind,
    ) async {
      await ref.watch(componentRootSettingProvider.future);
      final store = ref.watch(componentStoreProvider);
      final executable = store.installedEntryPath(specOf(kind));
      if (executable == null) return null;
      return ref.watch(runtimeVersionReaderProvider)(executable, kind);
    });

final class ComponentRuntimeReleaseState {
  const ComponentRuntimeReleaseState({
    this.release = kCurrentWhisperRuntimeRelease,
    this.checking = false,
    this.checkedOnline = false,
    this.error,
  });
  final ComponentRuntimeRelease release;
  final bool checking;
  final bool checkedOnline;
  final Object? error;
}

final class ComponentRuntimeController
    extends Notifier<ComponentRuntimeReleaseState> {
  @override
  ComponentRuntimeReleaseState build() => const ComponentRuntimeReleaseState();

  Future<void> checkForUpdates() async {
    if (state.checking) return;
    final previous = state;
    state = ComponentRuntimeReleaseState(
      release: previous.release,
      checking: true,
      checkedOnline: previous.checkedOnline,
    );
    try {
      await ref.read(componentRootSettingProvider.future);
      final release = await ref.read(runtimeReleaseFetcherProvider)(
        ref.read(componentStoreProvider),
      );
      if (!ref.mounted) return;
      state = ComponentRuntimeReleaseState(
        release: release,
        checkedOnline: true,
      );
      ref.invalidate(componentRuntimeVersionProvider);
    } on Object catch (error) {
      if (!ref.mounted) return;
      state = ComponentRuntimeReleaseState(
        release: previous.release,
        checkedOnline: previous.checkedOnline,
        error: error,
      );
    }
  }
}

final componentRuntimeControllerProvider =
    NotifierProvider<ComponentRuntimeController, ComponentRuntimeReleaseState>(
      ComponentRuntimeController.new,
    );
