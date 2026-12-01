/// Video surface + transcript side panel (desktop-friendly split).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'package:enjoy_player/core/interaction/haptics.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/interaction/mouse_tracker_safe.dart';
import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/window/desktop_window.dart' show isDesktop;
import 'package:enjoy_player/core/transcript/transcript_lens_metrics.dart';
import 'package:enjoy_player/core/window/window_fullscreen_provider.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_engine.dart';
import 'package:enjoy_player/features/player/application/player_engine_constants.dart';
import 'package:enjoy_player/features/player/application/player_engine_capabilities_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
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

  /// Right column: the subtitle rail with its own header and footer.
  final Widget? rail;

  @override
  ConsumerState<VideoPlayerLayout> createState() => _VideoPlayerLayoutState();
}

/// Transcript may use at most this fraction of total width (video keeps >=50%).
const double kMaxTranscriptFraction = 0.5;

/// Bounds for the window height the video stage is fitted to. The floor is the
/// app's own minimum window height: an ideal height under it is clamped rather
/// than dropped, so the stage still lands as close to the video ratio as the
/// window allows instead of keeping its letterbox bars.
const double _kMinPlayerWindowHeight = 480;
const double _kMaxPlayerWindowHeight = 2400;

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
  final maxW = totalWidth * kMaxTranscriptFraction;
  final minW = math.min(t.videoColumnMin, maxW);
  final defaultW = (totalWidth * t.videoColumnShare).clamp(
    t.videoColumnMin,
    t.videoColumnMax,
  );
  final raw = widthPx ?? defaultW;
  return raw.clamp(minW, maxW);
}

class _VideoPlayerLayoutState extends ConsumerState<VideoPlayerLayout> {
  /// Ratio of the fixed native video texture ([kVideoControllerWidth] 脳
  /// [kVideoControllerHeight]); only videos near it letterbox-free in the stage.
  static const double _kVideoTextureAspect =
      kVideoControllerWidth / kVideoControllerHeight;

  /// Video ratio the window height was last matched to; prevents re-fitting on
  /// every rebuild and leaves a user's manual resize alone.
  double? _windowMatchedAspect;

  /// Grows the window once if the stage is too short for the video.
  void _matchWindowToVideo({
    required double stageWidth,
    required double stageHeight,
    required double? aspect,
    required double transportHeight,
  }) {
    if (!isDesktop) return;
    if (aspect == null || !aspect.isFinite || aspect <= 0) return;
    if (transportHeight <= 0) return;
    if ((aspect - _kVideoTextureAspect).abs() > 0.05) {
      _windowMatchedAspect = aspect;
      logNamed('player.video').info(
        'window fit skipped: aspect=${aspect.toStringAsFixed(3)} '
        'differs from the fixed texture ratio',
      );
      return;
    }
    if (_windowMatchedAspect == aspect) return;
    if (stageWidth <= 0 || stageHeight <= 0) return;
    final idealStageHeight = stageWidth / aspect;
    final visibleStageHeight = stageHeight - transportHeight;
    final delta = visibleStageHeight - idealStageHeight;
    if (delta > -48) {
      _windowMatchedAspect = aspect;
      return;
    }
    _windowMatchedAspect = aspect;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || ref.read(windowFullscreenProvider)) return;
      try {
        if (await windowManager.isMaximized()) {
          return;
        }
        final size = await windowManager.getSize();
        if (!mounted || ref.read(windowFullscreenProvider)) return;
        final wanted = size.height - delta;
        if (!wanted.isFinite) {
          return;
        }
        final targetHeight = wanted
            .clamp(_kMinPlayerWindowHeight, _kMaxPlayerWindowHeight)
            .toDouble();
        if (targetHeight <= size.height + 1) {
          logNamed('player.video').info(
            'window fit skipped: target ${targetHeight.toStringAsFixed(0)} '
            '<= current ${size.height.toStringAsFixed(0)}',
          );
          return;
        }
        await windowManager.setSize(Size(size.width, targetHeight));
        logNamed('player.video').info(
          'window fit: aspect=${aspect.toStringAsFixed(3)} '
          'vw=${stageWidth.toStringAsFixed(0)} '
          'stageH=${stageHeight.toStringAsFixed(0)} '
          'delta=${delta.toStringAsFixed(0)} '
          'h=${size.height.toStringAsFixed(0)}->${targetHeight.toStringAsFixed(0)}',
        );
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
    final maxW = totalWidth * kMaxTranscriptFraction;
    final minW = math.min(EnjoyThemeTokens.of(context).videoColumnMin, maxW);
    final current = _transcriptWidthForTotal(
      totalWidth,
      _transcriptWidthNotifier.value,
    );
    _transcriptWidthNotifier.value = (current - deltaDx).clamp(minW, maxW);
  }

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
    // Picture-in-picture: the stage shrinks into a floating card and the
    // subtitle rail keeps its column. The engine surface is a single shared
    // texture, so the card hosts the same target — nothing is remounted and
    // playback never restarts.
    final railVisible = ref.watch(playerRailVisibleProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final useSideBySide = constraints.maxWidth > constraints.maxHeight;
        final twoColumn =
            isDesktop &&
            useSideBySide &&
            railVisible &&
            widget.rail != null &&
            !fullscreen;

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
                stageHeight: constraints.maxHeight,
                aspect: rawAspect,
                transportHeight: measuredTransportHeight,
              );

