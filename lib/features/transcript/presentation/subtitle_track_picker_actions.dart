/// The transcript actions at the foot of the phone Subtitles & display sheet
/// (desktop puts the same actions in the player's ⋯ More menu).
library;

import 'package:flutter/material.dart';

import 'package:enjoy_player/core/theme/widgets/editorial_header.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'transcript_actions.dart';
import 'transcript_busy_action.dart';

class TranscriptActionsList extends StatelessWidget {
  const TranscriptActionsList({required this.actions, super.key});

  final List<TranscriptAction> actions;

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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: EnjoyOverline(l10n.playerMoreTranscriptSection),
        ),
        for (final action in actions)
          TranscriptBusyListTile(
            key: action.key,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            icon: action.icon,
            title: action.label,
            onTap: () => _invoke(context, action),
          ),
      ],
    );
  }
}
