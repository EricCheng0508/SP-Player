/// Video surface + transcript side panel (desktop-friendly split).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'package:enjoy_player/core/interaction/haptics.dart';
import 'package:enjoy_player/core/interaction/mouse_tracker_safe.dart';
import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/window/desktop_window.dart' show isDesktop;
import 'package:enjoy_player/core/transcript/transcript_lens_metrics.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_engine.dart';
import 'package:enjoy_player/features/player/application/engines/media_kit/media_kit_player_engine.dart';
import 'package:enjoy_player/features/player/application/player_engine_capabilities_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_pip_card.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_dock.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_window_chrome.dart';
import 'package:enjoy_player/features/player/application/player_surface_registry.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_surface_target.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_caption_frame.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_caption_overlay.dart';
import 'package:enjoy_player/features/player/presentation/player_page_split.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_line_info_chip.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_paused_gate.dart';
import 'package:enjoy_player/features/player/presentation/widgets/youtube_login_video_frame_button.dart';
import 'package:enjoy_player/features/player/presentation/widgets/youtube_open_in_browser_button.dart';
import 'package:enjoy_player/features/player/presentation/widgets/youtube_video_poster.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class VideoPlayerLayout extends ConsumerStatefulWidget {
  const VideoPlayerLayout({
    required this.engine,
    required this.transcript,
    super.key,
    this.initialTranscriptSplitWidthPx,
    this.onTranscriptSplitWidthCommitted,
    this.header,
    this.transport,
    this.pipTransport,
    this.rail,
  });

  final PlayerEngine engine;
  final Widget transcript;

  /// Restored persisted split width; `null` uses default fraction.
  final double? initialTranscriptSplitWidthPx;

  /// Called once when the user finishes dragging the resize handle.
  final ValueChanged<double>? onTranscriptSplitWidthCommitted;

  /// Left column title bar. Two-column desktop only: in the stacked and
  /// fullscreen layouts the page chrome still owns it.
  final Widget? header;

  /// Left column transport dock. Two-column desktop only 鈥?this is what keeps
  /// the dock under the video instead of stretching beneath the rail.
  final Widget? transport;
  final Widget? pipTransport;

  /// Right column: the subtitle rail with its own header and footer.
  final Widget? rail;

  @override
  ConsumerState<VideoPlayerLayout> createState() => _VideoPlayerLayoutState();
}

/// Transcript may use at most this fraction of total width (video keeps >=50%).
const double kMaxTranscriptFraction = 0.5;

/// Transcript column width (px) for a [totalWidth]-px layout row, honoring a
/// persisted [widthPx] (`null` uses the default share). Shared with the
/// local-video loading body so the open-in-flight frame matches the chrome
/// geometry exactly 鈥?the loading 鈫?chrome hand-off must not reflow.
double transcriptColumnWidthFor(
  BuildContext context,
  double totalWidth,
  double? widthPx,
) {
  final t = EnjoyThemeTokens.of(context);
  final maxW = math.max(
    0.0,
    math.min(
      totalWidth * kMaxTranscriptFraction,
      totalWidth -
          kPlayerSplitterHitWidth -
          (isDesktop ? kMinDesktopVideoColumnWidth : 0),
    ),
  );
  final minW = math.min(t.videoColumnMin, maxW);
  final defaultW = (totalWidth * t.videoColumnShare).clamp(
    t.videoColumnMin,
    t.videoColumnMax,
  );
  final raw = widthPx ?? defaultW;
  return raw.clamp(minW, maxW);
}

class _VideoPlayerLayoutState extends ConsumerState<VideoPlayerLayout> {
  bool _windowMatched = false;

