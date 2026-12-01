import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/data/live_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_captions_screen.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _Sessions extends LiveCaptionsStore {
  final saved = <String, LiveCaptionSession>{};
  final operations = <String>[];
  Completer<void>? saveGate;
  Completer<void>? saveEntered;

  @override
  Future<List<LiveCaptionSession>> loadAll() async => saved.values.toList();

  @override
  Future<void> save(LiveCaptionSession session) async {
    if (saveEntered != null && !saveEntered!.isCompleted) {
      saveEntered!.complete();
    }
    await saveGate?.future;
    saved[session.id] = LiveCaptionSession.fromJson(
      jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
    );
    operations.add('save:${session.id}');
  }

  @override
  Future<void> delete(String id) async {
    saved.remove(id);
    operations.add('delete:$id');
  }
}

class _Streaming implements LiveStreamingAsr {
  _Streaming(this.sessionId);

  final String sessionId;
  bool closed = false;
  void Function(String)? onPartial;
  void Function(String)? onFinal;
  void Function(Object)? onFatal;
  @override
  void feedPcm(Uint8List chunk) {}
  @override
  void reset() {}
  @override
  Future<void> finish() async {}
  @override
  void close() => closed = true;

  void emit(String text) => onFinal?.call(text);
  void partial(String text) => onPartial?.call(text);
}

class _Preference extends LiveCaptionEnginePreference {
  @override
  Future<LiveCaptionEngine> build() async => LiveCaptionEngine.qwen;
}

class _Capture implements LiveCaptionCapture {
  _Capture({
    required this.source,
    required this.startedAt,
    required this.streaming,
    required this.onFatal,
    required this.onLevel,
    this.startGate,
    this.startError,
    this.fatalOnStart = false,
  });
  @override
  final LiveCaptionSource source;
  final DateTime startedAt;
  final LiveStreamingAsr streaming;
  final void Function(String) onFatal;
  final void Function(double) onLevel;
  final Completer<void>? startGate;
  final Object? startError;
  final bool fatalOnStart;
  Completer<void>? stopGate;
  final entered = Completer<void>();
  final stopEntered = Completer<void>();
  bool stopped = false;

  @override
  Future<void> start(String exePath) async {
    entered.complete();
    onLevel(1500);
    await startGate?.future;
    if (startError != null) throw startError!;
    if (fatalOnStart) onFatal('capture exited during start');
  }

  @override
  Future<void> stop() async {
    if (stopped) return;
    if (!stopEntered.isCompleted) stopEntered.complete();
    await stopGate?.future;
    stopped = true;
    streaming.close();
  }

  void emit(String text) => (streaming as _Streaming).emit(text);
}

class _Controller extends LiveCaptionsController {
  void forcePhase(LiveCaptionsPhase phase) =>
      state = state.copyWith(phase: phase);
}

class _Fixture {
  _Fixture() {
    container = ProviderContainer(
      overrides: [
        cloudLlmConfigStateProvider.overrideWith(
          (_) async =>
              const CloudLlmConfigState(config: null, configured: false),
        ),
        deviceGlobalAppDatabaseProvider.overrideWith(
          (_) => throw StateError('unexpected device DB'),
        ),
        appDatabaseProvider.overrideWith(
          (_) => throw StateError('unexpected session DB'),
        ),
        liveCaptionEngineProvider.overrideWith(_Preference.new),
        liveCaptionsControllerProvider.overrideWith(_Controller.new),
        componentRootSettingProvider.overrideWith(
          (_) async => 'fake-components',
        ),
        componentInstalledProvider.overrideWithValue(const {}),
        liveCaptionsStoreProvider.overrideWithValue(store),
        liveCaptionCapturePathProvider.overrideWithValue('fake-capture.exe'),
        liveEngineProbeProvider.overrideWith(
          (_) async => LiveEngineProbe(
            isInstalled: (_) => ready,
            loadEngine: () => ready,
          ),
        ),
        liveStreamingAsrFactoryProvider.overrideWithValue(({
          required sessionId,
          required onPartial,
          required onFinal,
          required onFatal,
        }) async {
          if (!ready) return null;
          final fake = _Streaming(sessionId)
            ..onPartial = onPartial
            ..onFinal = onFinal
            ..onFatal = onFatal;
          streams.add(fake);
          sessionIds.add(sessionId);
          return fake;
        }),
        liveCaptionCaptureFactoryProvider.overrideWithValue(({
          required ref,
          required source,
          required startedAt,
          required onFatal,
          required onLevel,
          required streaming,
        }) {
          final capture = _Capture(
            source: source,
            startedAt: startedAt,
            streaming: streaming,
            onFatal: onFatal,
            onLevel: onLevel,
            startGate: startGate,
            startError: failSource == source
                ? StateError('device unavailable')
                : null,
            fatalOnStart: fatalOnStart,
          );
          captures.add(capture);
          return capture;
        }),
      ],
    );
    controller.setTranslate(false);
  }

