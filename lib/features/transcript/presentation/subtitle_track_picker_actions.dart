/// The transcript actions at the foot of the Subtitles & display panel.
///
/// Editing, importing, generation and word timings stay in the open; the
/// infrequent maintenance actions (cloud refresh, download) fold into one
/// collapsed group so the panel stays short.
library;

import 'package:flutter/material.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/editorial_header.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'transcript_actions.dart';
import 'transcript_busy_action.dart';

/// Actions worth surfacing without a tap: edit, import, extract, generate and
/// word-timing enrichment. Word timings stay visible because the Display
/// switches hide themselves until a track has them, so this row is the only
/// pointer to that job.
const Set<TranscriptActionKind> _primaryKinds = {
  TranscriptActionKind.edit,
  TranscriptActionKind.importFile,
  TranscriptActionKind.embeddedSubtitles,
  TranscriptActionKind.aiTranscript,
  TranscriptActionKind.retranslate,
  TranscriptActionKind.wordTimings,
};

class TranscriptActionsList extends StatefulWidget {
  const TranscriptActionsList({required this.actions, super.key});

  final List<TranscriptAction> actions;

  @override
  State<TranscriptActionsList> createState() => _TranscriptActionsListState();
}

class _TranscriptActionsListState extends State<TranscriptActionsList> {
  bool _moreExpanded = false;

  /// Closes the sheet hosting this list, then runs the action.
  ///
  /// The actions used to run against the sheet's own context and never closed
  /// it, so「重新转写」left the panel open while the language picker and the
  /// long-media confirm stacked above it — and it stayed open afterwards with
  /// nothing to dismiss it. The Navigator's context is used for the action so
  /// the dialogs and routes it opens belong to the page, not to the sheet that
  /// is being torn down.
  Future<void> _invoke(BuildContext context, TranscriptAction action) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final hostContext = navigator.context;
    if (navigator.canPop()) navigator.pop();
    return action.run(hostContext);
  }

  Widget _tile(BuildContext context, TranscriptAction action) {
    return TranscriptBusyListTile(
      key: action.key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      icon: action.icon,
      title: action.label,
      onTap: () => _invoke(context, action),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = EnjoyThemeTokens.of(context);
    final primary = widget.actions
        .where((action) => _primaryKinds.contains(action.kind))
        .toList();
    final more = widget.actions
        .where((action) => !_primaryKinds.contains(action.kind))
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: EnjoyOverline(l10n.playerMoreTranscriptSection),
        ),
        for (final action in primary) _tile(context, action),
        if (more.isNotEmpty) ...[
          EnjoyPressable(
            key: const ValueKey('transcript-actions-more-toggle'),
            onTap: () => setState(() => _moreExpanded = !_moreExpanded),
            borderRadius: BorderRadius.circular(12),
            pressedScale: 1,
            washColor: t.sunk,
            selected: _moreExpanded,
            semanticsLabel: l10n.playerMore,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.playerMore,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: t.ink2,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _moreExpanded ? 0.25 : 0,
                    duration: t.motionFast,
                    curve: Curves.easeOut,
                    child: Icon(
                      EnjoyIcons.chevronRight,
                      size: 16,
                      color: t.ink3,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: t.motionStandard,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            clipBehavior: Clip.hardEdge,
            child: _moreExpanded
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in more) _tile(context, action),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ],
    );
  }
}
