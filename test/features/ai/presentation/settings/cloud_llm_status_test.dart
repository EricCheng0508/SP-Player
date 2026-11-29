import 'dart:io';

import 'package:drift/native.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_configs.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/presentation/settings/ai_providers_screen.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _config = LlmByokConfig(
  apiSpec: LlmApiSpec.openAiCompatible,
  baseUrl: 'http://127.0.0.1:3425/v1',
  model: 'xnova/gpt-6.2-sol',
);
const _profile = CloudLlmProfile(
  id: 'proxy',
  name: 'Fake proxy',
  endpoint: 'http://127.0.0.1:3425/v1',
  model: 'xnova/gpt-6.2-sol',
  hasKey: false,
);
const _other = CloudLlmProfile(
  id: 'other',
  name: 'Other model',
  endpoint: 'http://127.0.0.1:3425/v1',
  model: 'another-model',
  hasKey: true,
);

class _Prefs extends AppPreferencesCtrl {
  @override
  Future<AppPreferencesState> build() async => AppPreferencesState.initial;
}

class _Configs extends AiModalityConfigCtrl {
  @override
  AiModalityConfigs build() {
    final defaults = AiModalityConfigs.defaults;
    const service = AIServiceConfig(
      provider: AIProvider.byok,
      llmByok: _config,
    );
    return AiModalityConfigs(
      llm: service,
      asr: defaults.asr,
      tts: defaults.tts,
      assessment: defaults.assessment,
      translation: service,
      dictionary: service,
    );
  }
}

class _Secrets implements ByokSecretStoreBase {
  _Secrets(this.available);
  final bool available;
  @override
  Future<void> deleteApiKey(ModalityKind modality) async {}
  @override
  Future<bool> hasApiKey(ModalityKind modality) async => available;
  @override
  Future<String?> readApiKey(ModalityKind modality) async =>
      available ? 'fake-key' : null;
  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async {}
}

Future<void> _check(
  WidgetTester tester, {
  required bool configured,
  required CloudProfiles profiles,
  CloudLlmProfile? matched,
}) async {
  final db = AppDatabase(executor: NativeDatabase.memory());
  final root = Directory.systemTemp.createTempSync('sp-cloud-status-test-');
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      deviceGlobalAppDatabaseProvider.overrideWithValue(db),
      appPreferencesCtrlProvider.overrideWith(_Prefs.new),
      aiModalityConfigCtrlProvider.overrideWith(_Configs.new),
      byokSecretStoreProvider.overrideWithValue(_Secrets(configured)),
      componentRootSettingProvider.overrideWith((ref) => null),
      componentStoreProvider.overrideWithValue(
        ComponentStore(
          rootOverride: '${root.path}${Platform.pathSeparator}components',
        ),
      ),
      cloudProfilesProvider.overrideWith((ref) => profiles),
      cloudLlmConfigStateProvider.overrideWith(
        (ref) => CloudLlmConfigState(
          config: _config,
          configured: configured,
          profile: matched,
        ),
      ),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('zh', 'CN'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          colorScheme: scheme,
          extensions: [EnjoyThemeTokens.build(scheme)],
        ),
        home: const Scaffold(
          body: SingleChildScrollView(child: AiEnginesBody()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final l10n = await AppLocalizations.delegate.load(const Locale('zh', 'CN'));
  if (!configured) {
    await tester.tap(find.text(l10n.aiSettingsCloudTab));
    await tester.pumpAndSettle();
  }
  final status = configured
      ? l10n.cloudLlmConfigured
      : l10n.cloudLlmNotConfigured;
  expect(find.text(status), findsOneWidget);
  await tester.tap(find.text('云端语言模型'));
  await tester.pumpAndSettle();
  expect(find.text(status), findsNWidgets(2));
  if (matched == null) {
    expect(find.text(l10n.cloudLlmCurrentConfiguration), findsOneWidget);
  }
  if (profiles.llm.any((profile) => profile.id == 'other')) {
    expect(find.text(l10n.cloudLlmSaved), findsOneWidget);
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('card and dialog use current state, not saved key flags', (
    tester,
  ) async {
    await _check(
      tester,
      configured: true,
      profiles: const CloudProfiles(llm: [_profile, _other]),
      matched: _profile,
    );
  });
  testWidgets('missing actual key is unconfigured on both surfaces', (
    tester,
  ) async {
    final profile = _profile.copyWith(hasKey: true);
    await _check(
      tester,
      configured: false,
      profiles: CloudProfiles(llm: [profile]),
      matched: profile,
    );
  });
  testWidgets('unbookmarked current configuration is shown on both surfaces', (
    tester,
  ) async {
    await _check(tester, configured: true, profiles: const CloudProfiles());
  });
}
