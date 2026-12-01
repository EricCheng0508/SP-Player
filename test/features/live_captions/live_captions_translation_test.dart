import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_captions_screen.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _Llm implements LlmCapability {
  final requests = <List<ChatMessage>>[];
  Future<String> Function(List<ChatMessage>) reply = (_) async => '译文';

  @override
  Future<String> generateChatCompletion({
    required List<ChatMessage> messages,
    double? temperature,
    int? maxTokens,
    Map<String, dynamic>? responseFormat,
  }) {
    requests.add(messages);
    return reply(messages);
  }

  @override
  Future<String> generateText({
    String? systemPrompt,
    required String userPrompt,
    double? temperature,
    int? maxTokens,
  }) => throw StateError('unexpected generateText');
}

class _Sessions extends LiveCaptionsStore {
  final savedIds = <String>[];

  @override
  Future<void> save(LiveCaptionSession session) async =>
      savedIds.add(session.id);

  @override
  Future<void> delete(String id) async =>
      savedIds.removeWhere((saved) => saved == id);
}

LiveCaptionSession _session(String id) => LiveCaptionSession(
  id: id,
  startedAt: DateTime(2026),
  sources: [LiveCaptionSource.system],
);

class _Controller extends LiveCaptionsController {
  _Controller(this.initial);
  final LiveCaptionSession initial;

  @override
  LiveCaptionsState build() {
    super.build();
    return LiveCaptionsState(session: initial, engine: LiveCaptionEngine.qwen);
  }

  void replaceSession(LiveCaptionSession session) =>
      state = state.copyWith(session: session);
}

CloudLlmConfigState _config(
  String endpoint, {
  bool configured = true,
  String model = 'model',
}) => CloudLlmConfigState(
  config: LlmByokConfig(
    apiSpec: LlmApiSpec.openAiCompatible,
    baseUrl: endpoint,
    model: model,
  ),
  configured: configured,
);

class _Fixture {
  _Fixture() {
    container = ProviderContainer(
      overrides: [
        liveCaptionsControllerProvider.overrideWith(() => _Controller(initial)),
        liveCaptionsStoreProvider.overrideWithValue(store),
        llmCapabilityProvider.overrideWithValue(llm),
        cloudLlmConfigStateProvider.overrideWith((_) => configLoader()),
        componentRootSettingProvider.overrideWith(
          (_) async => 'fake-components',
        ),
        componentInstalledProvider.overrideWith((_) => installed),
      ],
    );
  }

  final initial = _session('initial');
  final store = _Sessions();
  final llm = _Llm();
  Future<CloudLlmConfigState> Function() configLoader = () async =>
      _config('https://example.test/v1');
  Map<ComponentKind, bool> installed = {};
  late final ProviderContainer container;
  bool disposed = false;
  _Controller get controller =>
      container.read(liveCaptionsControllerProvider.notifier) as _Controller;
  LiveCaptionsState get state => container.read(liveCaptionsControllerProvider);

  LiveCaptionLine queue(String text) {
    final line = LiveCaptionLine(
      offsetSeconds: state.session!.lines.length.toDouble(),
      source: LiveCaptionSource.system,
      text: text,
    );
    state.session!.lines.add(line);
    controller.queueTranslation(line);
    controller.touch();
    return line;
  }