  late final ProviderContainer container;
  final store = _Sessions();
  final captures = <_Capture>[];
  final streams = <_Streaming>[];
  final sessionIds = <String>[];
  bool ready = true;
  bool fatalOnStart = false;
  LiveCaptionSource? failSource;
  Completer<void>? startGate;
  _Controller get controller =>
      container.read(liveCaptionsControllerProvider.notifier) as _Controller;
  LiveCaptionsState get state => container.read(liveCaptionsControllerProvider);

  Future<void> start() async {
    await controller.beginNewSession();
    await controller.start();
  }

  Future<void> flush() => Future<void>.delayed(Duration.zero);

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var attempt = 0; attempt < 50 && !done(); attempt++) {
      await tester.pump();
      await tester.runAsync(flush);
    }
    expect(done(), isTrue);
  }

  Future<void> pump(
    WidgetTester tester, {
    bool sessionView = true,
    bool reducedMotion = false,
  }) async {
    await tester.runAsync(
      () => container.read(liveEngineReadinessProvider.future),
    );
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [EnjoyThemeTokens.build(scheme)],
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reducedMotion),
            child: child!,
          ),
          home: const Scaffold(body: LiveCaptionsScreen()),
        ),
      ),
    );
    await tester.pump();
    if (sessionView) {
      container.read(liveCaptionsViewingIdProvider.notifier).state =
          state.session?.id;
    }
    await tester.pump();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  void dispose() {
    startGate?.completeIfPending();
    store.saveGate?.completeIfPending();
    for (final capture in captures) {
      capture.stopGate?.completeIfPending();
    }
    container.dispose();
  }
}

