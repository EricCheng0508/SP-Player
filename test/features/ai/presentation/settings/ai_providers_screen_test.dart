import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:drift/native.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/data/ai_modality_config_repository.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/presentation/settings/ai_providers_screen.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';

class _FakeSecretStore implements ByokSecretStoreBase {
  @override
  Future<void> deleteApiKey(ModalityKind modality) async {}

  @override
  Future<bool> hasApiKey(ModalityKind modality) async => false;

  @override
  Future<String?> readApiKey(ModalityKind modality) async => null;

  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async {}
}

Widget buildHost(ProviderContainer container) {
  return UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(
      localizationsDelegates: [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: AiProvidersScreen(),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    final fakeSecrets = _FakeSecretStore();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        byokSecretStoreProvider.overrideWithValue(fakeSecrets),
        componentRootSettingProvider.overrideWith((_) async => null),
        componentInstalledProvider.overrideWithValue(const {}),
        qwenAsrReadinessProvider.overrideWith(
          (_) => Stream.value(
            const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
          ),
        ),
        liveEngineProbeProvider.overrideWith(
          (_) async => LiveEngineProbe(
            isInstalled: (_) => false,
            loadEngine: () => false,
          ),
        ),
        aiModalityConfigRepositoryProvider.overrideWith(
          (ref) => AiModalityConfigRepository(
            ref.watch(appDatabaseProvider),
            fakeSecrets,
            const ByokConfigValidator(),
          ),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets('AiProvidersScreen renders both engine sections', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1800));
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(buildHost(container));
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AiEnginesBody)),
    )!;
    expect(find.text(l10n.aiTranslationTitle), findsOneWidget);
    expect(find.text(l10n.aiServicesTitle), findsOneWidget);
    final mtOffset = tester.getTopLeft(find.text(l10n.aiTranslationTitle)).dy;
    final speechOffset = tester.getTopLeft(find.text(l10n.aiServicesTitle)).dy;
    expect(mtOffset, lessThan(speechOffset));
  });

  testWidgets('AiProvidersScreen shows the key-only-on-device notice', (
    tester,
  ) async {
    await tester.pumpWidget(buildHost(container));
    await tester.pumpAndSettle();

    expect(find.byIcon(EnjoyIcons.lock), findsOneWidget);
  });

  testWidgets('the local translation pane lays out its full content', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(buildHost(container));
    await tester.pumpAndSettle();

    final l10n = AppLocalizations.of(
      tester.element(find.byType(AiEnginesBody)),
    )!;
    expect(
      find.descendant(
        of: find.byType(AiEnginesBody),
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    expect(find.text(l10n.aiLocalTranslationDescription), findsOneWidget);
    expect(find.text(l10n.localTranslationGroup), findsOneWidget);
    expect(find.text(l10n.aiComponentsLocalTranslationNote), findsOneWidget);
    expect(find.text(l10n.localComponentDownload), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a component download no section shows rebuilds no settings row',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(buildHost(container));
      await tester.pumpAndSettle();

      final sections = componentSectionBuildCount;
      final progress = container.read(componentProgressProvider.notifier);
      // Every remaining ComponentKind is rendered by this screen, so one row's
      // download tick legitimately rebuilds that row. What must not happen is
      // the whole section list re-rendering for a single row's progress.
      progress.update(
        ComponentKind.asrModel,
        const ComponentProgress(
          phase: ComponentDownloadPhase.downloading,
          receivedBytes: 4096,
          totalBytes: 8192,
        ),
      );
      await tester.pump();

      expect(componentSectionBuildCount, sections);
    },
  );

  testWidgets('one page manages Whisper, Qwen and translation components', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(buildHost(container));
    await tester.pumpAndSettle();

    final l10n = AppLocalizations.of(
      tester.element(find.byType(AiEnginesBody)),
    )!;
    final rows = tester
        .widgetList<AsrLocalComponents>(find.byType(AsrLocalComponents))
        .expand((row) => row.kinds)
        .toSet();
    expect(
      rows,
      containsAll([
        ComponentKind.asrRuntime,
        ComponentKind.asrModel,
        ComponentKind.qwenAsrRuntime,
        ComponentKind.qwenAsrModel,
        ComponentKind.qwenAlignerModel,
        ComponentKind.mtRuntime,
        ComponentKind.mtModel,
      ]),
      reason:
          'the merged AI & components page owns every speech and translation '
          'component; dropping the separate local-components category must '
          'not make Whisper disappear',
    );
    expect(find.text(l10n.componentsWhisperRuntime), findsOneWidget);
    expect(find.text(l10n.componentsQwenRuntime), findsOneWidget);
    expect(find.text(l10n.localTranslationGroup), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