  void _matchWindowToVideo({
    required double stageWidth,
    required double stageHeight,
    required double? aspect,
    required double transportHeight,
  }) {
    if (!isDesktop ||
        _windowMatched ||
        aspect == null ||
        !aspect.isFinite ||
        aspect <= 0 ||
        transportHeight <= 0 ||
        stageWidth <= 0 ||
        stageHeight <= 0)
      return;
    final delta = stageWidth / aspect - (stageHeight - transportHeight);
    _windowMatched = true;
    if (!delta.isFinite || delta.abs() < 24) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || ref.read(windowFullscreenProvider)) return;
      try {
        if (await windowManager.isMaximized()) return;
        final bounds = await windowManager.getBounds();
        final displays = await screenRetriever.getAllDisplays();
        if (!mounted || ref.read(windowFullscreenProvider)) return;
        for (final display in displays) {
          final position = display.visiblePosition;
          final size = display.visibleSize;
          if (position == null || size == null || size.height < 480) continue;
          final workArea = position & size;
          if (!workArea.contains(bounds.center)) continue;
          final height = (bounds.height + delta).clamp(480.0, workArea.height);
          if ((height - bounds.height).abs() < 24) return;
          final top = bounds.top.clamp(workArea.top, workArea.bottom - height);
          await windowManager.setBounds(
            Rect.fromLTWH(bounds.left, top, bounds.width, height),
          );
          return;
        }
      } on Object catch (error) {
        logNamed('player.video').warning('window fit failed', error);
      }
    });
  }

  /// User-chosen transcript width in pixels; `null` = use default fraction.
  late final ValueNotifier<double?> _transcriptWidthNotifier = ValueNotifier(
    widget.initialTranscriptSplitWidthPx,
  );

  /// Hover on splitter (desktop) for a faint affordance 鈥?no hard divider line.
  final ValueNotifier<bool> _splitterHovered = ValueNotifier(false);

  @override
  void didUpdateWidget(covariant VideoPlayerLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTranscriptSplitWidthPx !=
            oldWidget.initialTranscriptSplitWidthPx &&
        widget.initialTranscriptSplitWidthPx != null &&
        _transcriptWidthNotifier.value == null) {
      _transcriptWidthNotifier.value = widget.initialTranscriptSplitWidthPx;
    }
  }

  @override
  void dispose() {
    _transcriptWidthNotifier.dispose();
    _splitterHovered.dispose();
    super.dispose();
  }

  double _transcriptWidthForTotal(double totalWidth, double? widthPx) {
    return transcriptColumnWidthFor(context, totalWidth, widthPx);
  }

  void _applyDragDelta(double totalWidth, double deltaDx) {
    final current = _transcriptWidthForTotal(
      totalWidth,
      _transcriptWidthNotifier.value,
    );
    _transcriptWidthNotifier.value = _transcriptWidthForTotal(
      totalWidth,
      current - deltaDx,
    );
  }

  Widget _splitter(double total) => ValueListenableBuilder<bool>(
    valueListenable: _splitterHovered,
    builder: (context, hovered, _) => _ResizeSplitter(
      hitWidth: kPlayerSplitterHitWidth,
      hovered: hovered,
      onHover: (v) => setValueNotifierOutsideMouseTracker(_splitterHovered, v),
      semanticLabel: AppLocalizations.of(context)!.playerPanelResizeHandle,
      onDragDelta: (dx) => _applyDragDelta(total, dx),
      onDragEnd: () => widget.onTranscriptSplitWidthCommitted?.call(
        _transcriptWidthForTotal(total, _transcriptWidthNotifier.value),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final transportInset = MediaQuery.paddingOf(context).bottom;
    // OS window fullscreen = true video fullscreen: the stage takes the whole
    // surface; transcript panel and aspect-ratio letterboxing are dropped.
    final fullscreen = ref.watch(windowFullscreenProvider);
    final rawAspect = ref.watch(playerVideoAspectProvider).valueOrNull;
    final videoAspect = rawAspect ?? (16 / 9);
    final measuredTransportHeight = ref.watch(playerTransportHeightProvider);
    final fitVideoHeight =
        isDesktop && !ref.watch(playerEnginePlaysYoutubeProvider);
    final engine = widget.engine;
    final pip =
        widget.pipTransport != null && ref.watch(playerPipShownProvider);
    final layout = LayoutBuilder(
      builder: (context, constraints) {
        final useSideBySide = constraints.maxWidth > constraints.maxHeight;
        final twoColumn =
            widget.rail != null &&
            playerUsesInlineTransport(
              fullscreen: fullscreen,
              mediaType: 'video',
            );

        if (fullscreen) {
          return SizedBox.expand(
            child: _VideoColumn(
              engine: widget.engine,
              bottomInset: transportInset,
              fitStageToVideo: false,
            ),
          );
        }

        if (twoColumn) {
          final total = constraints.maxWidth;
          return ValueListenableBuilder<double?>(
            valueListenable: _transcriptWidthNotifier,
            builder: (context, widthPx, _) {
              final tw = _transcriptWidthForTotal(total, widthPx);
              final vw = math.max(0.0, total - tw - kPlayerSplitterHitWidth);

              _matchWindowToVideo(
                stageWidth: vw,
                stageHeight: constraints.maxHeight - kPlayerPageHeaderHeight,
                aspect: fitVideoHeight ? rawAspect : null,
                transportHeight: playerDockHeightFor(context),
              );

              return _TwoColumnBody(
                videoWidth: vw,
                header: widget.header,
                transport: pip ? widget.pipTransport : widget.transport,
                showVideo: !pip,
                rail: widget.rail,
                engine: widget.engine,
                splitter: _splitter(total),
                fitVideoHeight: fitVideoHeight,
              );
            },
          );
        }

        if (useSideBySide) {
          final total = constraints.maxWidth;
          return ValueListenableBuilder<double?>(
            valueListenable: _transcriptWidthNotifier,
            builder: (context, widthPx, child) {
              final tw = _transcriptWidthForTotal(total, widthPx);
              final vw = math.max(0.0, total - tw - kPlayerSplitterHitWidth);

              _matchWindowToVideo(
                stageWidth: vw,
                stageHeight: constraints.maxHeight,
                aspect: fitVideoHeight ? rawAspect : null,
                transportHeight: measuredTransportHeight,
              );

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: vw,
                    child: SafeArea(
                      top: true,
                      bottom: false,
                      left: false,
                      right: false,
                      child: _VideoColumn(
                        engine: widget.engine,
                        bottomInset: transportInset,
                        fitVideoHeight: fitVideoHeight,
                      ),
                    ),
                  ),
                  _splitter(total),
                  SizedBox(
                    width: tw,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: EnjoyThemeTokens.of(context).ground,
                        border: Border(
                          left: BorderSide(
                            color: EnjoyThemeTokens.of(context).line,
                            width: 1,
                          ),
                        ),
                      ),
                      child: child,
                    ),
                  ),
                ],
              );
            },
            child: TranscriptVideoColumnScope(child: widget.transcript),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SafeArea(
              top: true,
              bottom: false,
              left: false,
              right: false,
              child: AspectRatio(
                aspectRatio: math.max(
                  videoAspect,
                  constraints.maxWidth / (constraints.maxHeight * 0.65),
                ),
                child: _VideoColumn(
                  engine: widget.engine,
                  fitStageToVideo: false,
                ),
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: EnjoyThemeTokens.of(context).ground,
                child: widget.transcript,
              ),
            ),
          ],
        );
      },
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        layout,
        if (engine is MediaKitPlayerEngine && isDesktop)
          PlayerPipOverlay(engine: engine),
      ],
    );
  }
}

