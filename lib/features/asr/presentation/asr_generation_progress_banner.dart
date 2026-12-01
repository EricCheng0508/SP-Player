library;

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_capability.dart';
import 'package:enjoy_player/features/ai/data/local_subgen_asr_capability.dart';
import 'package:enjoy_player/features/asr/application/asr_failure_messages.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_controller.dart';
import 'package:enjoy_player/features/asr/application/asr_generation_job.dart';
import 'package:enjoy_player/features/asr/application/asr_stage_pipeline.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Phases worth showing a live banner for (everything before a terminal one).
const _activePhases = {
  AsrGenerationPhase.extracting,
  AsrGenerationPhase.uploading,
  AsrGenerationPhase.recognizing,
  AsrGenerationPhase.aligning,
  AsrGenerationPhase.polling,
  AsrGenerationPhase.persisting,
};

class AsrGenerationProgressBanner extends ConsumerStatefulWidget {
  const AsrGenerationProgressBanner({required this.mediaId, super.key});

  final String mediaId;

  @override
  ConsumerState<AsrGenerationProgressBanner> createState() =>
      _AsrGenerationProgressBannerState();
}

class _AsrGenerationProgressBannerState
    extends ConsumerState<AsrGenerationProgressBanner> {
  Timer? _ticker;
  Timer? _noteTimer;
  String? _note;
  Color? _noteColor;
  IconData? _noteIcon;
  String? _taskEngine;
  DateTime? _taskStartedAt;
  bool _qwenTask = false;
  bool _alignmentObserved = false;

  @override
  void initState() {
    super.initState();
    final initial = ref
        .read(asrGenerationControllerProvider(widget.mediaId))
        .valueOrNull;
    if (initial != null)
      _captureTask(
        initial,
        identifyEngine: initial.phase == AsrGenerationPhase.extracting,
      );
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _noteTimer?.cancel();
    super.dispose();
  }

  /// Shows a transient terminal note ("已完成" / cancelled / error) that
  /// auto-dismisses after a few seconds — the live banner used to vanish
  /// without any completion feedback.
  void _showNote(AsrGenerationJob job) {
    final l10n = AppLocalizations.of(context)!;
    final phase = job.phase;
    _noteTimer?.cancel();
    if (phase == AsrGenerationPhase.success) {
      _note = l10n.asrStatusSuccess;
      _noteColor = EnjoyThemeTokens.of(context).brandInk;
      _noteIcon = EnjoyIcons.checkCircle;
    } else if (phase == AsrGenerationPhase.cancelled) {
      _note = l10n.asrStatusCancelled;
      _noteColor = null;
      _noteIcon = EnjoyIcons.info;
    } else {
      _note = asrMessageForKey(l10n, job.errorMessage);
      _noteColor = Theme.of(context).colorScheme.error;
      _noteIcon = EnjoyIcons.error;
    }
    _noteTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() {
        _note = null;
        _noteColor = null;
        _noteIcon = null;
      });
    });
  }

  String _formatElapsed(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  void _captureTask(AsrGenerationJob job, {required bool identifyEngine}) {
    _taskStartedAt = job.startedAt;
    _taskEngine = null;
    _qwenTask = false;
    _alignmentObserved = job.phase == AsrGenerationPhase.aligning;
    if (!identifyEngine) return;
    final capability = ref.read(asrCapabilityProvider);
    if (capability is LocalQwenAsrCapability) {
      _taskEngine = localAsrEngineLabel(qwenInstalled: true);
      _qwenTask = true;
    } else if (capability is LocalSubgenAsrCapability) {
      _taskEngine = localAsrEngineLabel(qwenInstalled: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = ref
        .watch(asrGenerationControllerProvider(widget.mediaId))
        .valueOrNull;
    final phase = job?.phase;

    ref.listen(asrGenerationControllerProvider(widget.mediaId), (
      previous,
      next,
    ) {
      final prevPhase = previous?.valueOrNull?.phase;
      final nextPhase = next.valueOrNull?.phase;
      if (nextPhase == null || identical(prevPhase, nextPhase)) return;
      final nextJob = next.valueOrNull!;
      if (_activePhases.contains(nextPhase)) {
        if (nextJob.startedAt != _taskStartedAt ||
            !_activePhases.contains(prevPhase)) {
          _captureTask(nextJob, identifyEngine: true);
        }
        if (nextPhase == AsrGenerationPhase.aligning) _alignmentObserved = true;
      }
      if (nextPhase == AsrGenerationPhase.success ||
          nextPhase == AsrGenerationPhase.cancelled ||
          nextPhase == AsrGenerationPhase.error) {
        _showNote(next.valueOrNull!);
      }
    });

    if (phase == null || !_activePhases.contains(phase)) {
      return _buildNote();
    }

    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    if (job!.engineName case final engine?) {
      _taskEngine = engine;
      _qwenTask = engine == 'Qwen3-ASR';
    }
    final progress = job.progress;
    // Only the Qwen sidecar reports a real stage percentage. The local Whisper
    // service answers in one shot after the whole clip, so its "progress" is a
    // time estimate that stalls around 20% and then vanishes when the real
    // result lands — it reads as a failure. Show an indeterminate bar there.
    final determinate =
        _qwenTask &&
        progress != null &&
        (phase == AsrGenerationPhase.recognizing ||
            phase == AsrGenerationPhase.aligning);
    final percent = determinate ? '${(progress * 100).round()}%' : null;
    final startedAt = job.startedAt;
    final elapsed = startedAt == null
        ? null
        : DateTime.now().difference(startedAt);
    final phaseText = asrMessageForKey(l10n, asrPhaseMessageKey(phase));
    final stages = asrStageViews(
      phase,
      alignInstalled:
          _qwenTask ||
          _alignmentObserved ||
          phase == AsrGenerationPhase.aligning,
    );

    final infoParts = <String>[
      if (elapsed != null)
        '${l10n.asrBannerElapsed} ${_formatElapsed(elapsed)}',
      if (_taskEngine case final engine?) l10n.asrBannerEngine(engine),
      if (percent != null) percent,
      phaseText,
    ];

    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: _StageBreadcrumb(stages: stages)),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: l10n.asrLongMediaConfirmCancel,
                  icon: const Icon(EnjoyIcons.close, size: 20),
                  onPressed: () => ref
                      .read(
                        asrGenerationControllerProvider(
                          widget.mediaId,
                        ).notifier,
                      )
                      .cancel(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: determinate ? progress.clamp(0.0, 1.0) : null,
              minHeight: 3,
            ),
            const SizedBox(height: 6),
            Text(
              infoParts.join('  ·  '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  /// The transient terminal note, or nothing.
  Widget _buildNote() {
    final note = _note;
    if (note == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            if (_noteIcon != null) ...[
              Icon(_noteIcon, size: 16, color: _noteColor),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                note,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: _noteColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 提取音频 → 识别 → 对齐 → 断句 chips with done/active/pending styling.
class _StageBreadcrumb extends StatelessWidget {
  const _StageBreadcrumb({required this.stages});

  final List<AsrStageView> stages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    Widget chip(AsrStageView view) {
      final label = switch (view.stage) {
        AsrStage.extract => l10n.asrStageExtract,
        AsrStage.recognize => l10n.asrStageRecognize,
        AsrStage.align => l10n.asrStageAlign,
        AsrStage.segment => l10n.asrStageSegment,
      };
      final active = view.state == AsrStageState.active;
      final color = active
          ? theme.colorScheme.primary
          : theme.colorScheme.onSurfaceVariant;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (view.state == AsrStageState.done) ...[
            Icon(EnjoyIcons.check, size: 13, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: color,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      );
    }

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 2,
      children: [
        for (final view in stages) ...[
          if (view != stages.first)
            Icon(
              EnjoyIcons.chevronRight,
              size: 14,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          chip(view),
        ],
      ],
    );
  }
}
