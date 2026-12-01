import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/data/api/api_client_provider.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/cloud_profile_dialog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _Secrets implements ByokSecretStoreBase {
  final keys = <ModalityKind, String>{};
  @override
  Future<void> deleteApiKey(ModalityKind kind) async {
    keys.remove(kind);
  }

  @override
  Future<bool> hasApiKey(ModalityKind kind) async =>
      keys[kind]?.isNotEmpty ?? false;
  @override
  Future<String?> readApiKey(ModalityKind kind) async => keys[kind];
  @override
  Future<void> writeApiKey(ModalityKind kind, String key) async {
    keys[kind] = key;
  }
}

class _DelayedSecrets extends _Secrets {
  final readGate = Completer<String?>();
  @override
  Future<String?> readApiKey(ModalityKind kind) => readGate.future;
}

Finder modelField(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> openForm(
  WidgetTester tester,
  http.Client client,
  String endpoint, {
  String key = 'review-fixture-key',
  CloudLlmConfigState cloud = const CloudLlmConfigState(
    config: null,
    configured: false,
  ),
  ByokSecretStoreBase? secrets,
  CloudProfiles profiles = const CloudProfiles(),
  bool editExisting = false,
}) async {
  tester.view.physicalSize = const Size(1100, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        cloudProfilesProvider.overrideWith((_) async => profiles),
        cloudLlmConfigStateProvider.overrideWith((_) async => cloud),
        httpClientProvider.overrideWithValue(client),
        byokSecretStoreProvider.overrideWithValue(secrets ?? _Secrets()),
      ],
      child: MaterialApp(
        locale: const Locale('zh', 'CN'),
        theme: ThemeData(
          colorScheme: scheme,
          extensions: [EnjoyThemeTokens.build(scheme)],
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showCloudProfileDialog(
                context: context,
                ref: ref,
                speech: false,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(editExisting ? '编辑' : '新建配置'));
  await tester.pumpAndSettle();
  Finder field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );
  await tester.enterText(field('端点地址'), endpoint);
  await tester.enterText(field('API 密钥'), key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'same saved cloud profile can reuse its retained key after local round trip',
    () async {
      final db = AppDatabase(executor: NativeDatabase.memory());
      final secrets = _Secrets();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceGlobalAppDatabaseProvider.overrideWithValue(db),
          byokSecretStoreProvider.overrideWithValue(secrets),
        ],
      );
      try {
        const profile = CloudLlmProfile(
          id: 'same-proxy',
          name: 'proxy',
          endpoint: 'http://127.0.0.1:3425/v1',
          model: 'review-model',
          hasKey: true,
        );
        final actions = container.read(cloudLlmConfigActionsProvider);
        expect(
          (await actions.apply(profile, apiKey: 'review-fixture-key')).isValid,
          isTrue,
        );
        expect((await actions.useLocal()).isValid, isTrue);
        expect(
          await secrets.readApiKey(ModalityKind.llm),
          'review-fixture-key',
        );
        final result = await actions.apply(profile);
        expect(
          result.isValid,
          isTrue,
          reason: 'The original key is retained; errors: ${result.errors}',
        );
      } finally {
        container.dispose();
        await db.close();
      }
    },
  );

  testWidgets(
    'model fetching uses the same canonical loopback address as saving',
    (tester) async {
      Uri? captured;
      final client = MockClient((request) async {
        captured = request.url;
        return http.Response('{"data":[{"id":"review-model"}]}', 200);
      });
      await openForm(tester, client, '127.0.0.1:3425/v1');
      await tester.tap(find.text('拉取模型'));
      await tester.pumpAndSettle();
      final notices = tester.allWidgets
          .whereType<Text>()
          .map((widget) => widget.data ?? '')
          .where((text) => text.contains('拉取失败'))
          .join('; ');
      expect(captured?.scheme, 'http', reason: notices);
      expect(captured?.host, '127.0.0.1');
    },
  );

  testWidgets('switching endpoint discards the previous model-list response', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final client = MockClient((_) => pending.future);
    await openForm(tester, client, 'https://old-provider.invalid/v1');
    await tester.tap(find.text('拉取模型'));
    await tester.pump();
    await tester.tap(find.text('DeepSeek'));
    await tester.pump();
    pending.complete(
      http.Response('{"data":[{"id":"old-provider-model"}]}', 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('old-provider-model'), findsNothing);
  });

  testWidgets(
    'closing the dialog during model fetch has no late setState error',
    (tester) async {
      final pending = Completer<http.Response>();
      final client = MockClient((_) => pending.future);
      await openForm(tester, client, 'https://provider.invalid/v1');
      await tester.tap(find.text('拉取模型'));
      await tester.pump();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      pending.complete(http.Response('{"data":[{"id":"review-model"}]}', 200));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'retained cloud key is reused for model fetching while local mode is active',
    (tester) async {
      final secrets = _Secrets();
      await secrets.writeApiKey(ModalityKind.llm, 'retained-fixture-key');
      String? authorization;
      final client = MockClient((request) async {
        authorization = request.headers['Authorization'];
        return http.Response('{"data":[{"id":"retained-model"}]}', 200);
      });
      await openForm(
        tester,
        client,
        '127.0.0.1:3425/v1',
        key: '',
        secrets: secrets,
        cloud: const CloudLlmConfigState(
          configured: false,
          config: LlmByokConfig(
            apiSpec: LlmApiSpec.openAiCompatible,
            baseUrl: kLocalLlmBaseUrl,
            model: kLocalLlmModelId,
          ),
          retainedCloudConfig: LlmByokConfig(
            apiSpec: LlmApiSpec.openAiCompatible,
            baseUrl: 'http://127.0.0.1:3425/v1',
            model: 'review-model',
          ),
        ),
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pumpAndSettle();
      expect(authorization, 'Bearer retained-fixture-key');
      expect(find.text('retained-model'), findsOneWidget);
    },
  );

  testWidgets(
    'old request errors do not appear after selecting a new endpoint',
    (tester) async {
      final pending = Completer<http.Response>();
      await openForm(
        tester,
        MockClient((_) => pending.future),
        'https://old.invalid/v1',
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pump();
      await tester.tap(find.text('DeepSeek'));
      await tester.pump();
      pending.complete(http.Response('server error', 500));
      await tester.pumpAndSettle();
      expect(find.textContaining('拉取失败'), findsNothing);
    },
  );

  testWidgets(
    'old completion cannot hide the spinner or results of a newer request',
    (tester) async {
      final old = Completer<http.Response>();
      final latest = Completer<http.Response>();
      var requests = 0;
      await openForm(
        tester,
        MockClient((_) => ++requests == 1 ? old.future : latest.future),
        'https://old.invalid/v1',
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pump();
      await tester.enterText(modelField('端点地址'), 'https://new.invalid/v1');
      await tester.pump();
      await tester.tap(find.text('拉取模型'));
      await tester.pump();
      old.complete(http.Response('{"data":[{"id":"old-model"}]}', 200));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('old-model'), findsNothing);
      latest.complete(http.Response('{"data":[{"id":"new-model"}]}', 200));
      await tester.pumpAndSettle();
      expect(find.text('new-model'), findsOneWidget);
      expect(find.text('old-model'), findsNothing);
    },
  );

  testWidgets(
    'closing during a stored-key read does not make a late HTTP request',
    (tester) async {
      final secrets = _DelayedSecrets();
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('{"data":[{"id":"review-model"}]}', 200);
      });
      await openForm(
        tester,
        client,
        'https://proxy.invalid/v1',
        key: '',
        secrets: secrets,
        cloud: const CloudLlmConfigState(
          configured: true,
          config: LlmByokConfig(
            apiSpec: LlmApiSpec.openAiCompatible,
            baseUrl: 'https://proxy.invalid/v1',
            model: 'review-model',
          ),
        ),
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pump();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      secrets.readGate.complete('stored-fixture-key');
      await tester.pumpAndSettle();
      expect(requests, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rapid duplicate model requests are coalesced', (tester) async {
    final pending = Completer<http.Response>();
    var requests = 0;
    await openForm(
      tester,
      MockClient((_) {
        requests++;
        return pending.future;
      }),
      'https://proxy.invalid/v1',
    );
    await tester.tap(find.text('拉取模型'));
    await tester.tap(find.text('拉取模型'));
    await tester.pump();
    pending.complete(http.Response('{"data":[{"id":"review-model"}]}', 200));
    await tester.pumpAndSettle();
    expect(requests, 1);
  });

  for (final presetId in ['anthropic', 'google']) {
    testWidgets('$presetId preset uses its native model-list protocol', (
      tester,
    ) async {
      final preset = llmPresets.singleWhere((preset) => preset.id == presetId);
      http.Request? captured;
      await openForm(
        tester,
        MockClient((request) async {
          captured = request;
          return http.Response(
            presetId == 'google'
                ? '{"models":[{"name":"models/preset-model","supportedGenerationMethods":["generateContent"]}]}'
                : '{"data":[{"id":"preset-model"}]}',
            200,
          );
        }),
        'https://unused.invalid/v1',
      );
      await tester.tap(find.widgetWithText(ChoiceChip, preset.label));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DropdownButtonFormField<LlmApiSpec>>(
              find.byType(DropdownButtonFormField<LlmApiSpec>),
            )
            .initialValue,
        preset.apiSpec,
      );
      expect(
        tester.widget<TextField>(modelField('翻译模型')).controller?.text,
        preset.model,
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pumpAndSettle();
      expect(captured?.url.toString(), '${preset.baseUrl}/models');
      expect(
        captured?.headers[presetId == 'google'
            ? 'x-goog-api-key'
            : 'x-api-key'],
        'review-fixture-key',
      );
      expect(captured?.headers['Authorization'], isNull);
      expect(find.text('preset-model'), findsOneWidget);
    });
  }

  testWidgets('custom protocol selection preserves proxy and model values', (
    tester,
  ) async {
    http.Request? captured;
    await openForm(
      tester,
      MockClient((request) async {
        captured = request;
        return http.Response('{"data":[{"id":"custom-result"}]}', 200);
      }),
      'https://proxy.invalid/custom/v1',
    );
    await tester.enterText(modelField('翻译模型'), 'unchanged-custom-model');
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.widgetWithText(ChoiceChip, l10n.cloudProtocolCustom));
    await tester.tap(find.byType(DropdownButtonFormField<LlmApiSpec>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.cloudProtocolAnthropic).last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(modelField('端点地址')).controller?.text,
      'https://proxy.invalid/custom/v1',
    );
    expect(
      tester.widget<TextField>(modelField('翻译模型')).controller?.text,
      'unchanged-custom-model',
    );
    await tester.tap(find.text('拉取模型'));
    await tester.pumpAndSettle();
    expect(captured?.url.path, '/custom/v1/models');
    expect(captured?.headers['x-api-key'], 'review-fixture-key');
    expect(captured?.headers['Authorization'], isNull);
  });

  testWidgets(
    'editing legacy profile uses owner protocol without provider guessing',
    (tester) async {
      const profile = CloudLlmProfile(
        id: 'legacy',
        name: 'Google',
        endpoint: 'https://proxy.invalid/custom/v1',
        model: 'custom-model',
      );
      http.Request? captured;
      await openForm(
        tester,
        MockClient((request) async {
          captured = request;
          return http.Response('{"data":[{"id":"custom-model"}]}', 200);
        }),
        profile.endpoint,
        profiles: const CloudProfiles(llm: [profile]),
        editExisting: true,
        cloud: const CloudLlmConfigState(
          configured: true,
          profile: profile,
          config: LlmByokConfig(
            apiSpec: LlmApiSpec.anthropicCompatible,
            baseUrl: 'https://proxy.invalid/custom/v1',
            model: 'custom-model',
          ),
        ),
      );
      expect(
        tester
            .widget<DropdownButtonFormField<LlmApiSpec>>(
              find.byType(DropdownButtonFormField<LlmApiSpec>),
            )
            .initialValue,
        LlmApiSpec.anthropicCompatible,
      );
      await tester.tap(find.text('拉取模型'));
      await tester.pumpAndSettle();
      expect(captured?.headers['x-api-key'], 'review-fixture-key');
    },
  );

  testWidgets(
    'unsupported model query is localized and does not leak response',
    (tester) async {
      await openForm(
        tester,
        MockClient(
          (_) async => http.Response('fixture-sensitive-response', 404),
        ),
        'https://proxy.invalid/v1',
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AlertDialog)),
      )!;
      await tester.tap(find.text('拉取模型'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.cloudProtocolQueryUnsupported), findsOneWidget);
      expect(find.textContaining('fixture-sensitive-response'), findsNothing);
    },
  );

  testWidgets('protocol changes discard pending results at the same endpoint', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    await openForm(
      tester,
      MockClient((_) => pending.future),
      'https://proxy.invalid/v1',
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.text('拉取模型'));
    await tester.pump();
    await tester.tap(find.byType(DropdownButtonFormField<LlmApiSpec>));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text(l10n.cloudProtocolAnthropic).last);
    await tester.pump();
    pending.complete(
      http.Response('{"data":[{"id":"old-protocol-model"}]}', 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('old-protocol-model'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('editing endpoint clears already fetched suggestions', (
    tester,
  ) async {
    await openForm(
      tester,
      MockClient(
        (_) async => http.Response('{"data":[{"id":"old-model"}]}', 200),
      ),
      'https://old.invalid/v1',
    );
    await tester.tap(find.text('拉取模型'));
    await tester.pumpAndSettle();
    expect(find.text('old-model'), findsOneWidget);
    await tester.enterText(modelField('端点地址'), 'https://new.invalid/v1');
    await tester.pumpAndSettle();
    expect(find.text('old-model'), findsNothing);
  });
}