/// Wraps the video stage with persistent back + paused title overlay.
/// Wraps the video stage with persistent back + paused title overlay.
///
/// With [fitStageToVideo] the native surface itself is constrained to the
/// loaded video's ratio, so the letterbox bars that a stretched surface
/// produces never appear: leftover height becomes page background around the
/// stage instead of black bands inside it.
class _VideoColumn extends ConsumerWidget {
  const _VideoColumn({
    required this.engine,
    this.bottomInset = 0,
    this.fitStageToVideo = true,
    this.fitVideoHeight = false,
  });

  final PlayerEngine engine;

  /// Height of the floating transport capsule strip the surface must clear.
  final double bottomInset;

  /// Constrains the surface to the video ratio; off for OS fullscreen, which
  /// owns the whole window and letterboxes inside black by design.
  final bool fitStageToVideo;
  final bool fitVideoHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final aspect = ref.watch(playerVideoAspectProvider).valueOrNull ?? (16 / 9);
    final stage = _VideoStageWithChrome(
      engine: engine,
      fitVideoHeight: fitVideoHeight,
    );
    return ColoredBox(
      color: fitStageToVideo && !fitVideoHeight ? t.ground : Colors.black,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: fitStageToVideo && !fitVideoHeight
            ? Center(
                child: AspectRatio(aspectRatio: aspect, child: stage),
              )
            : stage,
      ),
    );
  }
}