extension on Completer<void> {
  void completeIfPending() {
    if (!isCompleted) complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture f;
  setUp(() => f = _Fixture());
  tearDown(() => f.dispose());

  test(
    'delete during gated start cancels registration and late callbacks',
    () async {
      await f.controller.beginNewSession();
      f.startGate = Completer<void>();
      final starting = f.controller.start();
      await f.flush();
      final capture = f.captures.single;
      await capture.entered.future;
      final session = f.state.session!;
      final deleting = f.controller.deleteSession(session);
      capture.emit('must not persist');
      f.startGate!.complete();
      await Future.wait([
        starting,
        deleting,
      ]).timeout(const Duration(seconds: 3));
      expect(capture.stopped, isTrue);
      expect((capture.streaming as _Streaming).closed, isTrue);
      expect(f.state.session, isNull);
      expect(f.state.phase, LiveCaptionsPhase.idle);
      expect(f.state.systemActive, isFalse);
      capture.emit('late caption');
      capture.onLevel(3000);
      capture.onFatal('late failure');
      await f.flush();
      expect(f.store.saved, isEmpty);
      expect(f.store.operations, ['delete:${session.id}']);
      expect(f.controller.systemLevel.value, 0);
      expect(f.state.error, isNull);
    },
  );

  test('delete cleans actual resources even if the phase says error', () async {
    await f.controller.setMicEnabled(true);
    await f.start();
    final session = f.state.session!;
    f.controller.forcePhase(LiveCaptionsPhase.error);
    await f.controller.deleteSession(session);
    expect(f.captures.every((c) => c.stopped), isTrue);
    expect(f.state.session, isNull);
    expect(f.state.phase, LiveCaptionsPhase.idle);
    expect(f.store.saved, isEmpty);
  });

  test(
    'new session after deletion has a distinct identity and starts normally',
    () async {
      await f.start();
      final old = f.state.session!;
      await f.controller.deleteSession(old);
      await f.start();
      expect(f.state.session!.id, isNot(old.id));
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(f.captures.last.stopped, isFalse);
      expect(f.store.saved.keys, isNot(contains(old.id)));
    },
  );

  test(
    'native failure releases capture and is not reported as an audio device error',
    () async {
      await f.start();
      f.streams.single.onFatal!(StateError('native decoder failed'));
      await f.flush();
      expect(f.captures.single.stopped, isTrue);
      expect(f.state.phase, LiveCaptionsPhase.error);
      expect(f.state.error, isNull);
      expect(f.container.read(liveEngineCanStartProvider), isFalse);
      await f.controller.start();
      expect(f.state.phase, LiveCaptionsPhase.listening);
    },
  );

  test('new-session readiness failure releases every old capture', () async {
    await f.controller.setMicEnabled(true);
    await f.start();
    final old = f.state.session!;
    f.ready = false;
    await f.controller.beginNewSession();
    expect(f.state.phase, LiveCaptionsPhase.error);
    expect(f.state.session, same(old));
    expect(old.endedAt, isNotNull);
    expect(f.captures.every((c) => c.stopped), isTrue);
    expect(f.state.systemActive || f.state.micActive, isFalse);
    expect(f.controller.systemLevel.value, 0);
    expect(f.controller.micLevel.value, 0);
    await f.controller.stop();
    expect(f.captures.every((c) => c.stopped), isTrue);
  });

  test(
    'last disabled source becomes idle and clears meter without rewriting history',
    () async {
      await f.start();
      final session = f.state.session!;
      await f.controller.setSystemEnabled(false);
      expect(f.captures.single.stopped, isTrue);
      expect(f.state.phase, LiveCaptionsPhase.idle);
      expect(f.state.systemEnabled || f.state.micEnabled, isFalse);
      expect(f.state.systemActive || f.state.micActive, isFalse);
      expect(f.controller.systemLevel.value, 0);
      expect(session.endedAt, isNotNull);
      expect(session.sources, [LiveCaptionSource.system]);
      f.captures.single.onLevel(3000);
      expect(f.controller.systemLevel.value, 0);
      await f.controller.start();
      expect(f.state.errorKind, LiveCaptionsErrorKind.sourceRequired);
      expect(f.captures, hasLength(1));
    },
  );

  test(
    'delete waits for already pending saves and suppresses stop flush',
    () async {
      await f.start();
      final session = f.state.session!;
      f.store.saveGate = Completer<void>();
      f.store.saveEntered = Completer<void>();
      f.captures.single.emit('pending save');
      await f.store.saveEntered!.future;
      final deleting = f.controller.deleteSession(session);
      await f.flush();
      expect(f.captures.single.stopped, isTrue);
      f.captures.single.emit('late flush');
      expect(f.store.operations.last, isNot(startsWith('delete:')));
      f.store.saveGate!.complete();
      await deleting;
      expect(f.store.saved, isEmpty);
      expect(f.store.operations.last, 'delete:${session.id}');
    },
  );

  test(
    'stop then continue keeps captions and session-relative time with new sources',
    () async {
      await f.start();
      final session = f.state.session!;
      f.captures.single.emit('existing caption');
      await f.controller.stop();
      expect(session.lines, isNotEmpty);
      expect(session.endedAt, isNotNull);
      await f.controller.setSystemEnabled(false);
      await f.controller.setMicEnabled(true);
      await f.controller.start();
      expect(f.state.session, same(session));
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(session.endedAt, isNull);
      expect(session.lines.any((l) => l.text == 'existing caption'), isTrue);
      expect(session.sources, [
        LiveCaptionSource.system,
        LiveCaptionSource.mic,
      ]);
      expect(f.state.systemActive, isFalse);
      expect(f.state.micActive, isTrue);
      final resumed = f.captures.last;
      expect(resumed.startedAt, session.startedAt);
      resumed.emit('continued caption');
      expect(
        session.lines.last.offsetSeconds,
        greaterThanOrEqualTo(
          session.lines[session.lines.length - 2].offsetSeconds,
        ),
      );
      await f.controller.stop();
      expect(f.store.saved[session.id]!.endedAt, isNotNull);
    },
  );

  test(
    'capture start throw releases resource and preserves an actionable error',
    () async {
      f.failSource = LiveCaptionSource.system;
      await f.start();
      expect(f.state.phase, LiveCaptionsPhase.error);
      expect(f.state.error, contains('device unavailable'));
      expect(f.state.errorKind, LiveCaptionsErrorKind.capture);
      expect(f.captures.single.stopped, isTrue);
      expect(f.controller.systemLevel.value, 0);
      expect(f.container.read(liveEngineCanStartProvider), isTrue);
      f.controller.touch();
      expect(f.state.error, contains('device unavailable'));
      f.failSource = null;
      await f.controller.start();
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(f.state.error, isNull);
    },
  );

  test(
    'onFatal during pending start stops registered run and allows retry',
    () async {
      f.fatalOnStart = true;
      await f.start();
      await f.flush();
      expect(f.captures.single.stopped, isTrue);
      expect(f.state.phase, LiveCaptionsPhase.error);
      expect(f.state.error, 'capture exited during start');
      expect(f.state.systemActive, isFalse);
      f.fatalOnStart = false;
      await f.controller.start();
      expect(f.state.error, isNull);
      expect(f.state.phase, LiveCaptionsPhase.listening);
    },
  );

  test(
    'stale callbacks after a new session cannot stop or append to it',
    () async {
      await f.start();
      final oldCapture = f.captures.single;
      await f.controller.beginNewSession();
      await f.controller.start();
      final session = f.state.session!;
      final count = session.lines.length;
      oldCapture.emit('stale caption');
      oldCapture.onFatal('stale fatal');
      oldCapture.emit('stale caption dup');
      await f.flush();
      expect(session.lines, hasLength(count));
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(f.captures.last.stopped, isFalse);
      expect(f.container.read(liveEngineCanStartProvider), isTrue);
    },
  );

  test('queued repeated start does not create duplicate runs', () async {
    await f.controller.beginNewSession();
    f.startGate = Completer<void>();
    final first = f.controller.start();
    await f.flush();
    final repeated = f.controller.start();
    expect(f.state.busy, isTrue);
    f.startGate!.complete();
    await Future.wait([first, repeated]);
    expect(f.captures, hasLength(1));
    expect(f.state.phase, LiveCaptionsPhase.listening);
  });

  testWidgets(
    'nonempty stopped session exposes continue and disables transitional buttons',
    (tester) async {
      await tester.runAsync(f.start);
      await tester.runAsync(() => f.controller.stop());
      final session = f.state.session!;
      expect(session.lines, isNotEmpty);
      await f.pump(tester);
      final resume = find.byKey(const ValueKey('live-resume'));
      expect(resume, findsOneWidget);
      expect(find.text('Continue listening'), findsOneWidget);
      expect(tester.widget<FilledButton>(resume).onPressed, isNotNull);
      f.startGate = Completer<void>();
      await tester.runAsync(() async {
        await tester.tap(resume);
        await f.flush();
      });
      await tester.pump();
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.starting);
      final stop = find.byKey(const ValueKey('live-stop'));
      expect(tester.widget<OutlinedButton>(stop).onPressed, isNull);
      await tester.runAsync(() async {
        f.startGate!.complete();
        await f.flush();
      });
      await tester.pump();
      final run = f.captures.last;
      run.stopGate = Completer<void>();
      late Future<void> stopping;
      await tester.runAsync(() async {
        stopping = f.controller.stop();
        await f.flush();
      });
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.stopping);
      expect(tester.widget<OutlinedButton>(stop).onPressed, isNull);
      expect(resume, findsNothing);
      await tester.runAsync(() async {
        run.stopGate!.complete();
        await stopping;
      });
      await tester.pump();
      expect(resume, findsOneWidget);
      expect(f.state.session, same(session));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'start failure is shown separately from model ready with working retry',
    (tester) async {
      f.failSource = LiveCaptionSource.system;
      await tester.runAsync(f.start);
      await f.pump(tester);
      expect(find.text('Ready'), findsOneWidget);
      expect(find.text('Audio capture failed'), findsOneWidget);
      expect(find.byKey(const ValueKey('live-capture-error')), findsOneWidget);
      await tester.tap(find.text('Capture error details'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('device unavailable'), findsOneWidget);
      f.failSource = null;
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('live-resume')));
        await f.flush();
      });
      await tester.pump();
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(find.byKey(const ValueKey('live-capture-error')), findsNothing);
      await tester.runAsync(() => f.controller.stop());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'fatal capture error and retry remain visible after caption events',
    (tester) async {
      await tester.runAsync(f.start);
      await tester.runAsync(() async {
        f.captures.single.onFatal('audio device disconnected');
        await f.flush();
      });
      await tester.pump();
      await f.pump(tester);
      expect(find.text('Audio capture failed'), findsOneWidget);
      expect(find.text('Retry listening'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('live-resume')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('Capture error details'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('audio device disconnected'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'current source header uses active flags and stopped view uses enabled flags',
    (tester) async {
      await tester.runAsync(() => f.controller.setMicEnabled(true));
      f.failSource = LiveCaptionSource.system;
      await tester.runAsync(f.start);
      final session = f.state.session!;
      await f.pump(tester);
      expect(find.text('Listening · Microphone'), findsOneWidget);
      expect(session.sources, contains(LiveCaptionSource.system));
      await tester.runAsync(() => f.controller.setMicEnabled(false));
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.idle);
      await tester.runAsync(() => f.controller.setSystemEnabled(false));
      await tester.pump();
      expect(find.text('Stopped · No source selected'), findsOneWidget);
      expect(
        session.sources,
        containsAll([LiveCaptionSource.system, LiveCaptionSource.mic]),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'home shows capture error and retry when current session failed',
    (tester) async {
      f.failSource = LiveCaptionSource.system;
      await tester.runAsync(f.start);
      await f.pump(tester, sessionView: false);
      expect(find.text('Audio capture failed'), findsOneWidget);
      final retry = find.byKey(const ValueKey('live-home-retry'));
      expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      f.failSource = null;
      await tester.runAsync(() async {
        await tester.tap(retry);
        await f.flush();
      });
      await tester.pump();
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.listening);
      expect(
        f.container.read(liveCaptionsViewingIdProvider),
        f.state.session!.id,
      );
      await tester.runAsync(() => f.controller.stop());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('partial capture failure can retry without losing captions', (
    tester,
  ) async {
    await tester.runAsync(() => f.controller.setMicEnabled(true));
    f.failSource = LiveCaptionSource.system;
    await tester.runAsync(f.start);
    final session = f.state.session!;
    f.captures.last.emit('caption before retry');
    await f.pump(tester);
    expect(
      find.text(
        'One audio source could not start; other sources are still listening',
      ),
      findsOneWidget,
    );
    f.failSource = null;
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('live-home-retry')));
      await f.flush();
    });
    await f.waitFor(
      tester,
      () =>
          f.state.phase == LiveCaptionsPhase.listening &&
          f.state.systemActive &&
          f.state.micActive,
    );
    await tester.pump();
    expect(f.state.session, same(session));
    expect(
      session.lines.any((line) => line.text == 'caption before retry'),
      isTrue,
    );
    expect(session.endedAt, isNull);
    expect(f.state.systemActive && f.state.micActive, isTrue);
    expect(f.state.error, isNull);
    await tester.runAsync(() => f.controller.stop());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'new-session start failure opens the session with an actionable error',
    (tester) async {
      f.failSource = LiveCaptionSource.system;
      await f.pump(tester, sessionView: false);
      await tester.runAsync(() async {
        await tester.tap(find.text('新会话'));
        await f.flush();
      });
      await f.waitFor(
        tester,
        () =>
            f.state.phase == LiveCaptionsPhase.error &&
            f.state.session != null &&
            f.container.read(liveCaptionsViewingIdProvider) ==
                f.state.session!.id,
      );
      await tester.pump();
      expect(f.state.phase, LiveCaptionsPhase.error);
      expect(
        f.container.read(liveCaptionsViewingIdProvider),
        f.state.session!.id,
      );
      expect(find.text('Audio capture failed'), findsOneWidget);
      expect(find.byKey(const ValueKey('live-resume')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('tapping 新会话 enters the session view immediately', (
    tester,
  ) async {
    await f.pump(tester, sessionView: false);
    await tester.runAsync(() async {
      await tester.tap(find.text('新会话'));
      await f.flush();
    });
    await f.waitFor(
      tester,
      () => f.container.read(liveCaptionsViewingIdProvider) != null,
    );
    expect(
      f.container.read(liveCaptionsViewingIdProvider),
      f.state.session?.id,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('开始监听系统声音或麦克风'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('mixed bubble failure remains retryable with reduced motion', (
    tester,
  ) async {
    await tester.runAsync(f.start);
    f.controller.setTranslate(true);
    f.state.session!.lines.addAll([
      LiveCaptionLine(
        offsetSeconds: 0,
        source: LiveCaptionSource.system,
        text: 'first failed caption',
        failedTranslation: true,
      ),
      LiveCaptionLine(
        offsetSeconds: 1,
        source: LiveCaptionSource.system,
        text: 'second successful caption',
        translation: '第二句',
      ),
    ]);
    f.controller.touch();
    await f.pump(tester, reducedMotion: true);
    expect(find.text('Translation failed'), findsWidgets);
    expect(find.text('Retry translation'), findsOneWidget);
    final sizes = tester.widgetList<AnimatedSize>(find.byType(AnimatedSize));
    expect(sizes, isNotEmpty);
    expect(sizes.every((size) => size.duration == Duration.zero), isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
  });

  test('each capture source gets its own recognizer session', () async {
    await f.controller.setMicEnabled(true);
    await f.start();
    expect(f.captures, hasLength(2));
    expect(
      f.state.systemActive && f.state.micActive,
      isTrue,
      reason: 'both sources must be listening',
    );
    expect(f.state.phase, LiveCaptionsPhase.listening);
    expect(f.captures.every((capture) => !capture.stopped), isTrue);
    // One stream per source, each with its own sidecar identity: a shared
    // stream could not attribute a callback and stamped the first source.
    expect(f.streams, hasLength(2));
    expect(f.sessionIds, ['system', 'mic']);
    expect(f.streams.map((s) => s.sessionId), ['system', 'mic']);

    await f.controller.setSystemEnabled(false);
    await f.flush();
    expect(f.state.systemActive, isFalse, reason: 'system stopped');
    expect(f.state.micActive, isTrue, reason: 'mic still listening');
    expect(f.streams.first.closed, isTrue, reason: 'system stream released');
    expect(f.streams.last.closed, isFalse, reason: 'mic stream untouched');

    await f.controller.stop();
    await f.flush();
    expect(f.streams.last.closed, isTrue);
  });

  test('a mic line is attributed to mic, not to the first source', () async {
    await f.controller.setMicEnabled(true);
    await f.start();
    final system = f.streams.first;
    final mic = f.streams.last;
    system.emit('from the speakers');
    mic.emit('into the microphone');
    await f.flush();
    final lines = f.state.session!.lines.where((l) => l.event == null).toList();
    expect(lines.map((l) => '${l.source.name}:${l.text}'), [
      'system:from the speakers',
      'mic:into the microphone',
    ]);
    // Partials are tracked per source too.
    system.partial('speaker partial');
    mic.partial('mic partial');
    await f.flush();
    expect(f.state.partialText[LiveCaptionSource.system], 'speaker partial');
    expect(f.state.partialText[LiveCaptionSource.mic], 'mic partial');
  });

  test('a repeated utterance in one source is kept', () async {
    await f.start();
    final system = f.streams.single;
    system.emit('请再说一遍');
    system.emit('请再说一遍');
    await f.flush();
    final lines = f.state.session!.lines
        .where((l) => l.event == null)
        .map((l) => l.text)
        .toList();
    expect(lines, ['请再说一遍', '请再说一遍']);
  });
}
