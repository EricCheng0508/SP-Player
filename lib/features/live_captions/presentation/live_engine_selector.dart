import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_button.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

String liveEngineLabel(AppLocalizations l10n, LiveCaptionEngine engine) =>
    l10n.liveEngineNemotron;

String liveEngineStatusLabel(
  AppLocalizations l10n,
  LiveEngineReadiness readiness,
) => switch (readiness.status) {
  LiveEngineStatus.ready => l10n.liveEngineReady,
  LiveEngineStatus.loadFailed => l10n.liveEngineLoadFailed,
  LiveEngineStatus.missingComponents => l10n.liveEngineNemotronMissing,
};

class LiveEngineSelector extends ConsumerStatefulWidget {
  const LiveEngineSelector({super.key});

  @override
  ConsumerState<LiveEngineSelector> createState() => _LiveEngineSelectorState();
}

class _LiveEngineSelectorState extends ConsumerState<LiveEngineSelector> {
  bool _busy = false;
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
    final readiness = availability.asData?.value;
    final loading = availability.isLoading || preference.isLoading;
    final current = !loading ? readiness : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.liveEngineTitle,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Text(
          l10n.liveEngineSelected(l10n.liveEngineNemotron),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Text(
          loading || current == null && !availability.hasError
              ? l10n.liveEngineChecking
              : current == null
              ? l10n.errorGenericLoadFailed
              : liveEngineStatusLabel(l10n, current),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        ...[
          const SizedBox(height: 8),
          AsrLocalComponents(
            key: const ValueKey('live-engine-components-nemotron'),
            kinds: LiveCaptionEngine.nemotron.components,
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
            onPressed: _busy || loading
                ? null
                : () => _run(() async {
                    await ref
                        .read(liveEngineReadinessProvider.notifier)
                        .refresh();
                  }),
            child: Text(l10n.liveEngineCheckAgain),
          ),
        ),
      ],
    );
  }
}
