import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/platform/mobile_platform.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/echo_mode_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/transcript/application/echo_region_bounds.dart';
import 'package:enjoy_player/features/transcript/application/transcript_playback_highlight_provider.dart';

const double kTranscriptScrollAlignment = 0.42;
const double kTranscriptScrollEstimateFactor = 0.85;
const double kTranscriptComfortStart = 0.30;
const double kTranscriptComfortEnd = 0.70;

/// Where the echo region's top lands in the viewport: flush under the rail
/// header on desktop, a little lower on touch devices.
const double kTranscriptEchoAlignment = 0.0;
const double kTranscriptEchoAlignmentMobile = 0.18;

bool transcriptTargetInComfortBand({
  required double viewportOffset,
  required double viewportExtent,
  required double targetStart,
  required double targetEnd,
}) {
  if (viewportExtent <= 0 || targetEnd < targetStart) return false;
  final start = viewportOffset + viewportExtent * kTranscriptComfortStart;
  final end = viewportOffset + viewportExtent * kTranscriptComfortEnd;
  if (targetEnd - targetStart > end - start) {
    final center = (targetStart + targetEnd) / 2;
    return center >= start && center <= end;
  }
  return targetStart >= start && targetEnd <= end;
}

final class TranscriptAutoScrollController {
  TranscriptAutoScrollController({
    required this.isMounted,
    required this.ref,
    required this.context,
    required this.mediaId,
    required this.lineCount,
    this.listContext,
  });

  final bool Function() isMounted;
  final WidgetRef Function() ref;

  /// The scrolling list's own context, used to measure the rows that are
  /// currently built. Optional so tests can drive the controller headless.
  final BuildContext? Function()? listContext;
  final BuildContext Function() context;
  final String Function() mediaId;
  final int Function() lineCount;

  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> followSuspended = ValueNotifier(false);
  int _lastScrolledIndex = -1;
  int _lastEchoScrollStart = -999;
  int _lastEchoScrollEnd = -999;
  int _scrollGeneration = 0;
  GlobalKey? _echoRegionScrollKey;
  (int start, int end)? _echoRegionScrollKeyBounds;
  GlobalKey? _activeLineScrollKey;
  int _activeLineScrollKeyIndex = -1;

  ScrollController get scrollController => _scrollController;

  bool get _positionReady {
    if (!_scrollController.hasClients) return false;
    final pos = _scrollController.position;
    return pos.hasContentDimensions && pos.hasViewportDimension;
  }

  void dispose() {
    _scrollGeneration++;
    followSuspended.dispose();
    _scrollController.dispose();
  }

  void resetForMediaChange() {
    resumeAutoFollow();
    _scrollGeneration++;
    _echoRegionScrollKey = null;
    _echoRegionScrollKeyBounds = null;
    _activeLineScrollKey = null;
    _activeLineScrollKeyIndex = -1;
  }

  void resumeAutoFollow() {
    followSuspended.value = false;
    _lastScrolledIndex = -1;
    _lastEchoScrollStart = -999;
    _lastEchoScrollEnd = -999;
  }

