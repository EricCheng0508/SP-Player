import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/local_subgen_asr_capability.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_controller.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/presentation/asr_generation_progress_banner.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _PinnedAsrGenerationCtrl extends AsrGenerationController {
  _PinnedAsrGenerationCtrl(this.job);
  final AsrGenerationJob? job;
  @override
  AsyncValue<AsrGenerationJob?> build(String mediaId) => AsyncValue.data(job);
  void update(AsrGenerationJob job) => state = AsyncData(job);
}

Widget _wrap(ProviderContainer container) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: const Scaffold(body: AsrGenerationProgressBanner(mediaId: 'm1')),
  ),
);

ProviderContainer _container(AsrGenerationJob job, {bool qwen = false}) =>
    ProviderContainer(
      overrides: [
        asrCapabilityProvider.overrideWithValue(
          qwen ? LocalQwenAsrCapability() : LocalSubgenAsrCapability(),
        ),
        asrGenerationControllerProvider(
          'm1',
        ).overrideWith(() => _PinnedAsrGenerationCtrl(job)),
      ],
    );

void main() {
  testWidgets(
    'already running recognition does not claim the newly selected engine',
    (tester) async {
      final job = AsrGenerationJob(
        mediaId: 'm1',
        language: 'en',
        phase: AsrGenerationPhase.recognizing,
        startedAt: DateTime.now(),
        progress: 0.42,
      );
      final container = _container(job);
      addTearDown(container.dispose);
      await tester.pumpWidget(_wrap(container));
      expect(find.text('Extract audio'), findsOneWidget);
      expect(find.text('Recognize'), findsOneWidget);
      expect(find.text('Segment'), findsOneWidget);
      expect(find.text('Align'), findsNothing);
      expect(find.textContaining('Whisper large-v3-turbo'), findsNothing);
      expect(find.byIcon(EnjoyIcons.close), findsOneWidget);
      // A run whose engine cannot report a real stage percentage shows an
      // indeterminate bar instead of a fake one that stalls near 20%.
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('persisting never marks unused CTC alignment complete', (
    tester,
  ) async {
    final job = AsrGenerationJob(
      mediaId: 'm1',
      language: 'en',
      phase: AsrGenerationPhase.persisting,
      startedAt: DateTime.now(),
    );
    final container = _container(job);
    addTearDown(container.dispose);
    await tester.pumpWidget(_wrap(container));
    expect(find.text('Align'), findsNothing);
    expect(find.text('Segment'), findsOneWidget);
    expect(find.byIcon(EnjoyIcons.check), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('actual aligning phase shows determinate native percent', (
    tester,
  ) async {
    final job = AsrGenerationJob(
      mediaId: 'm1',
      language: 'en',
      phase: AsrGenerationPhase.aligning,
      startedAt: DateTime.now(),
      progress: 0.67,
      engineName: 'Qwen3-ASR',
    );
    final container = _container(job, qwen: true);
    addTearDown(container.dispose);
    await tester.pumpWidget(_wrap(container));
    expect(find.text('Align'), findsOneWidget);
    expect(find.textContaining('67%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.67,
    );
    final controller =
        container.read(asrGenerationControllerProvider('m1').notifier)
            as _PinnedAsrGenerationCtrl;
    controller.update(
      job.copyWith(phase: AsrGenerationPhase.persisting, clearProgress: true),
    );
    await tester.pump();
    expect(find.text('Align'), findsOneWidget);
    expect(find.byIcon(EnjoyIcons.check), findsNWidgets(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Qwen task captured at extraction includes its actual alignment path',
    (tester) async {
      final job = AsrGenerationJob(
        mediaId: 'm1',
        language: 'en',
        phase: AsrGenerationPhase.extracting,
        startedAt: DateTime.now(),
      );
      final container = _container(job, qwen: true);
      addTearDown(container.dispose);
      await tester.pumpWidget(_wrap(container));
      expect(find.text('Align'), findsOneWidget);
      expect(find.textContaining('Qwen3-ASR'), findsOneWidget);
      final controller =
          container.read(asrGenerationControllerProvider('m1').notifier)
              as _PinnedAsrGenerationCtrl;
      controller.update(
        job.copyWith(phase: AsrGenerationPhase.recognizing, progress: 0.5),
      );
      await tester.pump();
      expect(find.textContaining('Qwen3-ASR'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('task engine wins over a later settings selection', (
    tester,
  ) async {
    final job = AsrGenerationJob(
      mediaId: 'm1',
      language: 'en',
      phase: AsrGenerationPhase.recognizing,
      startedAt: DateTime.now(),
      engineName: 'Qwen3-ASR',
      progress: 0.2,
    );
    final container = _container(job);
    addTearDown(container.dispose);
    await tester.pumpWidget(_wrap(container));
    expect(find.textContaining('Qwen3-ASR'), findsOneWidget);
    expect(find.textContaining('Whisper'), findsNothing);
    expect(find.text('Align'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('terminal phases render nothing', (tester) async {
    final job = AsrGenerationJob(
      mediaId: 'm1',
      language: 'en',
      phase: AsrGenerationPhase.success,
      startedAt: DateTime.now(),
    );
    final container = _container(job);
    addTearDown(container.dispose);
    await tester.pumpWidget(_wrap(container));
    expect(find.text('Recognize'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