/// Title + scrim, shown only while paused or buffering.
class _VideoPausedTitleOverlay extends ConsumerWidget {
  const _VideoPausedTitleOverlay();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPlaying = ref.watch(playerIsPlayingProvider);
    final isBuffering = ref.watch(playerIsBufferingProvider);
    final chrome = ref.watch(playerControllerProvider.select(playbackChromeOf));
    final isVisible = !isPlaying || isBuffering;
    final title = chrome?.mediaTitle ?? '';
    final t = EnjoyThemeTokens.of(context);

    return Align(
      alignment: Alignment.topCenter,
      child: IgnorePointer(
        ignoring: !isVisible,
        child: AnimatedOpacity(
          opacity: isVisible ? 1.0 : 0.0,
          duration: t.motionMedium,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.55),
                  Colors.black.withValues(alpha: 0.0),
                ],
              ),
            ),
            child: SizedBox(
              height: kToolbarHeight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(54, 0, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VideoStageWithChrome extends ConsumerStatefulWidget {
  const _VideoStageWithChrome({
    required this.engine,
    required this.fitVideoHeight,
  });

  final PlayerEngine engine;
  final bool fitVideoHeight;

  @override
  ConsumerState<_VideoStageWithChrome> createState() =>
      _VideoStageWithChromeState();
}

class _VideoStageWithChromeState extends ConsumerState<_VideoStageWithChrome> {
  /// Identity-stable overlay chrome (issue #663).
  ///
  /// [PlayerSurfaceTarget] compares builders by identity, so a fresh closure
  /// per build defeated the registry's delta gate: every ancestor rebuild 鈥?
  /// each splitter-drag pointer move included 鈥?re-wrote the attachment and
  /// re-created the chrome inside the host. The closure only captures this
  /// State's `ref`, so it is allocated once per engine.
  PlayerSurfaceOverlayBuilder? _overlayBuilder;

  /// Single-tap (play/pause) is deferred briefly so a double-tap can claim
  /// it 鈥?double-tap toggles video fullscreen instead.
  Timer? _stageTapDebounce;

  void _handleStageTap() {
    _stageTapDebounce?.cancel();
    _stageTapDebounce = Timer(const Duration(milliseconds: 260), () {
      if (!mounted) return;
      ref.read(playerControllerProvider.notifier).togglePlay();
    });
  }

  void _handleStageDoubleTap() {
    _stageTapDebounce?.cancel();
    if (!isDesktop) return;
    unawaited(ref.read(windowFullscreenProvider.notifier).toggle());
  }

  void _rebuildOverlayBuilder() {
    final isYoutube = ref.read(playerEnginePlaysYoutubeProvider);
    final fitVideoHeight = widget.fitVideoHeight;
    _overlayBuilder = (ctx) => MouseRegion(
      opaque: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!isYoutube)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: Haptics.wrapTap(ctx, _handleStageTap),
                onDoubleTap: Haptics.wrapTap(ctx, _handleStageDoubleTap),
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
          if (!fitVideoHeight) const _VideoPausedTitleOverlay(),
          VideoCaptionFrame(
            fitVideoHeight: fitVideoHeight,
            child: const VideoCaptionOverlay(),
          ),
          if (isYoutube) ...[
            const Positioned(left: 12, bottom: 12, child: VideoLineInfoChip()),
            const Positioned(
              bottom: 12,
              right: 8,
              child: VideoPausedGate(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    YoutubeOpenInBrowserButton(),
                    SizedBox(width: 6),
                    YoutubeLoginVideoFrameButton(),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _rebuildOverlayBuilder();
  }

  @override
  void dispose() {
    _stageTapDebounce?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _VideoStageWithChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.engine, widget.engine) ||
        oldWidget.fitVideoHeight != widget.fitVideoHeight) {
      _rebuildOverlayBuilder();
    }
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final isYoutube = ref.watch(playerEnginePlaysYoutubeProvider);

    return PlayerSurfaceTarget(
      id: PlayerSurfaceIds.expandedPlayer,
      fitVideoHeight: widget.fitVideoHeight,
      overlayBuilder: _overlayBuilder,
      child: ColoredBox(
        color: Colors.black,
        child: !isYoutube
            ? const SizedBox.expand()
            : YoutubeVideoPoster(
                primaryUrl: engine.metadata?.posterUrl,
                visible: true,
              ),
      ),
    );
  }
}

class _ResizeSplitter extends StatelessWidget {
  const _ResizeSplitter({
    required this.hitWidth,
    required this.hovered,
    required this.onHover,
    required this.onDragDelta,
    required this.onDragEnd,
    required this.semanticLabel,
  });

  final double hitWidth;
  final bool hovered;
  final ValueChanged<bool> onHover;
  final ValueChanged<double> onDragDelta;
  final VoidCallback onDragEnd;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return MouseRegion(
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      cursor: SystemMouseCursors.resizeColumn,
      child: SizedBox(
        width: hitWidth,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (details) {
            onDragDelta(details.delta.dx);
          },
          onHorizontalDragEnd: (_) => onDragEnd(),
          child: Tooltip(
            message: semanticLabel,
            child: Center(
              child: AnimatedContainer(
                duration: t.motionFast,
                curve: Curves.easeOut,
                width: hovered ? 4 : 3,
                height: 88,
                decoration: BoxDecoration(
                  color: t.ink3.withValues(alpha: hovered ? 0.65 : 0.25),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TwoColumnBody extends StatelessWidget {
  const _TwoColumnBody({
    required this.videoWidth,
    required this.header,
    required this.transport,
    required this.rail,
    required this.engine,
    required this.splitter,
    required this.showVideo,
    required this.fitVideoHeight,
  });

  final double videoWidth;
  final Widget? header;
  final Widget? transport;
  final Widget? rail;
  final PlayerEngine engine;
  final Widget splitter;
  final bool showVideo;
  final bool fitVideoHeight;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        width: videoWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (header case final header?) header,
            Expanded(
              child: showVideo
                  ? _VideoColumn(engine: engine, fitVideoHeight: fitVideoHeight)
                  : const SizedBox.shrink(),
            ),
            if (transport case final transport?) transport,
          ],
        ),
      ),
      if (header != null && PlayerWindowChrome.of(context))
        SizedBox(
          width: kPlayerSplitterHitWidth,
          child: Stack(
            fit: StackFit.expand,
            children: [
              splitter,
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: kPlayerPageHeaderHeight,
                child: DragToMoveArea(
                  child: ColoredBox(color: Colors.transparent),
                ),
              ),
            ],
          ),
        )
      else
        splitter,
      Expanded(
        child: TranscriptVideoColumnScope(
          child: rail ?? const SizedBox.shrink(),
        ),
      ),
    ],
  );
}
