import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/local_components/presentation/local_components_section.dart';
import 'package:enjoy_player/features/local_components/presentation/setup_wizard.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _Store extends ComponentStore {
  _Store(this.installed) : super(rootOverride: 'unused-widget-fixture');
  final Map<ComponentKind, bool> installed;
  final List<ComponentKind> installs = [];
  final List<ComponentKind> cancellations = [];
  Completer<void>? _pending;
  Completer<void> get pending => _pending ??= Completer<void>();
  void Function(ComponentProgress)? report;

  @override
  bool isInstalled(ComponentSpec spec) => installed[spec.kind] == true;

  @override
  Future<void> install(
    ComponentSpec spec,
    void Function(ComponentProgress) onProgress,
  ) {
    installs.add(spec.kind);
    report = onProgress;
    onProgress(
      const ComponentProgress(
        phase: ComponentDownloadPhase.downloading,
        receivedBytes: 100000000,
        totalBytes: 1580000000,
        speedBps: 2500000,
        fileLabel: 'model.safetensors',
      ),
    );
    return pending.future;
  }

  @override
  void cancel(ComponentKind kind) {
    cancellations.add(kind);
    if (!pending.isCompleted) pending.completeError(StateError('cancelled'));
  }
}

void main() {
  late ProviderContainer container;
  late AppDatabase db;
  late Map<ComponentKind, bool> installed;
  late _Store store;
  late StreamController<QwenAsrReadiness> readiness;
  late AppLocalizations l10n;

  setUp(() async {
    db = AppDatabase(executor: NativeDatabase.memory());
    installed = {};
    store = _Store(installed);
    readiness = StreamController<QwenAsrReadiness>.broadcast();
    l10n = await AppLocalizations.delegate.load(const Locale('zh', 'CN'));
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        componentRootSettingProvider.overrideWith(
          (_) async => 'unused-widget-fixture',
        ),
        componentStoreProvider.overrideWithValue(store),
        componentInstalledProvider.overrideWith((_) => {...installed}),
        qwenAsrReadinessProvider.overrideWith((_) => readiness.stream),
        qwenAsrServiceProvider.overrideWith(
          (_) =>
              throw StateError('Widget fixture must not start native services'),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await readiness.close();
    await db.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    Widget child = const SetupWizardDialog(),
    QwenAsrReadiness? state,
  }) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
    await container.read(componentRootSettingProvider.future);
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
          home: Scaffold(
            body: Center(child: SizedBox(width: 560, child: child)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (state != null) {
      readiness.add(state);
      await tester.pumpAndSettle();
    }
  }

  Future<void> installStep(
    WidgetTester tester, {
    QwenAsrReadiness? state,
  }) async {
    await pump(tester);
    await tester.tap(find.text(l10n.qwenSetupNext));
    await tester.pumpAndSettle();
    readiness.add(
      state ?? const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
    );
    await tester.pumpAndSettle();
  }

  const qwen = AsrLocalComponents(
    kinds: [ComponentKind.qwenAsrRuntime, ComponentKind.qwenAsrModel],
    allowArchiveImport: true,
  );

  testWidgets(
    'preferences keep cloud configuration and defer component information',
    (tester) async {
      await pump(tester);
      expect(find.text(l10n.qwenSetupTranslation), findsOneWidget);
      expect(find.text(l10n.qwenSetupCloudDescription), findsOneWidget);
      expect(find.text(l10n.qwenModelGroup), findsNothing);
      expect(find.textContaining('large-v3-turbo'), findsNothing);
    },
  );

  testWidgets(
    'Qwen has one model group action and a read-only bundled runtime',
    (tester) async {
      await installStep(tester);
      expect(find.text(l10n.qwenRuntimeBundled), findsOneWidget);
      expect(find.text(l10n.qwenModelGroup), findsOneWidget);
      expect(find.text(l10n.localComponentDownload), findsOneWidget);
      expect(find.textContaining('3.43 GB'), findsWidgets);
      expect(find.text(l10n.liveEngineImportZip), findsNothing);
      expect(find.textContaining('https://'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, l10n.qwenSetupFinish),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'optional local translation retains its real runtime ZIP import',
    (tester) async {
      await pump(tester);
      await tester.tap(find.text(l10n.qwenSetupLocal));
      await tester.tap(find.text(l10n.qwenSetupNext));
      await tester.pumpAndSettle();
      final rows = tester
          .widgetList<AsrLocalComponents>(find.byType(AsrLocalComponents))
          .toList();
      expect(rows, hasLength(2));
      expect(rows.last.kinds, [ComponentKind.mtRuntime, ComponentKind.mtModel]);
      expect(find.text(l10n.liveEngineImportZip), findsOneWidget);
    },
  );

  testWidgets('installed models are not ready until both really load', (
    tester,
  ) async {
    installed.addAll({
      ComponentKind.qwenAsrModel: true,
      ComponentKind.qwenAlignerModel: true,
    });
    await installStep(
      tester,
      state: const QwenAsrReadiness.unavailable('asrErrorQwenLoadFailed'),
    );
    expect(find.textContaining(l10n.localComponentVerified), findsOneWidget);
    expect(find.text(l10n.localComponentDownload), findsNothing);
    expect(find.text(l10n.qwenRetryLoading), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, l10n.qwenSetupFinish),
          )
          .onPressed,
      isNull,
    );
    readiness.add(
      const QwenAsrReadiness.ready({
        'asr_device': 'NVIDIA GPU',
        'aligner_device': 'CPU',
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.qwenHardware('NVIDIA GPU', 'CPU')), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, l10n.qwenSetupFinish),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('partial models resume through one shared store installation', (
    tester,
  ) async {
    installed[ComponentKind.qwenAsrModel] = true;
    await pump(
      tester,
      child: qwen,
      state: const QwenAsrReadiness.unavailable('asrErrorQwenAlignerMissing'),
    );
    expect(find.text(l10n.localComponentResume), findsOneWidget);
    await tester.tap(find.text(l10n.localComponentResume));
    await tester.pump();
    expect(store.installs, [ComponentKind.qwenAlignerModel]);
    expect(find.text(l10n.localComponentDownload), findsNothing);
    expect(find.textContaining('model.safetensors'), findsOneWidget);
    expect(find.textContaining('100.0 MB / 1.58 GB'), findsOneWidget);
    expect(find.textContaining('2.5 MB/s'), findsOneWidget);
    await tester.tap(find.text(l10n.localComponentCancel));
    await tester.pumpAndSettle();
    expect(store.cancellations, contains(ComponentKind.qwenAlignerModel));
    expect(find.text(l10n.retry), findsOneWidget);
    expect(find.textContaining(l10n.localComponentCancelled), findsOneWidget);
  });

  testWidgets(
    'cancelled recognition download never starts the queued alignment model',
    (tester) async {
      await pump(
        tester,
        child: qwen,
        state: const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
      );
      await tester.tap(find.text(l10n.localComponentDownload));
      await tester.pump();
      expect(store.installs, [ComponentKind.qwenAsrModel]);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.tap(find.text(l10n.localComponentCancel));
      await tester.pumpAndSettle();
      expect(store.installs, [ComponentKind.qwenAsrModel]);
      expect(find.text(l10n.retry), findsOneWidget);
    },
  );

  testWidgets(
    'failed recognition download stops the model group and offers retry',
    (tester) async {
      await pump(
        tester,
        child: qwen,
        state: const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
      );
      await tester.tap(find.text(l10n.localComponentDownload));
      await tester.pump();
      store.pending.completeError(StateError('network failure'));
      await tester.pumpAndSettle();
      expect(store.installs, [ComponentKind.qwenAsrModel]);
      expect(find.text(l10n.retry), findsOneWidget);
      expect(
        find.textContaining(l10n.localComponentInstallFailed),
        findsOneWidget,
      );
    },
  );

  testWidgets('translation has one action that installs runtime then model', (
    tester,
  ) async {
    await pump(
      tester,
      child: const AsrLocalComponents(
        kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
      ),
    );
    expect(find.text(l10n.localTranslationGroup), findsOneWidget);
    expect(
      find.text(specOf(ComponentKind.mtRuntime).displayName),
      findsNothing,
    );
    expect(find.text(specOf(ComponentKind.mtModel).displayName), findsNothing);
    expect(find.text(l10n.localComponentDownload), findsOneWidget);
    expect(find.textContaining(l10n.localTranslationGroupSize), findsOneWidget);
    await tester.tap(find.text(l10n.localComponentDownload));
    await tester.pump();
    expect(store.installs, [ComponentKind.mtRuntime]);
    installed[ComponentKind.mtRuntime] = true;
    store.report!(const ComponentProgress(phase: ComponentDownloadPhase.done));
    store.pending.complete();
    await tester.pumpAndSettle();
    expect(store.installs, [ComponentKind.mtRuntime, ComponentKind.mtModel]);
    installed[ComponentKind.mtModel] = true;
    store.report!(const ComponentProgress(phase: ComponentDownloadPhase.done));
    await tester.pumpAndSettle();
    expect(find.textContaining(l10n.localComponentVerified), findsOneWidget);
    expect(find.text(l10n.localComponentDownload), findsNothing);
  });

  testWidgets(
    'translation skips the installed runtime from one resume action',
    (tester) async {
      installed[ComponentKind.mtRuntime] = true;
      await pump(
        tester,
        child: const AsrLocalComponents(
          kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
        ),
      );
      expect(find.text(l10n.localTranslationGroup), findsOneWidget);
      expect(find.text(l10n.localComponentResume), findsOneWidget);
      await tester.tap(find.text(l10n.localComponentResume));
      await tester.pump();
      expect(store.installs, [ComponentKind.mtModel]);
      installed[ComponentKind.mtModel] = true;
      store.report!(
        const ComponentProgress(phase: ComponentDownloadPhase.done),
      );
      store.pending.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.localComponentVerified), findsOneWidget);
    },
  );

  testWidgets('translation cancellation never starts the queued model', (
    tester,
  ) async {
    await pump(
      tester,
      child: const AsrLocalComponents(
        kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
      ),
    );
    await tester.tap(find.text(l10n.localComponentDownload));
    await tester.pump();
    await tester.tap(find.text(l10n.localComponentCancel));
    await tester.pumpAndSettle();
    expect(store.installs, [ComponentKind.mtRuntime]);
    expect(store.cancellations, [
      ComponentKind.mtRuntime,
      ComponentKind.mtModel,
    ]);
    expect(find.text(l10n.retry), findsOneWidget);
  });

  testWidgets('translation model request includes its runtime ZIP dependency', (
    tester,
  ) async {
    await pump(
      tester,
      child: const AsrLocalComponents(
        kinds: [ComponentKind.mtModel],
        allowArchiveImport: true,
      ),
    );
    expect(find.text(l10n.localTranslationGroup), findsOneWidget);
    expect(find.text(l10n.liveEngineImportZip), findsOneWidget);
  });

  testWidgets(
    'standalone components omit Qwen and unselected live engine groups',
    (tester) async {
      await pump(tester, child: const LocalComponentsSectionBody());
      final row = tester.widget<AsrLocalComponents>(
        find.byType(AsrLocalComponents),
      );
      expect(
        row.kinds,
        containsAll([ComponentKind.mtRuntime, ComponentKind.mtModel]),
      );
      expect(row.kinds, isNot(contains(ComponentKind.qwenAsrModel)));
      expect(row.kinds, isNot(contains(ComponentKind.liveAsr)));
      expect(row.kinds, isNot(contains(ComponentKind.asrRuntime)));
    },
  );

  testWidgets('long actual hardware names are ellipsized without overflow', (
    tester,
  ) async {
    installed.addAll({
      ComponentKind.qwenAsrModel: true,
      ComponentKind.qwenAlignerModel: true,
    });
    final longDevice = List.filled(15, 'Long GPU adapter name').join(' ');
    await pump(
      tester,
      child: qwen,
      state: QwenAsrReadiness.ready({
        'asr_device': longDevice,
        'aligner_device': longDevice,
      }),
    );
    expect(
      find.byTooltip(l10n.qwenHardware(longDevice, longDevice)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'fully installed and genuinely ready Qwen skips setup without probing files',
    (tester) async {
      installed.addAll({
        ComponentKind.qwenAsrModel: true,
        ComponentKind.qwenAlignerModel: true,
      });
      final subscription = container.listen(
        qwenAsrReadinessProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      readiness.add(
        const QwenAsrReadiness.ready({
          'asr_device': 'GPU',
          'aligner_device': 'CPU',
        }),
      );
      await pump(
        tester,
        child: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => maybeShowSetupWizard(context, ref),
            child: const Text('open-setup'),
          ),
        ),
      );
      readiness.add(
        const QwenAsrReadiness.ready({
          'asr_device': 'GPU',
          'aligner_device': 'CPU',
        }),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open-setup'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SetupWizardDialog), findsNothing);
      expect(
        await tester.runAsync(
          () => db.settingsDao.readSetting(SettingsKeys.setupWizardCompletedV1),
        ),
        isTrue,
      );
      expect(store.installs, isEmpty);
    },
  );
}
