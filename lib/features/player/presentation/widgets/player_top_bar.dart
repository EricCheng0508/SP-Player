/// Duet player top bar (ADR-0093, canvas v30) — collapse + title/meta, the
/// centered mode switch, then Share and the Subtitles chip. The former ⋯
/// More entry is gone: its actions live in their own surfaces (subtitle
/// sheet, library Edit details, Settings → keyboard shortcuts) and the
/// loop-clip export rides the Echo loop's own action menu.
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/interaction/haptics.dart';
import 'package:enjoy_player/core/application/app_preferences_provider.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/presentation/language_labels.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_avatar.dart';
import 'package:enjoy_player/core/utils/time_format.dart';
import 'package:enjoy_player/core/window/desktop_window.dart';
import 'package:enjoy_player/features/player/application/echo_mode_provider.dart';
import 'package:enjoy_player/features/player/application/player_collapse.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/application/player_interactions.dart';
import 'package:enjoy_player/features/player/application/player_lens_provider.dart';
import 'package:enjoy_player/features/player/domain/player_lens.dart';
import 'package:enjoy_player/features/hotkeys/presentation/hotkey_tooltip_label.dart';
import 'package:enjoy_player/features/onboarding/domain/onboarding_tip_id.dart';
import 'package:enjoy_player/features/onboarding/presentation/onboarding_target.dart';
import 'package:enjoy_player/features/share_poster/presentation/share_practice_poster_button.dart';
import 'package:enjoy_player/features/library/presentation/edit_media_details.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_sheet.dart';
import 'package:enjoy_player/features/player/presentation/player_page_split.dart';
import 'player_window_chrome.dart';
import 'player_top_bar_chip.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class PlayerTopBar extends ConsumerWidget {
  const PlayerTopBar({
    required this.mediaId,
    this.inVideoColumn = false,
    super.key,
  });

  final bool inVideoColumn;

  final String mediaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tt = Theme.of(context).textTheme;
    final chrome = ref.watch(playerControllerProvider.select(playbackChromeOf));
    final echoActive = ref.watch(echoModeProvider.select((e) => e.active));
    final lens = ref.watch(playerLensProvider);
    final hasLines =
        ref.watch(transcriptHasLinesForMediaProvider(mediaId)).value ?? false;
    final collapseTooltip = hotkeyTooltipLabel(
      ref,
      'player.toggleExpand',
      l10n.hotkeysDescToggleExpand,
    );

    final phone =
        !inVideoColumn &&
        MediaQuery.sizeOf(context).width < t.breakpointCompact;
    final barHeight = phone ? null : kPlayerPageHeaderHeight;
    final leadingPad = phone || inVideoColumn ? 6.0 : 10.0;
    final trailingPad = phone ? 8.0 : 6.0;
    return Container(
      height: barHeight,
      decoration: BoxDecoration(
        color: t.paper,
        border: Border(bottom: BorderSide(color: t.line)),
      ),
      child: PlayerWindowDragRegion(
        child: Padding(
          padding: EdgeInsets.fromLTRB(leadingPad, 0, trailingPad, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (inVideoColumn) {
                final title = Tooltip(
                  message: l10n.mediaEditDetails,
                  child: EnjoyPressable(
                    key: const ValueKey('player-top-bar-edit-details'),
                    onTap: () =>
                        unawaited(editMediaDetailsForId(context, ref, mediaId)),
                    borderRadius: BorderRadius.circular(8),
                    pressedScale: 1,
                    semanticsLabel: l10n.mediaEditDetails,
                    child: Text(
                      chrome?.mediaTitle ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: t.ink,
                      ),
                    ),
                  ),
                );
                return Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: collapseTooltip,
                            icon: const Icon(EnjoyIcons.chevronDown, size: 18),
                            color: t.ink2,
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                unawaited(collapseExpandedPlayer(ref, context)),
                          ),
                          if (constraints.maxWidth >= 560) ...[
                            const SizedBox(width: 6),
                            Expanded(child: IgnorePointer(child: title)),
                          ],
                        ],
                      ),
                    ),
                    _ModeSegmented(
                      lens: lens,
                      lensesEnabled: hasLines,
                      compact: true,
                      dense: constraints.maxWidth < 560,
                    ),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (constraints.maxWidth >= 560)
                            _ShareAction(
                              mediaId: mediaId,
                              echoActive: echoActive,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              }
              if (constraints.maxWidth < t.breakpointCompact) {
                return _PhoneTopBar(
                  mediaId: mediaId,
                  chrome: chrome,
                  echoActive: echoActive,
                  echoEnabled: hasLines,
                );
              }
              final showShare = constraints.maxWidth >= 1100;
              final showSubtitleLabel = constraints.maxWidth >= 980;
              return Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: collapseTooltip,
                          icon: const Icon(EnjoyIcons.chevronDown, size: 20),
                          color: t.ink2,
                          onPressed: () =>
                              unawaited(collapseExpandedPlayer(ref, context)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              EnjoyPressable(
                                key: const ValueKey(
                                  'player-top-bar-edit-details',
                                ),
                                onTap: () => unawaited(
                                  editMediaDetailsForId(context, ref, mediaId),
                                ),
                                borderRadius: BorderRadius.circular(8),
                                pressedScale: 1,
                                semanticsLabel: l10n.mediaEditDetails,
                                child: Text(
                                  chrome?.mediaTitle ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tt.labelLarge?.copyWith(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: t.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _metaLine(context, ref, chrome),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.labelSmall?.copyWith(
                                  fontSize: 12.5,
                                  color: t.ink3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  _ModeSegmented(lens: lens, lensesEnabled: hasLines),
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (showShare)
                          _ShareAction(
                            mediaId: mediaId,
                            echoActive: echoActive,
                            labeled: true,
                          ),
                        if (showShare) const SizedBox(width: 4),
                        _SubtitlesAction(
                          mediaId: mediaId,
                          showLabel: showSubtitleLabel,
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  String _metaLine(
    BuildContext context,
    WidgetRef ref,
    PlaybackChrome? chrome,
  ) {
    if (chrome == null) return '';
    final l10n = AppLocalizations.of(context)!;
    final kind = chrome.mediaType == 'video'
        ? l10n.miniPlayerMediaVideo
        : l10n.miniPlayerMediaAudio;
    final duration = formatDurationHmsSeconds(chrome.durationSeconds);
    final language = languageEndonymLabel(chrome.language);
    final native = languageEndonymLabel(
      ref.read(appPreferencesCtrlProvider).valueOrNull?.effectiveNativeLanguage,
    );
    return [
      kind,
      duration,
      if (language != null) language,
      if (native != null && native != language) native,
    ].join(' · ');
  }
}

bool echoModeShortcutVisible() => isDesktop;

class _ModeSegmented extends ConsumerWidget {
  const _ModeSegmented({
    required this.lens,
    required this.lensesEnabled,
    this.compact = false,
    this.dense = false,
  });

  final PlayerLens lens;

  /// Echo and Dictate need transcript lines; leaving them never does.
  final bool lensesEnabled;

  final bool compact;

  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tt = Theme.of(context).textTheme;
    final keycaps = !compact && echoModeShortcutVisible();

    void select(PlayerLens next) {
      if (next == lens) return;
      Haptics.selection(context);
      unawaited(ref.read(playerInteractionsProvider).selectLens(next));
    }

    Widget option({
      required PlayerLens value,
      required String label,
      required IconData icon,
      required Color selectedFg,
      String? keycap,
      String? tooltip,
    }) {
      final selected = lens == value;
      final enabled = value == PlayerLens.listen || lensesEnabled || selected;
      final fg = selected ? selectedFg : (enabled ? t.ink2 : t.ink3);
      const radius = 12.0;
      return Tooltip(
        message: tooltip ?? label,
        child: EnjoyPressable(
          key: ValueKey('player-lens-${value.name}'),
          onTap: enabled ? () => select(value) : null,
          borderRadius: BorderRadius.circular(radius),
          pressedScale: 0.97,
          selected: selected,
          semanticsLabel: label,
          child: AnimatedContainer(
            duration: t.motionFast,
            curve: Curves.easeOutCubic,
            height: 40,
            constraints: BoxConstraints(minWidth: dense ? 0 : 104),
            padding: EdgeInsets.symmetric(horizontal: dense ? 4 : 14),
            decoration: ShapeDecoration(
              color: selected ? t.raised : Colors.transparent,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(radius),
              ),
              shadows: selected ? t.shadowLift : const [],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: fg),
                SizedBox(width: dense ? 4 : 8),
                Text(
                  label,
                  style: tt.labelMedium?.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
                if (keycap != null && keycaps) ...[
                  const SizedBox(width: 8),
                  EnjoyKeycap(label: keycap),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('player-lens-switch'),
      padding: const EdgeInsets.all(3),
      decoration: ShapeDecoration(
        color: t.sunk,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(compact ? 15 : 15),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(
            value: PlayerLens.listen,
            label: l10n.playerListenModeTitle,
            icon: EnjoyIcons.headphones,
            selectedFg: t.originalInk,
          ),
          const SizedBox(width: 2),
          OnboardingTarget(
            tipId: OnboardingTipId.playerEcho,
            onTargetAction: lens == PlayerLens.echo || lensesEnabled
                ? () => select(
                    lens == PlayerLens.echo
                        ? PlayerLens.listen
                        : PlayerLens.echo,
                  )
                : null,
            child: option(
              value: PlayerLens.echo,
              label: l10n.playerEchoShort,
              icon: EnjoyIcons.mic,
              selectedFg: t.youInk,
              keycap: 'E',
              tooltip: l10n.hotkeysDescToggleEchoMode,
            ),
          ),
          const SizedBox(width: 2),
          option(
            value: PlayerLens.dictate,
            label: l10n.playerDictateShort,
            icon: EnjoyIcons.pencil,
            selectedFg: t.youInk,
            keycap: 'H',
            tooltip: l10n.hotkeysDescToggleBlurPractice,
          ),
        ],
      ),
    );
  }
}

class _SubtitlesAction extends ConsumerStatefulWidget {
  const _SubtitlesAction({required this.mediaId, required this.showLabel});

  final String mediaId;
  final bool showLabel;

  @override
  ConsumerState<_SubtitlesAction> createState() => _SubtitlesActionState();
}

class _SubtitlesActionState extends ConsumerState<_SubtitlesAction> {
  bool _open = false;

  Future<void> _toggle() async {
    setState(() => _open = true);
    try {
      await showSubtitleTrackPicker(context, ref, widget.mediaId);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PlayerTopBarChip(
      key: const ValueKey('player-top-bar-subtitles'),
      icon: EnjoyIcons.subtitles,
      label: l10n.subtitles,
      tooltip: l10n.subtitlesPanelTitle,
      showLabel: widget.showLabel,
      open: _open,
      onTap: _open ? null : () => unawaited(_toggle()),
    );
  }
}

class _ShareAction extends StatelessWidget {
  const _ShareAction({
    required this.mediaId,
    required this.echoActive,
    this.labeled = false,
  });

  final String mediaId;
  final bool echoActive;
  final bool labeled;

  @override
  Widget build(BuildContext context) {
    if (!echoActive) return const SizedBox.shrink();
    final t = EnjoyThemeTokens.of(context);
    return IconTheme(
      data: IconThemeData(size: 18, color: t.ink2),
      child: SharePracticePosterButton(mediaId: mediaId, labeled: labeled),
    );
  }
}

/// Phone top bar (the `Phone` board): row 1 = chevron · Listen / Echo ·
/// Share · CC; row 2 = title with the `Line n of m` caption.
class _PhoneTopBar extends ConsumerWidget {
  const _PhoneTopBar({
    required this.mediaId,
    required this.chrome,
    required this.echoActive,
    required this.echoEnabled,
  });

  final String mediaId;
  final PlaybackChrome? chrome;
  final bool echoActive;
  final bool echoEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final l10n = AppLocalizations.of(context)!;
    final lens = ref.watch(playerLensProvider);

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: l10n.hotkeysDescToggleExpand,
              icon: const Icon(EnjoyIcons.chevronDown, size: 20),
              color: t.ink2,
              onPressed: () => unawaited(collapseExpandedPlayer(ref, context)),
            ),
            Expanded(
              child: Center(
                child: _ModeSegmented(
                  lens: lens,
                  lensesEnabled: echoEnabled,
                  compact: true,
                  dense: true,
                ),
              ),
            ),
            _ShareAction(mediaId: mediaId, echoActive: echoActive),
            _SubtitlesAction(mediaId: mediaId, showLabel: false),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 10, right: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  chrome?.mediaTitle ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelLarge?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: t.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
