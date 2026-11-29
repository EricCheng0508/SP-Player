import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_button.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

String liveEngineLabel(AppLocalizations l10n, LiveCaptionEngine engine) =>
    engine == LiveCaptionEngine.nemotron
    ? l10n.liveEngineNemotron
    : l10n.liveEngineWhisper;

String liveEngineStatusLabel(
  AppLocalizations l10n,
  LiveEngineReadiness readiness,
) => switch (readiness.status) {
  LiveEngineStatus.ready => l10n.liveEngineReady,
  LiveEngineStatus.needsStart => l10n.liveEngineNeedsStart,
  LiveEngineStatus.loadFailed => l10n.liveEngineLoadFailed,
  LiveEngineStatus.missingComponents =>
    readiness.engine == LiveCaptionEngine.nemotron
        ? l10n.liveEngineNemotronMissing
        : l10n.liveEngineWhisperMissing,
};

class LiveEngineSelector extends ConsumerStatefulWidget {
  const LiveEngineSelector({super.key});

  @override
  ConsumerState<LiveEngineSelector> createState() => _LiveEngineSelectorState();
}

class _LiveEngineSelectorState extends ConsumerState<LiveEngineSelector> {
  bool _busy = false;
  LiveCaptionEngine? _targetEngine;

  Future<void> _select(LiveCaptionEngine value) async {
    if (_busy) return;
    setState(() => _targetEngine = value);
    try {
      await _run(
        () => ref
            .read(liveCaptionsControllerProvider.notifier)
            .selectEngine(value),
      );
    } finally {
      if (mounted) setState(() => _targetEngine = null);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object {
      if (mounted) {
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final preference = ref.watch(liveCaptionEngineProvider);
    final availability = ref.watch(liveEngineReadinessProvider);
    final engine = _targetEngine ?? preference.asData?.value;
    final readiness = availability.asData?.value;
    final loading = availability.isLoading || preference.isLoading;
    final current =
        !loading && _targetEngine == null && readiness?.engine == engine
        ? readiness
        : null;
    final showComponents =
        engine != null &&
        !(engine == LiveCaptionEngine.whisper && current?.ready == true);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.liveEngineTitle,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        EnjoySegmentedControl<LiveCaptionEngine>(
          expand: true,
          value: engine ?? LiveCaptionEngine.nemotron,
          segments: [
            EnjoySegment(
              value: LiveCaptionEngine.nemotron,
              label: l10n.liveEngineNemotron,
            ),
            EnjoySegment(
              value: LiveCaptionEngine.whisper,
              label: l10n.liveEngineWhisper,
            ),
          ],
          onChanged: _busy || preference.isLoading || engine == null
              ? null
              : _select,
        ),
        const SizedBox(height: 8),
        if (engine != null)
          Text(
            l10n.liveEngineSelected(liveEngineLabel(l10n, engine)),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        Text(
          _targetEngine != null
              ? l10n.liveEngineSwitching(liveEngineLabel(l10n, _targetEngine!))
              : loading || current == null && !availability.hasError
              ? l10n.liveEngineChecking
              : current == null
              ? l10n.errorGenericLoadFailed
              : liveEngineStatusLabel(l10n, current),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (showComponents) ...[
          const SizedBox(height: 8),
          AsrLocalComponents(
            key: ValueKey('live-engine-components-${engine.name}'),
            kinds: engine.components,
            allowArchiveImport: true,
            onChanged: () => _run(() async {
              await ref.read(liveCaptionsControllerProvider.notifier).stop();
              ref.invalidate(liveEngineReadinessProvider);
            }),
          ),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: EnjoyButton.secondary(
            size: EnjoyButtonSize.small,
            onPressed: _busy || loading || engine == null
                ? null
                : () => _run(() async {
                    await ref
                        .read(liveEngineReadinessProvider.notifier)
                        .refresh(
                          activate:
                              current?.status == LiveEngineStatus.needsStart ||
                              current?.status == LiveEngineStatus.loadFailed,
                        );
                  }),
            child: Text(
              engine == LiveCaptionEngine.whisper &&
                      (current?.status == LiveEngineStatus.needsStart ||
                          current?.status == LiveEngineStatus.loadFailed)
                  ? l10n.liveEngineStartWhisper
                  : l10n.liveEngineCheckAgain,
            ),
          ),
        ),
      ],
    );
  }
}
