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
  });

  final bool Function() isMounted;
  final WidgetRef Function() ref;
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
        alignment: isMobilePlatform ? 0.18 : 0.0,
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
