import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/local_components/application/component_runtime_controller.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_runtime_release.dart';

void main() {
  test(
    'release is local by default; online checks are explicit and single-flight',
    () async {
      var fetches = 0;
      var serviceStarts = 0;
      final gate = Completer<ComponentRuntimeRelease>();
      final container = ProviderContainer(
        overrides: [
          componentRootSettingProvider.overrideWith(
            (ref) async => 'controller-fixture',
          ),
          runtimeReleaseFetcherProvider.overrideWithValue((store) {
            fetches++;
            return gate.future;
          }),
          qwenAsrServiceProvider.overrideWith((ref) {
            serviceStarts++;
            throw StateError('No model startup during version checks');
          }),
        ],
      );
      addTearDown(container.dispose);
      final initial = container.read(componentRuntimeControllerProvider);
      expect(initial.release.runtimeVersion, 'whisper-context-v2');
      expect(initial.checkedOnline, isFalse);
      expect(fetches, 0);
      final controller = container.read(
        componentRuntimeControllerProvider.notifier,
      );
      final first = controller.checkForUpdates();
      await Future<void>.delayed(Duration.zero);
      await controller.checkForUpdates();
      expect(
        container.read(componentRuntimeControllerProvider).checking,
        isTrue,
      );
      expect(fetches, 1);
      gate.complete(kCurrentWhisperRuntimeRelease);
      await first;
      expect(
        container.read(componentRuntimeControllerProvider).checkedOnline,
        isTrue,
      );
      expect(
        container.read(componentRuntimeControllerProvider).checking,
        isFalse,
      );
      expect(serviceStarts, 0);
    },
  );

  test(
    'failed online check keeps local/cached release and never claims success',
    () async {
      final container = ProviderContainer(
        overrides: [
          componentRootSettingProvider.overrideWith(
            (ref) async => 'controller-fixture',
          ),
          runtimeReleaseFetcherProvider.overrideWithValue(
            (store) async => throw StateError('offline'),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container
          .read(componentRuntimeControllerProvider.notifier)
          .checkForUpdates();
      final state = container.read(componentRuntimeControllerProvider);
      expect(state.release, same(kCurrentWhisperRuntimeRelease));
      expect(state.error, isA<StateError>());
      expect(state.checkedOnline, isFalse);
      expect(state.checking, isFalse);
    },
  );
}
