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
import 'package:enjoy_player/features/local_components/application/component_runtime_controller.dart';
import 'package:enjoy_player/features/local_components/domain/component_runtime_release.dart';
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
  final List<ComponentKind> removals = [];
  final List<ComponentKind> verifications = [];
  @override
  Future<void> remove(ComponentSpec spec) async {
    removals.add(spec.kind);
    installed.remove(spec.kind);
  }

  @override
  Future<bool> verifyInstalled(ComponentSpec spec) async {
    verifications.add(spec.kind);
    return isInstalled(spec);
  }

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
  late int fetches;
  late int readinessReads;
  late int serviceStarts;
  ComponentRuntimeVersion? whisperVersion;

  setUp(() async {
    db = AppDatabase(executor: NativeDatabase.memory());
    installed = {};
    store = _Store(installed);
    readiness = StreamController<QwenAsrReadiness>.broadcast();
    fetches = 0;
    readinessReads = 0;
    serviceStarts = 0;
    whisperVersion = null;
    l10n = await AppLocalizations.delegate.load(const Locale('zh', 'CN'));
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        componentRootSettingProvider.overrideWith(
          (_) async => 'unused-widget-fixture',
        ),
        componentStoreProvider.overrideWithValue(store),
        componentInstalledProvider.overrideWith((_) => {...installed}),
        componentRuntimeVersionProvider(
          ComponentKind.asrRuntime,
        ).overrideWith((ref) async => whisperVersion),
        componentRuntimeVersionProvider(
          ComponentKind.qwenAsrRuntime,
        ).overrideWith(
          (ref) async => const ComponentRuntimeVersion(
            runtimeVersion: 'qwen-runtime-v2',
            engine: 'qwen3-asr-wgpu',
          ),
        ),
        runtimeReleaseFetcherProvider.overrideWithValue((store) async {
          fetches++;
          return kCurrentWhisperRuntimeRelease;
        }),
        qwenAsrReadinessProvider.overrideWith((ref) {
          readinessReads++;
          return readiness.stream;
        }),
        qwenAsrServiceProvider.overrideWith((ref) {
          serviceStarts++;
          throw StateError('Widget fixture must not start native services');
        }),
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
    Size viewport = const Size(1000, 900),
    Locale locale = const Locale('zh', 'CN'),
  }) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
    await container.read(componentRootSettingProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: locale,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [EnjoyThemeTokens.build(scheme)],
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 560,
                child: child is SetupWizardDialog
                    ? child
                    : SingleChildScrollView(child: child),
              ),
            ),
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
    kinds: [
      ComponentKind.qwenAsrRuntime,
      ComponentKind.qwenAsrModel,
      ComponentKind.qwenAlignerModel,
    ],
    allowArchiveImport: true,
  );
  Finder action(ComponentKind kind, String text) => find.descendant(
    of: find.byKey(ValueKey(kind.name)),
    matching: find.text(text),
  );
  Finder more(String id) => find.descendant(
    of: find.byKey(ValueKey(id)),
    matching: find.byType(PopupMenuButton<String>),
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
    'speech has five independent rows and a read-only bundled runtime',
    (tester) async {
      await installStep(tester);
      expect(find.text(l10n.componentsQwenRuntime), findsOneWidget);
      expect(find.text(l10n.qwenModelGroup), findsNothing);
      expect(find.text(l10n.localComponentDownload), findsNWidgets(4));
      expect(find.textContaining('5.75 GB'), findsNothing);
      expect(find.textContaining('3.90 GB'), findsOneWidget);
      expect(find.textContaining('1.85 GB'), findsOneWidget);
      expect(more('qwenAsrRuntime'), findsNothing);
      expect(fetches, 0);
      expect(readinessReads, 0);
      expect(serviceStarts, 0);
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
      await tester.ensureVisible(more('localTranslation'));
      await tester.tap(more('localTranslation'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.liveEngineImportZip), findsOneWidget);
    },
  );

  testWidgets(
    'ASR-only installed components enable setup without loading either model',
    (tester) async {
      installed.addAll({
        ComponentKind.qwenAsrRuntime: true,
        ComponentKind.qwenAsrModel: true,
      });
      await installStep(tester);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, l10n.qwenSetupFinish),
            )
            .onPressed,
        isNotNull,
      );
      expect(installed[ComponentKind.qwenAlignerModel], isNull);
      expect(find.text(l10n.qwenSetupReady), findsOneWidget);
      expect(readinessReads, 0);
      expect(serviceStarts, 0);
    },
  );

  testWidgets(
    'installed recognition leaves alignment independently installable',
    (tester) async {
      installed[ComponentKind.qwenAsrModel] = true;
      await pump(
        tester,
        child: qwen,
        state: const QwenAsrReadiness.unavailable('asrErrorQwenAlignerMissing'),
      );
      expect(
        action(ComponentKind.qwenAlignerModel, l10n.localComponentDownload),
        findsOneWidget,
      );
      await tester.tap(
        action(ComponentKind.qwenAlignerModel, l10n.localComponentDownload),
      );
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
    },
  );

  testWidgets('cancelled recognition download never starts alignment', (
    tester,
  ) async {
    await pump(
      tester,
      child: qwen,
      state: const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
    );
    await tester.tap(
      action(ComponentKind.qwenAsrModel, l10n.localComponentDownload),
    );
    await tester.pump();
    expect(store.installs, [ComponentKind.qwenAsrModel]);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.text(l10n.localComponentCancel));
    await tester.pumpAndSettle();
    expect(store.installs, [ComponentKind.qwenAsrModel]);
    expect(find.text(l10n.retry), findsOneWidget);
  });

  testWidgets('failed recognition download leaves the other model available', (
    tester,
  ) async {
    await pump(
      tester,
      child: qwen,
      state: const QwenAsrReadiness.unavailable('asrErrorQwenModelMissing'),
    );
    await tester.tap(
      action(ComponentKind.qwenAsrModel, l10n.localComponentDownload),
    );
    await tester.pump();
    store.pending.completeError(StateError('network failure'));
    await tester.pumpAndSettle();
    expect(store.installs, [ComponentKind.qwenAsrModel]);
    expect(find.text(l10n.retry), findsOneWidget);
    expect(
      find.textContaining(l10n.localComponentInstallFailed),
      findsOneWidget,
    );
  });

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
    await tester.tap(more('localTranslation'));
    await tester.pumpAndSettle();
    expect(find.text(l10n.liveEngineImportZip), findsOneWidget);
  });

  testWidgets(
    'standalone components include both speech groups and translation',
    (tester) async {
      await pump(tester, child: const LocalComponentsSectionBody());
      final row = tester.widget<AsrLocalComponents>(
        find.byType(AsrLocalComponents),
      );
      expect(
        row.kinds,
        containsAll([ComponentKind.mtRuntime, ComponentKind.mtModel]),
      );
      expect(
        row.kinds,
        containsAll([
          ComponentKind.qwenAsrRuntime,
          ComponentKind.qwenAsrModel,
          ComponentKind.qwenAlignerModel,
          ComponentKind.asrRuntime,
          ComponentKind.asrModel,
        ]),
      );
    },
  );

  testWidgets(
    'component rows fit narrow windows in all supported component locales',
    (tester) async {
      installed.addAll({
        ComponentKind.qwenAsrRuntime: true,
        ComponentKind.qwenAsrModel: true,
        ComponentKind.qwenAlignerModel: true,
      });
      for (final locale in [
        const Locale('en'),
        const Locale('zh'),
        const Locale('zh', 'CN'),
      ]) {
        await pump(
          tester,
          child: qwen,
          viewport: const Size(390, 844),
          locale: locale,
        );
        expect(tester.takeException(), isNull);
      }
      expect(readinessReads, 0);
    },
  );

  testWidgets('installed ASR-only Qwen skips setup without any model startup', (
    tester,
  ) async {
    installed.addAll({
      ComponentKind.qwenAsrRuntime: true,
      ComponentKind.qwenAsrModel: true,
    });
    await pump(
      tester,
      child: Consumer(
        builder: (context, ref, _) => TextButton(
          onPressed: () => maybeShowSetupWizard(context, ref),
          child: const Text('open-setup'),
        ),
      ),
    );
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
    expect(readinessReads, 0);
    expect(serviceStarts, 0);
  });

  testWidgets(
    'installed unknown Whisper supports repair and ZIP import without deleting it',
    (tester) async {
      installed[ComponentKind.asrRuntime] = true;
      await pump(
        tester,
        child: const AsrLocalComponents(
          kinds: [ComponentKind.asrRuntime, ComponentKind.asrModel],
          allowArchiveImport: true,
        ),
      );
      expect(find.text(l10n.componentsVersionUnknown), findsOneWidget);
      expect(
        find.text(l10n.componentsAppRelease('whisper-context-v2')),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.componentsRepairRuntime));
      await tester.pumpAndSettle();
      expect(find.text(l10n.componentsUpdateDescription), findsOneWidget);
      await tester.tap(find.text(l10n.localComponentCancel));
      await tester.pumpAndSettle();
      await tester.tap(more('asrRuntime'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.componentsRuntimeImport), findsOneWidget);
      expect(store.removals, isEmpty);
      expect(fetches, 0);
      expect(serviceStarts, 0);
    },
  );

  testWidgets(
    'current Whisper is read from its program; online checks stay explicit',
    (tester) async {
      installed[ComponentKind.asrRuntime] = true;
      whisperVersion = const ComponentRuntimeVersion(
        runtimeVersion: 'whisper-context-v2',
        engine: 'faster-whisper',
      );
      await pump(
        tester,
        child: const AsrLocalComponents(kinds: [ComponentKind.asrRuntime]),
      );
      expect(
        find.text(l10n.componentsRuntimeInstalled('whisper-context-v2')),
        findsOneWidget,
      );
      expect(find.text(l10n.componentsRuntimeCurrent), findsOneWidget);
      expect(find.text(l10n.componentsUpdateRuntime), findsNothing);
      expect(fetches, 0);
      await tester.tap(find.text(l10n.componentsCheckUpdates));
      await tester.pumpAndSettle();
      expect(fetches, 1);
      expect(
        find.text(l10n.componentsOnlineRelease('whisper-context-v2')),
        findsOneWidget,
      );
      expect(serviceStarts, 0);
      expect(readinessReads, 0);
    },
  );

  testWidgets(
    'failed installed runtime update remains visible alongside the preserved installation',
    (tester) async {
      installed[ComponentKind.asrRuntime] = true;
      container
          .read(componentProgressProvider.notifier)
          .update(
            ComponentKind.asrRuntime,
            ComponentProgress(
              phase: ComponentDownloadPhase.failed,
              error: l10n.componentsRuntimeInUse,
            ),
          );
      await pump(
        tester,
        child: const AsrLocalComponents(
          kinds: [ComponentKind.asrRuntime],
          allowArchiveImport: true,
        ),
      );
      expect(find.textContaining(l10n.componentsRuntimeInUse), findsOneWidget);
      expect(find.text(l10n.retry), findsOneWidget);
      expect(installed[ComponentKind.asrRuntime], isTrue);
    },
  );

  testWidgets(
    'deleting the aligner leaves the shared ASR model and bundled runtime intact',
    (tester) async {
      installed.addAll({
        ComponentKind.qwenAsrRuntime: true,
        ComponentKind.qwenAsrModel: true,
        ComponentKind.qwenAlignerModel: true,
      });
      await pump(tester, child: qwen);
      expect(more('qwenAsrRuntime'), findsNothing);
      await tester.tap(more('qwenAlignerModel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.localComponentDelete));
      await tester.pumpAndSettle();
      expect(find.text(l10n.localComponentDeleteDescription), findsOneWidget);
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.localComponentDelete),
      );
      await tester.pumpAndSettle();
      expect(store.removals, [ComponentKind.qwenAlignerModel]);
      expect(installed[ComponentKind.qwenAsrModel], isTrue);
      expect(installed[ComponentKind.qwenAsrRuntime], isTrue);
      expect(
        action(ComponentKind.qwenAlignerModel, l10n.localComponentDownload),
        findsOneWidget,
      );
    },
  );
}