  void resyncToActiveCue({int remainingAttempts = 8}) {
    if (!_positionReady) {
      if (remainingAttempts <= 0) return;
      final generation = ++_scrollGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!isMounted() || generation != _scrollGeneration) return;
        resyncToActiveCue(remainingAttempts: remainingAttempts - 1);
      });
      return;
    }
    resumeAutoFollow();
    scheduleScrollIntoView(force: true, ignorePlaying: true);
  }

  /// Puts the echo region's top at the viewport's top, re-measuring on every
  /// frame it needs.
  ///
  /// The Dictate lens swaps the loop's cue rows for the dictation band, so the
  /// region — and everything above it — changes height in a frame the lens
  /// switch never scrolls for. An offset captured before that layout lands is
  /// stale, and keeping the previous scroll position leaves the exercise frame
  /// wherever the user had scrolled to. Each step therefore re-reads the
  /// region's real position after layout and jumps to it, repeating while the
  /// measurement still moves.
  void anchorEchoRegionTop({int settleFrames = 8}) {
    if (!isMounted()) return;
    final generation = ++_scrollGeneration;
    followSuspended.value = false;
    _anchorEchoRegionFrame(generation: generation, remaining: settleFrames);
  }

  void _anchorEchoRegionFrame({
    required int generation,
    required int remaining,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted() || generation != _scrollGeneration) return;
      final echo =
          activeEchoForTranscript(ref().read(echoModeProvider), lineCount()) ??
          EchoState.inactive;
      if (!echo.active) return;
      if (!_positionReady) {
        if (remaining > 0) {
          _anchorEchoRegionFrame(
            generation: generation,
            remaining: remaining - 1,
          );
        }
        return;
      }
      final target = scrollKeyForEcho(echo).currentContext;
      final renderObject = target?.findRenderObject();
      final viewport = renderObject == null
          ? null
          : RenderAbstractViewport.maybeOf(renderObject);
      final desired = renderObject is RenderBox && viewport != null
          ? _offsetToPutAtViewportTop(
              target: renderObject,
              viewport: viewport,
              alignment: isMobilePlatform
                  ? kTranscriptEchoAlignmentMobile
                  : kTranscriptEchoAlignment,
            )
          : _estimatedOffsetForItem(echo.startLineIndex);
      if (desired == null) return;
      if (!_jumpToOffset(desired)) return;
      if (remaining <= 0) return;
      _anchorEchoRegionFrame(generation: generation, remaining: remaining - 1);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Scroll offset that puts [target] at [alignment] of [viewport]'s height.
  ///
  /// Measured from the two boxes' real painted positions rather than
  /// [RenderAbstractViewport.getOffsetToReveal], whose sliver offset is the
  /// value cached at the last layout — stale for exactly one frame after the
  /// lens switch resizes the rows above the loop.
  double? _offsetToPutAtViewportTop({
    required RenderBox target,
    required RenderAbstractViewport viewport,
    required double alignment,
  }) {
    if (!_positionReady) return null;
    final position = _scrollController.position;
    final targetTopInViewport = target
        .localToGlobal(Offset.zero, ancestor: viewport)
        .dy;
    if (!targetTopInViewport.isFinite) return null;
    final desired =
        position.pixels +
        targetTopInViewport -
        position.viewportDimension * alignment;
    return desired.clamp(0.0, position.maxScrollExtent);
  }

  bool _jumpToOffset(double offset) {
    if (!_positionReady || !offset.isFinite) return false;
    final position = _scrollController.position;
    final clamped = offset.clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - clamped).abs() <= 0.5) return false;
    _scrollController.jumpTo(clamped);
    return true;
  }

  /// Best offset for [itemIndex] while that row is not built yet: measured
  /// from the rows that are, so a deep list does not fall back to a ratio
  /// estimate that ignores the real row heights.
  double? _estimatedOffsetForItem(int itemIndex) {
    if (!_positionReady || itemIndex < 0) return null;
    final position = _scrollController.position;
    final window = _builtItemWindow();
    if (window != null) {
      final span = window.last.index - window.first.index;
      if (span > 0) {
        final perItem = (window.last.offset - window.first.offset) / span;
        if (perItem.isFinite && perItem > 0) {
          return (window.first.offset +
                  (itemIndex - window.first.index) * perItem)
              .clamp(0.0, position.maxScrollExtent);
        }
      }
    }
    final count = lineCount() <= 0 ? 1 : lineCount();
    return (itemIndex / count * position.maxScrollExtent).clamp(
      0.0,
      position.maxScrollExtent,
    );
  }

  ({({int index, double offset}) first, ({int index, double offset}) last})?
  _builtItemWindow() {
    final adaptor = _sliverAdaptor();
    if (adaptor == null) return null;
    final first = _builtItem(adaptor, adaptor.firstChild);
    final last = _builtItem(adaptor, adaptor.lastChild);
    if (first == null || last == null) return null;
    return (first: first, last: last);
  }

  ({int index, double offset})? _builtItem(
    RenderSliverMultiBoxAdaptor adaptor,
    RenderBox? child,
  ) {
    if (child == null) return null;
    final index = adaptor.indexOf(child);
    final parentData = child.parentData;
    if (index < 0 || parentData is! SliverMultiBoxAdaptorParentData) {
      return null;
    }
    final offset = parentData.layoutOffset;
    if (offset == null || !offset.isFinite) return null;
    return (index: index, offset: offset);
  }

  RenderSliverMultiBoxAdaptor? _sliverAdaptor() {
    final root = listContext?.call()?.findRenderObject();
    return root == null ? null : _findAdaptor(root);
  }

  RenderSliverMultiBoxAdaptor? _findAdaptor(RenderObject node) {
    if (node is RenderSliverMultiBoxAdaptor) return node;
    RenderSliverMultiBoxAdaptor? found;
    node.visitChildren((child) {
      found ??= _findAdaptor(child);
    });
    return found;
  }

  GlobalKey scrollKeyForEcho(EchoState echo) {
    final bounds = (echo.startLineIndex, echo.endLineIndex);
    if (_echoRegionScrollKeyBounds != bounds) {
      _echoRegionScrollKeyBounds = bounds;
      _echoRegionScrollKey = GlobalKey();
    }
    return _echoRegionScrollKey!;
  }

  GlobalKey scrollKeyForActiveLine(int lineIndex) {
    if (_activeLineScrollKeyIndex != lineIndex) {
      _activeLineScrollKeyIndex = lineIndex;
      _activeLineScrollKey = GlobalKey();
    }
    return _activeLineScrollKey!;
  }

  bool handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle ||
        notification is ScrollStartNotification &&
            notification.dragDetails != null) {
      _scrollGeneration++;
      followSuspended.value = true;
    }
    return false;
  }

  void scheduleScrollIntoView({
    bool force = false,
    bool ignorePlaying = false,
  }) {
    if (followSuspended.value) return;
    if (!ignorePlaying && !ref().read(playerIsPlayingProvider)) return;
    final echo =
        activeEchoForTranscript(ref().read(echoModeProvider), lineCount()) ??
        EchoState.inactive;
    final active = ref()
        .read(transcriptPlaybackHighlightProvider(mediaId()))
        .cueIndex;
    if (echo.active) {
      if (!force &&
          echo.startLineIndex == _lastEchoScrollStart &&
          echo.endLineIndex == _lastEchoScrollEnd) {
        return;
      }
      _lastEchoScrollStart = echo.startLineIndex;
      _lastEchoScrollEnd = echo.endLineIndex;
    } else {
      if (active < 0) return;
      if (!force && active == _lastScrolledIndex) return;
      _lastScrolledIndex = active;
    }
    final generation = ++_scrollGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted() || generation != _scrollGeneration) return;
      _performTranscriptScroll(generation: generation, force: force);
    });
  }

  bool _inComfortBand(BuildContext target) {
    if (!_positionReady) return false;
    final ro = target.findRenderObject();
    if (ro == null || !ro.attached) return false;
    final viewport = RenderAbstractViewport.maybeOf(ro);
    if (viewport == null) return false;
    final position = _scrollController.position;
    return transcriptTargetInComfortBand(
      viewportOffset: position.pixels,
      viewportExtent: position.viewportDimension,
      targetStart: viewport.getOffsetToReveal(ro, 0).offset,
      targetEnd:
          viewport.getOffsetToReveal(ro, 1).offset + position.viewportDimension,
    );
  }

  void _jumpToLineIndexEstimate(int lineIndex, {required double alignment}) {
    if (lineIndex < 0 || lineCount() <= 0 || !_positionReady) return;
    final pos = _scrollController.position;
    final estimated = lineIndex / lineCount() * pos.maxScrollExtent;
    final adjustment =
        alignment * pos.viewportDimension * kTranscriptScrollEstimateFactor;
    _scrollController.jumpTo(
      (estimated - adjustment).clamp(0.0, pos.maxScrollExtent),
    );
  }

  void _ensureVisible(
    BuildContext target, {
    required double alignment,
    required Duration duration,
    required int generation,
    required bool force,
  }) {
    if (!isMounted() ||
        generation != _scrollGeneration ||
        followSuspended.value) {
      return;
    }
    if (!force && _inComfortBand(target)) return;
    unawaited(
      Scrollable.ensureVisible(
        target,
        alignment: alignment,
        duration: duration,
        curve: Curves.easeOutCubic,
      ).catchError((Object _) {}),
    );
  }

  void _ensureTargetVisible(
    GlobalKey key, {
    required int estimateLineIndex,
    required double alignment,
    required Duration duration,
    required int generation,
    required bool force,
  }) {
    final target = key.currentContext;
    if (target != null) {
      _ensureVisible(
        target,
        alignment: alignment,
        duration: duration,
        generation: generation,
        force: force,
      );
      return;
    }
    _jumpToLineIndexEstimate(estimateLineIndex, alignment: alignment);
    void settle(int remaining) {
      if (!isMounted() ||
          generation != _scrollGeneration ||
          followSuspended.value) {
        return;
      }
      final built = key.currentContext;
      if (built != null) {
        _ensureVisible(
          built,
          alignment: alignment,
          duration: Duration.zero,
          generation: generation,
          force: true,
        );
        return;
      }
      if (remaining <= 0) return;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => settle(remaining - 1),
      );
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => settle(8));
  }

  void _performTranscriptScroll({
    required int generation,
    required bool force,
  }) {
    if (!isMounted() ||
        generation != _scrollGeneration ||
        followSuspended.value) {
      return;
    }
    final echo =
        activeEchoForTranscript(ref().read(echoModeProvider), lineCount()) ??
        EchoState.inactive;
    final duration = MediaQuery.disableAnimationsOf(context())
        ? Duration.zero
        : EnjoyThemeTokens.of(context()).motionStandard;
    if (echo.active) {
      _ensureTargetVisible(
        scrollKeyForEcho(echo),
        estimateLineIndex: echo.startLineIndex,
        alignment: isMobilePlatform
            ? kTranscriptEchoAlignmentMobile
            : kTranscriptEchoAlignment,
        duration: duration,
        generation: generation,
        force: force,
      );
      return;
    }
    final active = ref()
        .read(transcriptPlaybackHighlightProvider(mediaId()))
        .cueIndex;
    if (active < 0) return;
    _ensureTargetVisible(
      scrollKeyForActiveLine(active),
      estimateLineIndex: active,
      alignment: kTranscriptScrollAlignment,
      duration: duration,
      generation: generation,
      force: force,
    );
  }
}