              return _TwoColumnBody(
                videoWidth: vw,
                header: widget.header,
                transport: widget.transport,
                rail: widget.rail,
                engine: widget.engine,
                bottomInset: transportInset,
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
                aspect: rawAspect,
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
                  ValueListenableBuilder<bool>(
                    valueListenable: _splitterHovered,
                    builder: (context, splitterHovered, _) {
                      return _ResizeSplitter(
                        hitWidth: kPlayerSplitterHitWidth,
                        hovered: splitterHovered,
                        onHover: (v) => setValueNotifierOutsideMouseTracker(
                          _splitterHovered,
                          v,
                        ),
                        semanticLabel: AppLocalizations.of(
                          context,
                        )!.playerPanelResizeHandle,
                        onDragDelta: (dx) => _applyDragDelta(total, dx),
                        onDragEnd: () =>
                            widget.onTranscriptSplitWidthCommitted?.call(
                              _transcriptWidthForTotal(
                                total,
                                _transcriptWidthNotifier.value,
                              ),
                            ),
                      );
                    },
                  ),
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
                aspectRatio: videoAspect,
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
          const _VideoPausedTitleOverlay(),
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

/// The two-column play page body.
///
/// Left: title bar, video, transport dock stacked in one column.
/// Right: the subtitle rail, an independent column with its own header and
/// footer.
///
/// Picture-in-picture keeps the rail where it is and floats the video over it,
/// so the reading pane never loses its column.
class _TwoColumnBody extends ConsumerWidget {
  const _TwoColumnBody({
    required this.videoWidth,
    required this.header,
    required this.transport,
    required this.rail,
    required this.engine,
    required this.bottomInset,
    required this.fitVideoHeight,
  });

  final double videoWidth;
  final Widget? header;
  final Widget? transport;
  final Widget? rail;
  final PlayerEngine engine;
  final double bottomInset;
  final bool fitVideoHeight;

  /// Floating card width: a third of the video column, clamped.
  static double pipCardWidthFor(double videoWidth) =>
      (videoWidth * 0.42).clamp(240.0, 520.0);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final pip = ref.watch(playerPipActiveProvider);
    final aspect = ref.watch(playerVideoAspectProvider).valueOrNull ?? (16 / 9);

    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header case final header?) header,
        Expanded(
          child: SafeArea(
            top: true,
            bottom: false,
            left: false,
            right: false,
            child: pip
                ? ColoredBox(color: t.ground)
                : _VideoColumn(
                    engine: engine,
                    bottomInset: 0,
                    fitVideoHeight: fitVideoHeight,
                  ),
          ),
        ),
        if (transport case final transport?) transport,
      ],
    );

    final columns = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: videoWidth, child: leftColumn),
        SizedBox(
          width: kPlayerSplitterHitWidth,
          child: const _SplitterSpacer(),
        ),
        Expanded(child: rail ?? const SizedBox.shrink()),
      ],
    );

    if (!pip) return columns;

    return Stack(
      children: [
        Positioned.fill(child: columns),
        Positioned(
          left: 16,
          bottom: 16 + bottomInset,
          child: SizedBox(
            width: pipCardWidthFor(videoWidth),
            height:
                pipCardWidthFor(videoWidth) /
                (aspect.isFinite && aspect > 0 ? aspect : 16 / 9),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(t.radiusCard),
                boxShadow: t.shadowFloat,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(t.radiusCard),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _VideoStageWithChrome(
                      engine: engine,
                      fitVideoHeight: false,
                    ),
                    Positioned(
                      right: 4,
                      top: 4,
                      child: IconButton(
                        tooltip: AppLocalizations.of(context)!.playerPipExit,
                        icon: const Icon(EnjoyIcons.close, size: 15),
                        color: Colors.white,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withValues(alpha: 0.45),
                          fixedSize: const Size(24, 24),
                        ),
                        onPressed: () =>
                            ref.read(playerPipActiveProvider.notifier).state =
                                false,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Non-interactive strip that reserves the splitter's width inside the
/// two-column body; the real draggable splitter lives one level up.
class _SplitterSpacer extends StatelessWidget {
  const _SplitterSpacer();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
