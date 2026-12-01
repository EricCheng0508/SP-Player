import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/features/shadow_reading/application/shadow_reading_hotkey_bus.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/transcript/transcript_density.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/application/echo_mode_provider.dart';
import 'package:enjoy_player/features/player/application/player_lens_provider.dart';
import 'package:enjoy_player/features/player/domain/player_lens.dart';
import 'package:enjoy_player/features/player/application/player_seek_revision.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_button.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/features/transcript/application/auto_translate_display_providers.dart';
import 'package:enjoy_player/features/transcript/application/echo_region_bounds.dart';
import 'package:enjoy_player/features/transcript/application/transcript_blur_mode_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_line_alignment.dart';
import 'package:enjoy_player/features/transcript/application/transcript_line_recording_counts_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_playback_highlight_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_virtual_items.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_display_controls.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_auto_scroll_controller.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_line_item_builder.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// Off-screen pre-build window for the transcript list (px above + below the
/// viewport).
const double kTranscriptScrollCacheExtentPx = 1400;

/// Shrunk pre-build window while blur practice mode is on (issue #810 G):
/// every cached blurred cue is a GPU saveLayer, and cached blurred text is
/// unreadable until revealed anyway.
const double kTranscriptBlurPracticeCacheExtentPx = 200;

/// Size of the floating translation glyph and its distance from the list's
/// bottom-right corner.
const double kTranscriptFloatingToggleSize = 36;
const double kTranscriptFloatingToggleInset = 12;

/// Tail room the list keeps so the floating glyph never covers the last cue —
/// or the return-to-current pill above it.
const double kTranscriptFloatingToggleClearancePx =
    kTranscriptFloatingToggleSize + kTranscriptFloatingToggleInset * 2;

class TranscriptScrollableList extends ConsumerStatefulWidget {
  const TranscriptScrollableList({
    required this.mediaId,
    required this.lines,
    super.key,
  });

  final String mediaId;
  final List<TranscriptLine> lines;

  @override
  ConsumerState<TranscriptScrollableList> createState() =>
      _TranscriptScrollableListState();
}