  Future<void> pumpStatus(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    double width = 800,
    double scale = 1,
    bool reducedMotion = false,
    Locale locale = const Locale('en'),
  }) async {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF7B61FF),
      brightness: brightness,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [EnjoyThemeTokens.build(scheme)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: reducedMotion,
                ),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: Consumer(
                      builder: (context, ref, _) => LiveCaptionsStatusBar(
                        state: ref.watch(liveCaptionsControllerProvider),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  void dispose() {
    if (disposed) return;
    disposed = true;
    container.dispose();
  }
}

void main() {
  late _Fixture f;
  setUp(() => f = _Fixture());
  tearDown(() => f.dispose());

  testWidgets(
    'batch reordered identifiers map to their original lines and persist',
    (tester) async {
      f.llm.reply = (_) async => '2. 第二句\n1. 第一句';
      final first = f.queue('first');
      final second = f.queue('second');
      await tester.pump(const Duration(milliseconds: 500));
      expect(f.llm.requests, hasLength(1));
      expect(f.llm.requests.single.last.content, '1. first\n2. second');
      expect(first.translation, '第一句');
      expect(second.translation, '第二句');
      expect(first.failedTranslation || second.failedTranslation, isFalse);
      expect(f.store.savedIds, ['initial']);
    },
  );

  for (final invalid in [
    '1. 错误\n1. 重复',
    '1. 错误\n2. 错误\n额外解释',
    '1. 错误\n3. 错误',
    '1. 错误\n2. ',
  ]) {
    testWidgets(
      'invalid batch falls back without assigning ambiguous values: $invalid',
      (tester) async {
        f.llm.reply = (messages) async {
          final input = messages.last.content;
          return input.startsWith('1. ') ? invalid : '译：$input';
        };
        final first = f.queue('first');
        final second = f.queue('second');
        await tester.pump(const Duration(milliseconds: 500));
        expect(f.llm.requests.map((messages) => messages.last.content), [
          '1. first\n2. second',
          'first',
          'second',
        ]);
        expect(first.translation, '译：first');
        expect(second.translation, '译：second');
      },
    );
  }

  testWidgets(
    'batch exception falls back and empty single reply becomes retryable failure',
    (tester) async {
      f.llm.reply = (messages) async {
        if (messages.last.content.startsWith('1. '))
          throw StateError('mock failure');
        return messages.last.content == 'first' ? ' ' : '第二句';
      };
      final first = f.queue('first');
      final second = f.queue('second');
      await tester.pump(const Duration(milliseconds: 500));
      expect(first.translation, isNull);
      expect(first.failedTranslation, isTrue);
      expect(second.translation, '第二句');
      f.llm.reply = (_) async => '第一句重试';
      await f.controller.retryTranslation(first);
      expect(first.failedTranslation, isFalse);
      await tester.pump(const Duration(milliseconds: 500));
      expect(first.translation, '第一句重试');
      expect(first.failedTranslation, isFalse);
    },
  );

  for (final batch in [false, true]) {
    testWidgets(
      'late ${batch ? 'batch' : 'single'} result cannot mutate a replaced session or strand new work',
      (tester) async {
        final gate = Completer<String>();
        f.llm.reply = (_) =>
            f.llm.requests.length == 1 ? gate.future : Future.value('新译文');
        final old = f.queue('old');
        final other = batch ? f.queue('other') : null;
        await tester.pump(const Duration(milliseconds: 500));
        f.controller.replaceSession(_session('replacement'));
        final fresh = f.queue('fresh');
        await tester.pump(const Duration(milliseconds: 500));
        gate.complete(batch ? '1. 旧译文\n2. 另一旧译文' : '旧译文');
        await tester.pump();
        expect(old.translation, isNull);
        expect(other?.translation, isNull);
        expect(old.failedTranslation, isFalse);
        expect(fresh.translation, '新译文');
        expect(f.store.savedIds, ['replacement']);
        expect(f.llm.requests, hasLength(2));
      },
    );
  }

  testWidgets('late failed request does not mark the old session failed', (
    tester,
  ) async {
    final gate = Completer<String>();
    f.llm.reply = (_) => gate.future;
    final old = f.queue('old');
    await tester.pump(const Duration(milliseconds: 500));
    f.controller.replaceSession(_session('replacement'));
    gate.completeError(StateError('late mock failure'));
    await tester.pump();
    expect(old.failedTranslation, isFalse);
    expect(f.store.savedIds, isEmpty);
  });

  testWidgets(
    'deleted and disposed sessions reject late results without resurrection',
    (tester) async {
      final gate = Completer<String>();
      f.llm.reply = (_) => gate.future;
      final old = f.queue('old');
      await tester.pump(const Duration(milliseconds: 500));
      await f.controller.deleteSession(f.initial);
      f.dispose();
      gate.complete('迟到译文');
      await tester.pump();
      expect(old.translation, isNull);
      expect(f.store.savedIds, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('translation off and detached lines never enter the queue', (
    tester,
  ) async {
    f.controller.setTranslate(false);
    final line = f.queue('off');
    await tester.pump(const Duration(milliseconds: 600));
    expect(line.translation, isNull);
    f.controller.setTranslate(true);
    final detached = LiveCaptionLine(
      offsetSeconds: 0,
      source: LiveCaptionSource.system,
      text: 'detached',
      failedTranslation: true,
    );
    f.controller.queueTranslation(detached);
    await f.controller.retryTranslation(detached);
    await tester.pump(const Duration(milliseconds: 600));
    expect(f.llm.requests, isEmpty);
    expect(detached.failedTranslation, isTrue);
  });

  for (final endpoint in [
    'https://example.test/v1',
    'http://localhost:11434/v1',
    'http://127.0.0.2:1234/v1',
    'http://[::1]:1234/v1',
  ]) {
    test('readiness classifies hydrated endpoint $endpoint', () async {
      f.configLoader = () async => _config(endpoint);
      expect(
        await f.container.read(liveTranslationReadinessProvider.future),
        endpoint.startsWith('https:')
            ? LiveTranslationReadiness.remoteReady
            : LiveTranslationReadiness.localReady,
      );
    });
  }

  test(
    'configured flag is not inferred from an endpoint or translation toggle',
    () async {
      f.configLoader = () async =>
          _config('https://example.test/v1', configured: false);
      expect(f.state.translate, isTrue);
      expect(
        await f.container.read(liveTranslationReadinessProvider.future),
        LiveTranslationReadiness.notConfigured,
      );
    },
  );

  for (final complete in [false, true]) {
    test(
      'managed local readiness requires both installed components: $complete',
      () async {
        f.configLoader = () async =>
            _config(kLocalLlmBaseUrl, configured: false);
        f.installed = {
          ComponentKind.mtRuntime: true,
          ComponentKind.mtModel: complete,
        };
        expect(
          await f.container.read(liveTranslationReadinessProvider.future),
          complete
              ? LiveTranslationReadiness.localReady
              : LiveTranslationReadiness.notConfigured,
        );
      },
    );
  }

  testWidgets(
    'configuration loading is distinct from off, missing, requesting and failed',
    (tester) async {
      final gate = Completer<CloudLlmConfigState>();
      f.configLoader = () => gate.future;
      await f.pumpStatus(tester);
      expect(find.text('Translation: checking configuration…'), findsOneWidget);
      f.controller.setTranslate(false);
      await tester.pump();
      expect(find.text('Translation: off'), findsOneWidget);
      f.controller.setTranslate(true);
      gate.complete(const CloudLlmConfigState(config: null, configured: false));
      await tester.pump();
      await tester.pump();
      expect(find.text('Translation: not configured'), findsOneWidget);
      f.configLoader = () async => _config('https://example.test/v1');
      f.container.invalidate(cloudLlmConfigStateProvider);
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Translation: remote configuration ready'),
        findsOneWidget,
      );
      final line = LiveCaptionLine(
        offsetSeconds: 0,
        source: LiveCaptionSource.system,
        text: 'pending',
      );
      f.initial.lines.add(line);
      f.controller.touch();
      await tester.pump();
      expect(find.text('Translation: requesting…'), findsOneWidget);
      line.failedTranslation = true;
      f.controller.touch();
      await tester.pump();
      expect(find.text('Translation failed'), findsOneWidget);
      line.translation = '成功';
      line.failedTranslation = false;
      f.initial.lines.add(
        LiveCaptionLine(
          offsetSeconds: 1,
          source: LiveCaptionSource.system,
          text: 'event',
          event: 'event',
        ),
      );
      f.controller.touch();
      await tester.pump();
      expect(
        find.text('Translation: remote configuration ready'),
        findsOneWidget,
      );
    },
  );

  testWidgets('configuration read failure is not reported as ready', (
    tester,
  ) async {
    f.configLoader = () async => throw StateError('mock config read failure');
    await f.pumpStatus(tester);
    await tester.pump();
    expect(
      find.text('Translation: configuration could not be read'),
      findsOneWidget,
    );
    expect(find.text('Translation: remote configuration ready'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    for (final reduced in [false, true]) {
      for (final locale in [const Locale('en'), const Locale('zh', 'CN')]) {
        testWidgets(
          'narrow scaled status wraps in $brightness, reduced motion $reduced, locale $locale',
          (tester) async {
            f.configLoader = () async => _config('http://localhost:11434/v1');
            await f.pumpStatus(
              tester,
              brightness: brightness,
              width: 280,
              scale: 2,
              reducedMotion: reduced,
              locale: locale,
            );
            await tester.pumpAndSettle();
            final status = find.byKey(
              const ValueKey('live-translation-status'),
            );
            final l10n = AppLocalizations.of(tester.element(status))!;
            expect(find.text(l10n.liveTranslationLocalReady), findsOneWidget);
            expect(find.text(l10n.liveLatencyEstimate), findsOneWidget);
            expect(
              find.descendant(
                of: find.byKey(const ValueKey('live-status-bar')),
                matching: find.byType(Wrap),
              ),
              findsOneWidget,
            );
            final text = tester.widget<Text>(status);
            final tokens = EnjoyThemeTokens.of(tester.element(status));
            expect(text.style!.color, tokens.ink2);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets(
    'request failure uses Duet danger but missing configuration stays neutral',
    (tester) async {
      f.initial.lines.add(
        LiveCaptionLine(
          offsetSeconds: 0,
          source: LiveCaptionSource.system,
          text: 'failed',
          failedTranslation: true,
        ),
      );
      await f.pumpStatus(
        tester,
        brightness: Brightness.dark,
        reducedMotion: true,
      );
      await tester.pump();
      final status = find.byKey(const ValueKey('live-translation-status'));
      final tokens = EnjoyThemeTokens.of(tester.element(status));
      expect(tester.widget<Text>(status).style!.color, tokens.danger);
      f.configLoader = () async =>
          const CloudLlmConfigState(config: null, configured: false);
      f.container.invalidate(cloudLlmConfigStateProvider);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Text>(status).style!.color, tokens.ink2);
      expect(find.text('Translation: not configured'), findsOneWidget);
    },
  );
}
