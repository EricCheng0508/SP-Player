import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

class _MemorySessions extends LiveCaptionsStore {
  @override
  Future<void> save(LiveCaptionSession session) async {}
}

class _Capture implements LiveCaptionCapture {
  _Capture(this.source, this.events);
  @override
  final LiveCaptionSource source;
  final List<String> events;
  Completer<void>? stopGate;
  bool stopped = false;

  @override
  Future<void> start(String exePath) async {
    events.add('started');
  }

  @override
  Future<void> stop() async {
    if (stopped) return;
    events.add('stopping');
    await stopGate?.future;
    stopped = true;
    events.add('released');
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Set<ComponentKind> installed;
  late List<_Capture> captures;
  late List<String> events;
  var whisperUp = false;
  var nemotronLoaded = false;
  var whisperStarts = 0;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    installed = {};
    captures = [];
    events = [];
    whisperUp = false;
    nemotronLoaded = false;
    whisperStarts = 0;
    container = ProviderContainer(
      overrides: [
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        appDatabaseProvider.overrideWith(
          (_) => throw StateError('wrong settings owner'),
        ),
        componentRootSettingProvider.overrideWith(
          (_) async => 'fake-components-root',
        ),
        liveCaptionsStoreProvider.overrideWithValue(_MemorySessions()),
        liveCaptionCapturePathProvider.overrideWithValue('fake-capture.exe'),
        liveEngineProbeProvider.overrideWith(
          (_) async => LiveEngineProbe(
            isInstalled: installed.contains,
            loadNemotron: () => nemotronLoaded,
            whisperHealth: () async => whisperUp,
            startWhisper: () async {
              whisperStarts++;
              whisperUp = true;
            },
          ),
        ),
        liveCaptionCaptureFactoryProvider.overrideWithValue(({
          required ref,
          required source,
          required startedAt,
          required onLine,
          required onFatal,
          required onLevel,
          required streaming,
          required whisperReady,
          required onEngineFailure,
        }) {
          expect(streaming, isNull);
          final capture = _Capture(source, events);
          captures.add(capture);
          return capture;
        }),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test(
    'selection defaults to Nemotron and persists in the device database',
    () async {
      expect(
        await container.read(liveCaptionEngineProvider.future),
        LiveCaptionEngine.nemotron,
      );
      await container
          .read(liveCaptionsControllerProvider.notifier)
          .selectEngine(LiveCaptionEngine.whisper);
      expect(
        await db.settingsDao.readSetting(SettingsKeys.liveCaptionsEngine),
        'whisper',
      );
      container.invalidate(liveCaptionEngineProvider);
      expect(
        await container.read(liveCaptionEngineProvider.future),
        LiveCaptionEngine.whisper,
      );
      expect(SettingsKeys.liveCaptionsEngine.scope, SettingsScope.device);
      expect(SettingsKeys.isKnown('live_captions.engine'), isTrue);
    },
  );

  test(
    'controller start and new session block missing selected Nemotron',
    () async {
      whisperUp = true;
      final controller = container.read(
        liveCaptionsControllerProvider.notifier,
      );
      await controller.beginNewSession();
      await controller.start();
      expect(captures, isEmpty);
      expect(container.read(liveCaptionsControllerProvider).session, isNull);
      expect(
        container.read(liveCaptionsControllerProvider).phase,
        LiveCaptionsPhase.error,
      );
      expect(
        container.read(liveEngineReadinessProvider).asData!.value.engine,
        LiveCaptionEngine.nemotron,
      );
      expect(container.read(liveEngineCanStartProvider), isFalse);
      expect(whisperStarts, 0);
    },
  );

  test(
    'controller start blocks failed native loading even with ready Whisper',
    () async {
      installed.add(ComponentKind.liveAsr);
      whisperUp = true;
      await container.read(liveCaptionsControllerProvider.notifier).start();
      expect(
        container.read(liveEngineReadinessProvider).asData!.value.status,
        LiveEngineStatus.loadFailed,
      );
      expect(captures, isEmpty);
      expect(whisperStarts, 0);
    },
  );

  test('readiness follows engine selection without explicit refresh', () async {
    whisperUp = true;
    final subscription = container.listen(
      liveEngineReadinessProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    final initial = await container.read(liveEngineReadinessProvider.future);
    expect(initial.engine, LiveCaptionEngine.nemotron);
    expect(initial.ready, isFalse);
    await container
        .read(liveCaptionsControllerProvider.notifier)
        .selectEngine(LiveCaptionEngine.whisper);
    final selected = await container
        .read(liveEngineReadinessProvider.future)
        .timeout(const Duration(seconds: 5));
    expect(selected.engine, LiveCaptionEngine.whisper);
    expect(selected.ready, isTrue);
    expect(container.read(liveEngineCanStartProvider), isTrue);
  });
  test('Whisper missing dependencies block controller start', () async {
    final controller = container.read(liveCaptionsControllerProvider.notifier);
    await controller.selectEngine(LiveCaptionEngine.whisper);
    await controller.start();
    expect(captures, isEmpty);
    expect(whisperStarts, 0);
    expect(container.read(liveEngineReadinessProvider).asData!.value.missing, [
      ComponentKind.asrRuntime,
      ComponentKind.asrModel,
    ]);
  });

  test('compatible Whisper starts capture while Nemotron is absent', () async {
    whisperUp = true;
    final controller = container.read(liveCaptionsControllerProvider.notifier);
    await controller.selectEngine(LiveCaptionEngine.whisper);
    await controller.start();
    expect(captures, hasLength(1));
    expect(
      container.read(liveCaptionsControllerProvider).phase,
      LiveCaptionsPhase.listening,
    );
    expect(
      container.read(liveCaptionsControllerProvider).engine,
      LiveCaptionEngine.whisper,
    );
    expect(
      container.read(liveCaptionsControllerProvider).usingStreamingEngine,
      isFalse,
    );
    expect(whisperStarts, 0);
    await controller.stop();
  });

  test(
    'engine change waits for old capture release before saving selection',
    () async {
      whisperUp = true;
      final controller = container.read(
        liveCaptionsControllerProvider.notifier,
      );
      await controller.selectEngine(LiveCaptionEngine.whisper);
      await controller.start();
      final old = captures.single;
      final gate = old.stopGate = Completer<void>();
      final switching = controller.selectEngine(LiveCaptionEngine.nemotron);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['started', 'stopping']);
      expect(
        await db.settingsDao.readSetting(SettingsKeys.liveCaptionsEngine),
        'whisper',
      );
      gate.complete();
      await switching;
      expect(old.stopped, isTrue);
      expect(
        await db.settingsDao.readSetting(SettingsKeys.liveCaptionsEngine),
        'nemotron',
      );
      expect(
        container.read(liveCaptionsControllerProvider).phase,
        LiveCaptionsPhase.idle,
      );
      expect(captures, hasLength(1));
    },
  );

  test('source toggle cannot start an unavailable selected engine', () async {
    final controller = container.read(liveCaptionsControllerProvider.notifier);
    await controller.setMicEnabled(true);
    expect(container.read(liveCaptionsControllerProvider).micEnabled, isFalse);
    expect(captures, isEmpty);
  });
}
