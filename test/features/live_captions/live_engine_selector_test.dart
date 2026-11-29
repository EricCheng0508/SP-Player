import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_captions_screen.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_engine_selector.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class _EmptyHistory extends LiveCaptionsStore {
  @override
  Future<List<LiveCaptionSession>> loadAll() async => [];
}

class _Preference extends LiveCaptionEnginePreference {
  @override
  Future<LiveCaptionEngine> build() => Future.value(LiveCaptionEngine.nemotron);
  @override
  Future<void> persistSelection(LiveCaptionEngine engine) async {
    state = AsyncData(engine);
  }
}

class _UiCaptions extends LiveCaptionsController {
  @override
  LiveCaptionsState build() => const LiveCaptionsState();
  @override
  Future<void> stop() async {}
}

void main() {
  late AppDatabase db;
  late Directory root;
  late ProviderContainer container;
  var installed = false;
  var loaded = false;

  setUp(() async {
    db = AppDatabase(executor: NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('live-engine-ui-');
    installed = false;
    loaded = false;
  });

  void initializeContainer() {
    container = ProviderContainer(
      overrides: [
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        liveCaptionEngineProvider.overrideWith(_Preference.new),
        liveCaptionsControllerProvider.overrideWith(_UiCaptions.new),
        appDatabaseProvider.overrideWith(
          (_) => throw StateError('unexpected user settings'),
        ),
        componentRootSettingProvider.overrideWith((_) async => root.path),
        componentInstalledProvider.overrideWithValue(const {}),
        componentStoreProvider.overrideWithValue(
          ComponentStore(rootOverride: root.path),
        ),
        liveCaptionsStoreProvider.overrideWithValue(_EmptyHistory()),
        liveEngineProbeProvider.overrideWithValue(
          AsyncData(
            LiveEngineProbe(
              isInstalled: (_) => installed,
              loadNemotron: () => loaded,
            ),
          ),
        ),
      ],
    );
  }

  tearDown(() async {
    container.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    initializeContainer();
    await container.read(liveEngineReadinessProvider.future);
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF7B61FF));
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
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shared single-engine panels show only Nemotron dependencies', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await pump(
      tester,
      const SingleChildScrollView(
        child: Column(children: [LiveEngineSelector(), LiveEngineSelector()]),
      ),
    );
    expect(find.byType(EnjoySegmentedControl<LiveCaptionEngine>), findsNothing);
    expect(find.text(l10n.liveEngineWhisper), findsNothing);
    expect(
      find.text(l10n.liveEngineSelected(l10n.liveEngineNemotron)),
      findsNWidgets(2),
    );
    final rows = tester
        .widgetList<AsrLocalComponents>(find.byType(AsrLocalComponents))
        .toList();
    expect(rows, hasLength(2));
    for (final row in rows) {
      expect(row.kinds, [ComponentKind.liveAsr]);
    }
    expect(container.read(liveEngineCanStartProvider), isFalse);
  });

  testWidgets('installed model remains unavailable when native loading fails', (
    tester,
  ) async {
    installed = true;
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await pump(tester, const LiveEngineSelector());
    expect(find.text(l10n.liveEngineLoadFailed), findsOneWidget);
    expect(find.text(l10n.liveEngineReady), findsNothing);
    expect(container.read(liveEngineCanStartProvider), isFalse);
  });

  testWidgets('home enables new session only after actual load succeeds', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await pump(tester, const LiveCaptionsScreen());
    final newSession = find.ancestor(
      of: find.text('新会话'),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(tester.widget<FilledButton>(newSession).onPressed, isNull);
    installed = true;
    loaded = true;
    await tester.tap(find.text(l10n.liveEngineCheckAgain));
    await tester.pumpAndSettle();
    expect(container.read(liveEngineCanStartProvider), isTrue);
    expect(tester.widget<FilledButton>(newSession).onPressed, isNotNull);
    expect(find.byType(AsrLocalComponents), findsOneWidget);
    expect(find.text(l10n.liveEngineWhisper), findsNothing);
  });
}
