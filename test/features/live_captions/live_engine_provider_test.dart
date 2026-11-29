import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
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

class _Streaming implements LiveStreamingAsr {
  bool closed = false;
  @override
  void feedPcm(Uint8List chunk) {}
  @override
  String decodeAndGetText() => '';
  @override
  bool get isEndpoint => false;
  @override
  void reset() {}
  @override
  String finish() => '';
  @override
  void close() => closed = true;
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Set<ComponentKind> installed;
  late List<_Capture> captures;
  late List<String> events;
  var nemotronLoaded = false;
  var sourceLoads = true;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    installed = {};
    captures = [];
    events = [];
    nemotronLoaded = false;
    sourceLoads = true;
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
          ),
        ),
        liveStreamingAsrFactoryProvider.overrideWithValue(
          () => sourceLoads ? _Streaming() : null,
        ),
        liveCaptionCaptureFactoryProvider.overrideWithValue(({
          required ref,
          required source,
          required startedAt,
          required onLine,
          required onFatal,
          required onLevel,
          required streaming,
          required onEngineFailure,
        }) {
          expect(streaming, isA<LiveStreamingAsr>());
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
    'historical Whisper preference resolves without rewriting the DB',
    () async {
      await db.settingsDao.writeSetting(
        SettingsKeys.liveCaptionsEngine,
        'whisper',
      );
      expect(
        await container.read(liveCaptionEngineProvider.future),
        LiveCaptionEngine.nemotron,
      );
      await container
          .read(liveCaptionsControllerProvider.notifier)
          .selectEngine(LiveCaptionEngine.nemotron);
      expect(
        await db.settingsDao.readSetting(SettingsKeys.liveCaptionsEngine),
        'whisper',
      );
      expect(SettingsKeys.liveCaptionsEngine.scope, SettingsScope.device);
    },
  );

  test('missing Nemotron blocks controller and new session', () async {
    final controller = container.read(liveCaptionsControllerProvider.notifier);
    await controller.beginNewSession();
    await controller.start();
    expect(captures, isEmpty);
    expect(container.read(liveCaptionsControllerProvider).session, isNull);
    expect(
      container.read(liveCaptionsControllerProvider).phase,
      LiveCaptionsPhase.error,
    );
    expect(container.read(liveEngineCanStartProvider), isFalse);
  });

  test('installed files with failed load cannot start', () async {
    installed.add(ComponentKind.liveAsr);
    await container.read(liveCaptionsControllerProvider.notifier).start();
    expect(
      container.read(liveEngineReadinessProvider).asData!.value.status,
      LiveEngineStatus.loadFailed,
    );
    expect(captures, isEmpty);
  });

  test('readiness refresh performs native load and enables start', () async {
    final subscription = container.listen(
      liveEngineReadinessProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    expect(
      (await container.read(liveEngineReadinessProvider.future)).ready,
      isFalse,
    );
    installed.add(ComponentKind.liveAsr);
    nemotronLoaded = true;
    expect(
      (await container.read(liveEngineReadinessProvider.notifier).refresh())
          .ready,
      isTrue,
    );
    final controller = container.read(liveCaptionsControllerProvider.notifier);
    await controller.start();
    expect(captures, hasLength(1));
    expect(
      container.read(liveCaptionsControllerProvider).usingStreamingEngine,
      isTrue,
    );
    final old = captures.single;
    final gate = old.stopGate = Completer<void>();
    final stopping = controller.stop();
    await Future<void>.delayed(Duration.zero);
    expect(events, ['started', 'stopping']);
    gate.complete();
    await stopping;
    expect(events, ['started', 'stopping', 'released']);
    expect(
      container.read(liveCaptionsControllerProvider).phase,
      LiveCaptionsPhase.idle,
    );
  });

  test(
    'a second native load failure marks readiness failed before capture',
    () async {
      installed.add(ComponentKind.liveAsr);
      nemotronLoaded = true;
      sourceLoads = false;
      await container.read(liveCaptionsControllerProvider.notifier).start();
      expect(captures, isEmpty);
      expect(
        container.read(liveEngineReadinessProvider).asData!.value.status,
        LiveEngineStatus.loadFailed,
      );
    },
  );

  test('source toggle cannot start an unavailable engine', () async {
    await container
        .read(liveCaptionsControllerProvider.notifier)
        .setMicEnabled(true);
    expect(container.read(liveCaptionsControllerProvider).micEnabled, isFalse);
    expect(captures, isEmpty);
  });
}