class _TranscriptScrollableListState
    extends ConsumerState<TranscriptScrollableList> {
  late final TranscriptAutoScrollController _autoScroll =
      TranscriptAutoScrollController(
        isMounted: () => mounted,
        ref: () => ref,
        context: () => context,
        mediaId: () => widget.mediaId,
        lineCount: () => widget.lines.length,
        listContext: () => context,
      );

  List<TranscriptVirtualItem> _cachedVirtualItems = const [];
  List<TranscriptLine>? _cachedLinesRef;
  EchoState? _cachedEchoForItems;

  TranscriptSecondaryMatcher? _secondaryMatcher;
  List<TranscriptLine>? _cachedSecondaryRef;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final active = ref
          .read(transcriptPlaybackHighlightProvider(widget.mediaId))
          .cueIndex;
      if (active >= 0) _autoScroll.resyncToActiveCue();
    });
  }

  @override
  void dispose() {
    _autoScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TranscriptScrollableList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaId != widget.mediaId) {
      _autoScroll.resetForMediaChange();
      _cachedVirtualItems = const [];
      _cachedLinesRef = null;
      _cachedEchoForItems = null;
      _secondaryMatcher = null;
      _cachedSecondaryRef = null;
    }
  }

  List<TranscriptVirtualItem> _virtualItems(EchoState echo) {
    if (!identical(widget.lines, _cachedLinesRef) ||
        _cachedEchoForItems == null ||
        _cachedEchoForItems! != echo) {
      _cachedLinesRef = widget.lines;
      _cachedEchoForItems = echo;
      _cachedVirtualItems = buildTranscriptVirtualItems(widget.lines, echo);
    }
    return _cachedVirtualItems;
  }

  TranscriptSecondaryMatcher _matcherFor(List<TranscriptLine> secondary) {
    if (!identical(secondary, _cachedSecondaryRef) ||
        _secondaryMatcher == null) {
      _cachedSecondaryRef = secondary;
      _secondaryMatcher = TranscriptSecondaryMatcher.from(secondary);
    }
    return _secondaryMatcher!;
  }

  /// Re-anchors after a lens switch: the loop lenses own a frame whose height
  /// only exists after this frame's layout, so the list measures it then
  /// instead of trusting the pre-switch scroll offset.
  void _followLoopRegion() {
    _autoScroll.resumeAutoFollow();
    if (ref.read(playerLensProvider).loopMode) {
      _autoScroll.anchorEchoRegionTop();
      return;
    }
    _autoScroll.scheduleScrollIntoView(force: true, ignorePlaying: true);
  }

  @override
  Widget build(BuildContext context) {
    final echo =
        activeEchoForTranscript(
          ref.watch(echoModeProvider),
          widget.lines.length,
        ) ??
        EchoState.inactive;
    final recordingTake = ref.watch(
      shadowReadingHotkeyBusProvider.select((b) => b.isRecordingActive),
    );
    final hasActiveCue = ref.watch(
      transcriptPlaybackHighlightProvider(
        widget.mediaId,
      ).select((h) => h.cueIndex >= 0),
    );
    final density = transcriptDensityOf(context);
    final secondaryAsync = ref.watch(
      secondaryTranscriptLinesForMediaProvider(widget.mediaId),
    );
    final secondaryLines = secondaryAsync.value ?? <TranscriptLine>[];
    final secondaryMatcher = _matcherFor(secondaryLines);
    final autoTranslate =
        ref
            .watch(autoTranslateDisplayStateProvider(widget.mediaId))
            .valueOrNull ??
        (active: false, sourceLanguage: null, targetLanguage: null);
    final blurPractice = ref.watch(transcriptBlurModeProvider);
    final translationToggleVisible =
        ref.watch(playerLensProvider) == PlayerLens.listen;
    final items = _virtualItems(echo);
    final lineRecordingCounts = ref.watch(
      transcriptLineRecordingCountsProvider(widget.mediaId),
    );

    final scope = TranscriptListItemScope(
      ref: ref,
      scroll: _autoScroll,
      mediaId: widget.mediaId,
      lines: widget.lines,
      echo: echo,
      hasActiveCue: hasActiveCue,
      recordingTake: recordingTake,
      secondaryLines: secondaryLines,
      secondaryMatcher: secondaryMatcher,
      autoTranslateActive: autoTranslate.active,
      sourceLanguage: autoTranslate.sourceLanguage,
      targetLanguage: autoTranslate.targetLanguage,
      lineRecordingCounts: lineRecordingCounts,
      density: density,
    );

    ref.listen(
      transcriptPlaybackHighlightProvider(
        widget.mediaId,
      ).select((h) => h.cueIndex),
      (prev, next) {
        if (prev == next) return;
        final echoNow = ref.read(echoModeProvider);
        if (echoNow.active &&
            (next < echoNow.startLineIndex || next > echoNow.endLineIndex)) {
          return;
        }
        _autoScroll.scheduleScrollIntoView();
      },
    );
    ref.listen(playerSeekRevisionProvider, (previous, next) {
      if (previous == next) return;
      _autoScroll.resyncToActiveCue();
    });
    ref.listen(playerLensProvider, (prev, next) {
      if (prev == next) return;
      _followLoopRegion();
    });
    ref.listen(
      echoModeProvider.select(
        (e) => (e.active, e.startLineIndex, e.endLineIndex),
      ),
      (prev, next) {
        if (prev == next) return;
        _followLoopRegion();
      },
    );

    return Semantics(
      explicitChildNodes: true,
      label:
          AppLocalizations.of(context)?.transcriptAccessibilityTranscriptList ??
          'Transcript',
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _autoScroll.handleScrollNotification,
            child: ListView.builder(
              scrollCacheExtent: ScrollCacheExtent.pixels(
                blurPractice
                    ? kTranscriptBlurPracticeCacheExtentPx
                    : kTranscriptScrollCacheExtentPx,
              ),
              controller: _autoScroll.scrollController,
              padding: EdgeInsets.fromLTRB(
                density.listHorizontalPadding,
                density.listVerticalPadding,
                density.listHorizontalPadding,
                density.listVerticalPadding +
                    MediaQuery.paddingOf(context).bottom +
                    kTranscriptFloatingToggleClearancePx,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) =>
                  buildTranscriptListItem(context, scope, items[index]),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: _autoScroll.followSuspended,
            builder: (context, suspended, _) => suspended && hasActiveCue
                ? Positioned(
                    right: kTranscriptFloatingToggleInset + 4,
                    bottom:
                        kTranscriptFloatingToggleInset +
                        kTranscriptFloatingToggleSize +
                        8,
                    child: EnjoyButton.secondary(
                      icon: EnjoyIcons.arrowDown,
                      onPressed: _autoScroll.resyncToActiveCue,
                      child: Text(
                        AppLocalizations.of(context)!.transcriptReturnToCurrent,
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (translationToggleVisible)
            const Positioned(
              right: kTranscriptFloatingToggleInset,
              bottom: kTranscriptFloatingToggleInset,
              child: SubtitleTranslationToggle(),
            ),
        ],
      ),
    );
  }
}
