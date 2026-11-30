import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/features/ai/presentation/settings/ai_providers_screen.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';

class _MissingLive extends LiveEngineAvailability {
  @override
  Future<LiveEngineReadiness> build() async => const LiveEngineReadiness(
    engine: LiveCaptionEngine.qwen,
    status: LiveEngineStatus.missingComponents,
    missing: [ComponentKind.qwenAsrModel],
  );
}

class _Secrets implements ByokSecretStoreBase {
  _Secrets(this.file) {
    if (file.existsSync()) {
      final values =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final entry in values.entries) {
        keys[ModalityKind.values.byName(entry.key)] = entry.value as String;
      }
    }
  }
  final File file;
  final keys = <ModalityKind, String>{};
  @override
  Future<String?> readApiKey(ModalityKind kind) async => keys[kind];
  @override
  Future<bool> hasApiKey(ModalityKind kind) async =>
      keys[kind]?.isNotEmpty ?? false;
  @override
  Future<void> writeApiKey(ModalityKind kind, String value) async {
    keys[kind] = value;
    await file.writeAsString(
      jsonEncode({
        for (final entry in keys.entries) entry.key.name: entry.value,
      }),
    );
  }

  @override
  Future<void> deleteApiKey(ModalityKind kind) async {
    keys.remove(kind);
  }
}

