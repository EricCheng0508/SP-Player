import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/local_components/application/component_runtime_controller.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

const _speechKinds = [
  ComponentKind.qwenAsrRuntime,
  ComponentKind.qwenAsrModel,
  ComponentKind.qwenAlignerModel,
  ComponentKind.asrRuntime,
  ComponentKind.asrModel,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        componentRootSettingProvider.overrideWith((_) async => 'widget-root'),
        componentInstalledProvider.overrideWithValue(const {}),
        componentRuntimeVersionProvider(
          ComponentKind.asrRuntime,
        ).overrideWith((ref) async => null),
        componentRuntimeVersionProvider(
          ComponentKind.qwenAsrRuntime,
        ).overrideWith((ref) async => null),
        qwenAsrReadinessProvider.overrideWith(
          (_) => const Stream<QwenAsrReadiness>.empty(),
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  Future<AppLocalizations> pumpSection(
    WidgetTester tester,
    Widget child,
  ) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(
      tester.element(find.byType(AsrLocalComponents)),
    )!;
  }

  void reportProgress(
    ComponentKind kind,
    ComponentDownloadPhase phase, {
    int receivedBytes = 0,
    int totalBytes = 0,
  }) {
    container
        .read(componentProgressProvider.notifier)
        .update(
          kind,
          ComponentProgress(
            phase: phase,
            receivedBytes: receivedBytes,
            totalBytes: totalBytes,
          ),
        );
  }

  testWidgets(
    'progress for a kind this section does not show rebuilds no row and no section',
    (tester) async {
      await pumpSection(
        tester,
        const AsrLocalComponents(
          kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
        ),
      );

      final rows = componentUnitRowBuildCount;
      final sections = componentSectionBuildCount;
      reportProgress(
        ComponentKind.asrModel,
        ComponentDownloadPhase.downloading,
        receivedBytes: 4096,
        totalBytes: 8192,
      );
      await tester.pump();
      reportProgress(
        ComponentKind.asrModel,
        ComponentDownloadPhase.downloading,
        receivedBytes: 8192,
        totalBytes: 8192,
      );
      await tester.pump();

      expect(componentUnitRowBuildCount, rows);
      expect(componentSectionBuildCount, sections);
    },
  );

  testWidgets('progress for a shown kind rebuilds only its own row', (
    tester,
  ) async {
    await pumpSection(tester, const AsrLocalComponents(kinds: _speechKinds));
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AsrLocalComponents)),
    )!;
    expect(find.text(l10n.localComponentDownload), findsNWidgets(4));

    final rows = componentUnitRowBuildCount;
    final sections = componentSectionBuildCount;
    reportProgress(
      ComponentKind.asrModel,
      ComponentDownloadPhase.downloading,
      receivedBytes: 1024,
      totalBytes: 4096,
    );
    await tester.pump();

    expect(componentUnitRowBuildCount, rows + 1);
    expect(componentSectionBuildCount, sections);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  test('the catalog no longer ships unpublished optional packs', () {
    final kinds = kComponentSpecs.map((spec) => spec.kind).toSet();
    expect(kinds.contains(ComponentKind.asrRuntime), isTrue);
    expect(kinds.contains(ComponentKind.mtRuntime), isTrue);
    expect(kComponentSpecs.where((spec) => !spec.available), isEmpty);
  });

  testWidgets('speech rows state the engine each component actually serves', (
    tester,
  ) async {
    final l10n = await pumpSection(
      tester,
      const AsrLocalComponents(kinds: _speechKinds),
    );

    expect(find.text(l10n.aiComponentsAsrRuntimeNote), findsOneWidget);
    expect(find.text(l10n.aiComponentsAsrModelNote), findsOneWidget);
    expect(find.text(l10n.aiComponentsQwenAsrNote), findsOneWidget);
    expect(find.text(l10n.componentsUsageOffline), findsOneWidget);
    expect(find.text(l10n.componentsUsageLive), findsOneWidget);
    expect(find.text(l10n.componentsUsageScore), findsOneWidget);
    expect(find.text(l10n.componentsAlignerNote), findsOneWidget);
    expect(find.byKey(const ValueKey('qwenAsrModel')), findsOneWidget);
    expect(find.byKey(const ValueKey('qwenAlignerModel')), findsOneWidget);
  });

  testWidgets('translation rows state the offline local translation stack', (
    tester,
  ) async {
    final l10n = await pumpSection(
      tester,
      const AsrLocalComponents(
        kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
      ),
    );

    expect(find.text(l10n.aiComponentsLocalTranslationNote), findsOneWidget);
    expect(find.text(l10n.aiComponentsQwenAsrNote), findsNothing);
    expect(find.text(l10n.aiComponentsAsrModelNote), findsNothing);
  });
}