const _bare = CloudLlmProfile(
  id: 'proxy',
  name: 'Saved proxy',
  endpoint: '127.0.0.1:3425/v1',
  model: 'xnova/gpt-6.2-sol',
  hasKey: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppDatabase session;
  late AppDatabase device;
  late _Secrets secrets;
  late ProviderContainer container;
  void open() {
    secrets = _Secrets(File('${dir.path}/fixture-secrets.json'));
    session = AppDatabase(
      name: 'enjoy_player_local',
      executor: NativeDatabase(File('${dir.path}/session.sqlite')),
    );
    device = AppDatabase(
      executor: NativeDatabase(File('${dir.path}/device.sqlite')),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(session),
        deviceGlobalAppDatabaseProvider.overrideWithValue(device),
        byokSecretStoreProvider.overrideWithValue(secrets),
        componentRootSettingProvider.overrideWith(
          (_) async => 'unused-disk-fixture',
        ),
        componentInstalledProvider.overrideWithValue(const {}),
        qwenAsrReadinessProvider.overrideWith(
          (_) => Stream.value(
            const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
          ),
        ),
        liveEngineReadinessProvider.overrideWith(_MissingLive.new),
      ],
    );
  }

  Future<void> close() async {
    container.dispose();
    await session.close();
    await device.close();
  }

  Future<CloudLlmConfigState> state() async {
    final subscription = container.listen(
      cloudLlmConfigStateProvider,
      (_, _) {},
    );
    try {
      return await container.read(cloudLlmConfigStateProvider.future);
    } finally {
      subscription.close();
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cloud-config-disk-');
    open();
  });
  tearDown(() async {
    await close();
    await dir.delete(recursive: true);
  });

  testWidgets(
    'save and use updates the card, preserves cloud selection and survives disk restart',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final l10n = await AppLocalizations.delegate.load(
        const Locale('zh', 'CN'),
      );
      Future<void> pumpHost() async {
        await tester.runAsync(() async {
          await state();
        });
        final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh', 'CN'),
              theme: ThemeData(
                colorScheme: scheme,
                extensions: [EnjoyThemeTokens.build(scheme)],
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: SingleChildScrollView(child: AiEnginesBody()),
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          await state();
        });
        await tester.pumpAndSettle();
      }

      Finder field(String label) => find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      );
      await pumpHost();
      final selector = tester.widget<EnjoySegmentedControl<bool>>(
        find.byType(EnjoySegmentedControl<bool>).first,
      );
      expect(selector.value, isTrue);
      expect(selector.segments.map((value) => value.value), [true, false]);
      expect(find.textContaining('推荐'), findsNothing);
      await tester.tap(find.text(l10n.aiSettingsCloudTab));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.aiCloudLlmTitle));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建配置'));
      await tester.pumpAndSettle();
      await tester.enterText(field('端点地址'), _bare.endpoint);
      await tester.enterText(field('API 密钥'), 'fixture-dialog-key');
      await tester.enterText(field('翻译模型'), _bare.model);
      final saveButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '保存并使用'),
      );
      await tester.runAsync(() async {
        saveButton.onPressed!();
        for (var attempt = 0; attempt < 100; attempt++) {
          if ((await state()).configured) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Save and use did not configure the API');
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(l10n.cloudLlmConfigured), findsOneWidget);
      expect((await tester.runAsync(state))!.isLocal, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpHost();
      expect(
        tester
            .widget<EnjoySegmentedControl<bool>>(
              find.byType(EnjoySegmentedControl<bool>).first,
            )
            .value,
        isFalse,
      );
      expect(find.text(l10n.cloudLlmConfigured), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(close);
      open();
      await pumpHost();
      expect(find.text(l10n.cloudLlmConfigured), findsOneWidget);
      expect(
        await tester.runAsync(() => secrets.readApiKey(ModalityKind.llm)),
        'fixture-dialog-key',
      );
      expect(
        (await tester.runAsync(
          () => container.read(cloudProfilesProvider.future),
        ))!.llm.single.endpoint,
        'http://127.0.0.1:3425/v1',
      );
    },
  );

  testWidgets(
    'cloud tab restores a saved cloud configuration after local mode and restart',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final l10n = await AppLocalizations.delegate.load(
        const Locale('zh', 'CN'),
      );
      await tester.runAsync(() async {
        await container
            .read(cloudLlmConfigActionsProvider)
            .apply(_bare, apiKey: 'saved-cloud-fixture-key');
        await device.settingsDao.writeSetting(
          SettingsKeys.aiCloudProfilesV1,
          jsonEncode(const CloudProfiles(llm: [_bare]).toJson()),
        );
        await container.read(cloudLlmConfigActionsProvider).useLocal();
        await close();
        open();
        expect((await state()).isLocal, isTrue);
        expect(
          (await container.read(cloudProfilesProvider.future)).llm,
          hasLength(1),
        );
      });
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            theme: ThemeData(
              colorScheme: scheme,
              extensions: [EnjoyThemeTokens.build(scheme)],
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: SingleChildScrollView(child: AiEnginesBody()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final selector = tester.widget<EnjoySegmentedControl<bool>>(
        find.byType(EnjoySegmentedControl<bool>).first,
      );
      expect(selector.value, isTrue);
      await tester.runAsync(() async {
        selector.onChanged!(false);
        for (var attempt = 0; attempt < 30; attempt++) {
          if ((await state()).configured) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          (await state()).configured,
          isTrue,
          reason:
              'The cloud tab must activate the saved endpoint, not only display an unconfigured pane',
        );
        expect(
          await secrets.readApiKey(ModalityKind.llm),
          'saved-cloud-fixture-key',
        );
      });
      await tester.pumpAndSettle();
      expect(find.text(l10n.cloudLlmConfigured), findsOneWidget);
      expect(find.textContaining('127.0.0.1:3425'), findsOneWidget);
    },
  );

  testWidgets(
    'a saved cloud entry without a readable key is not reported as activated',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final l10n = await AppLocalizations.delegate.load(
        const Locale('zh', 'CN'),
      );
      await tester.runAsync(() async {
        await container
            .read(cloudLlmConfigActionsProvider)
            .apply(_bare, apiKey: 'fixture-key');
        await container.read(cloudLlmConfigActionsProvider).useLocal();
        await secrets.deleteApiKey(ModalityKind.llm);
        container.invalidate(cloudLlmConfigStateProvider);
        await state();
      });
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            theme: ThemeData(
              colorScheme: scheme,
              extensions: [EnjoyThemeTokens.build(scheme)],
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: SingleChildScrollView(child: AiEnginesBody()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final selector = tester.widget<EnjoySegmentedControl<bool>>(
        find.byType(EnjoySegmentedControl<bool>).first,
      );
      await tester.runAsync(() async {
        selector.onChanged!(false);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect((await state()).configured, isFalse);
        expect((await state()).isLocal, isTrue);
      });
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiCloudSavedInactive), findsOneWidget);
      expect(find.text(l10n.cloudLlmConfigured), findsNothing);
      expect(find.textContaining('127.0.0.1:3425'), findsOneWidget);
    },
  );

  test(
    'retained cloud key and endpoint survive local mode and disk restart',
    () async {
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .apply(_bare, apiKey: 'restart-fixture-key');
      expect(result.isValid, isTrue);
      expect(
        (await container.read(cloudLlmConfigActionsProvider).useLocal())
            .isValid,
        isTrue,
      );
      expect((await state()).isLocal, isTrue);
      await close();
      open();
      expect((await state()).isLocal, isTrue);
      expect(
        (await container.read(cloudLlmConfigActionsProvider).apply(_bare))
            .isValid,
        isTrue,
      );
      expect((await state()).configured, isTrue);
      expect(await secrets.readApiKey(ModalityKind.llm), 'restart-fixture-key');
    },
  );

  test(
    'bare loopback API saves and reads back as configured after reopening disk DBs',
    () async {
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .apply(_bare, apiKey: 'fixture-key');
      expect(result.isValid, isTrue);
      expect((await state()).configured, isTrue);
      expect((await state()).config!.baseUrl, 'http://127.0.0.1:3425/v1');
      expect((await state()).isLocal, isFalse);
      await close();
      open();
      expect((await state()).configured, isTrue);
      expect((await state()).config!.model, _bare.model);
      expect(
        container.read(aiModalityConfigCtrlProvider).llm.llmByok!.model,
        _bare.model,
      );
      expect(secrets.keys[ModalityKind.llm], 'fixture-key');
    },
  );

  test(
    'an authoritative empty device list does not resurrect legacy profiles',
    () async {
      await session.settingsDao.setValue(
        SettingsKeys.aiCloudProfilesV1.name,
        jsonEncode(const CloudProfiles(llm: [_bare]).toJson()),
      );
      expect(
        (await container.read(cloudProfilesProvider.future)).llm,
        hasLength(1),
      );
      await device.settingsDao.writeSetting(
        SettingsKeys.aiCloudProfilesV1,
        jsonEncode(const CloudProfiles().toJson()),
      );
      container.invalidate(cloudProfilesProvider);
      expect((await container.read(cloudProfilesProvider.future)).llm, isEmpty);
      expect(
        await session.settingsDao.getValue(SettingsKeys.aiCloudProfilesV1.name),
        isNotNull,
      );
    },
  );

  test(
    'legacy session profile remains readable with distinct device and session DBs',
    () async {
      final profile = _bare.copyWith(endpoint: 'http://127.0.0.1:3425/v1');
      await session.settingsDao.setValue(
        SettingsKeys.aiCloudProfilesV1.name,
        jsonEncode(CloudProfiles(llm: [profile]).toJson()),
      );
      final result = await container
          .read(cloudLlmConfigActionsProvider)
          .apply(profile, apiKey: 'fixture-key');
      expect(result.isValid, isTrue);
      expect(
        (await container.read(cloudProfilesProvider.future)).llm.single.id,
        profile.id,
      );
      expect((await state()).isCurrent(profile), isTrue);
      await close();
      open();
      expect((await state()).configured, isTrue);
      expect((await state()).profile!.id, profile.id);
    },
  );
}
