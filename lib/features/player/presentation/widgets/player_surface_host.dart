/// Permanent shell host for the active engine video / WebView surface.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/player/player_surface_overlay_coordinator.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_engine.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/features/player/application/player_engine_constants.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/application/player_engine_rev.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/features/player/application/player_surface_registry.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_stage_resolver.dart';

/// Owns the single video stage for the current engine.
///
/// Follows [playerSurfaceRegistryProvider] when a target is attached; otherwise
/// parks YouTube off-screen so WebView2 is not torn down. Never reparents the
/// underlying [InAppWebView] / media_kit [Video] between routes.
///
/// Parks itself for transient overlays (dialog / sheet / snackbar — ADR-0066)
/// by watching the overlay coordinator here, in the only widget that cares.
/// Watching it from the shell used to rebuild RootShell — nav, sidebar and both
/// scaffolds — on every token change (issue #663).
///
/// Set [forcePark] when a shell route sits on top of a still-mounted player page
/// and must not be covered by this host, which stays above the shell [Stack] —
/// either because that route owns a competing platform view (`/youtube/login`)
/// or because the surface would otherwise overlay its Flutter UI (a
/// `/player/` sub-route such as the transcript editor).
class PlayerSurfaceHost extends ConsumerWidget {
  const PlayerSurfaceHost({
    super.key,
    this.forcePark = false,
    this.stageBuilder = buildPlayerVideoStage,
  });

  /// When true, ignore any registry attachment and park off-screen.
  final bool forcePark;

  /// Engine → stage mapping. Defaults to the production resolver; tests inject
  /// a stub so the geometry / keying contract below stays observable without a
  /// native surface.
  final PlayerStageBuilder stageBuilder;

  /// Fallback park size when no target has ever reported geometry.
  ///
  /// YouTube treats a <360 px player as its mobile breakpoint and flushes ABR
  /// at it, so a shrink to these dimensions is the play-then-pause stimulus —
  /// they are only the last-resort park, never the steady-state one.
  static const double _parkWidth = 320;
  static const double _parkHeight = 180;

  /// Extra horizontal clearance (in addition to the full surface width) when
  /// translating a parked surface off-screen, so an anti-aliased edge or
  /// drop shadow cannot bleed back into the viewport.
  static const double _parkClearancePx = 64;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(playerEngineRevProvider);
    final engine = ref
        .read(playerControllerProvider.notifier)
        .engineIdentity
        .resolveOrNull();
    final parkForOverlay =
        ref.watch(playerSurfaceShouldParkForOverlayProvider) &&
        // Texture-based stages (MediaKit desktop) composite in-scene and are
        // correctly covered by overlays; parking them blanks the video for
        // the lifetime of every popup (ADR-0066 scope note on the engine).
        (engine?.overlaysNeedSurfaceParking ?? true);
    if (ref.watch(playerPipShownProvider)) return const SizedBox.shrink();
    final registry = ref.watch(playerSurfaceRegistryProvider);
    final attachment = (forcePark || parkForOverlay) ? null : registry;
    if (engine == null) {
      return const SizedBox.shrink();
    }
    final aspect = attachment?.fitVideoHeight == true
        ? ref.watch(playerVideoAspectProvider).valueOrNull
        : null;

    return _EngineSurface(
      key: ObjectKey(engine),
      engine: engine,
      stageBuilder: stageBuilder,
      attachment: attachment,
      overlayParkSize: registry?.size,
      videoAspect: aspect,
      parkWidth: _parkWidth,
      parkHeight: _parkHeight,
      parkClearancePx: _parkClearancePx,
    );
  }
}

class _EngineSurface extends StatefulWidget {
  const _EngineSurface({
    super.key,
    required this.engine,
    required this.stageBuilder,
    required this.attachment,
    required this.overlayParkSize,
    required this.videoAspect,
    required this.parkWidth,
    required this.parkHeight,
    required this.parkClearancePx,
  });

  final PlayerEngine engine;
  final PlayerStageBuilder stageBuilder;
  final PlayerSurfaceAttachment? attachment;
  final double? videoAspect;

  /// Live target size from the registry, even while [PlayerSurfaceHost.forcePark]
  /// hides the surface. Used so YouTube parks at the last on-screen size.
  final Size? overlayParkSize;
  final double parkWidth;
  final double parkHeight;

  /// Extra off-screen clearance — see [PlayerSurfaceHost._parkClearancePx].
  final double parkClearancePx;

  @override
  State<_EngineSurface> createState() => _EngineSurfaceState();
}

class _EngineSurfaceState extends State<_EngineSurface> {
  /// Last on-screen target, held one frame when [widget.attachment] goes null
  /// so a loading → chrome target swap cannot unmount media_kit [Video].
  PlayerSurfaceAttachment? _heldAttachment;

  @override
  void initState() {
    super.initState();
    _heldAttachment = widget.attachment;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant _EngineSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.attachment != null) {
      _heldAttachment = widget.attachment;
      return;
    }
    if (oldWidget.attachment == null || widget.engine.keepSurfaceWhenParked) {
      return;
    }
    _heldAttachment = oldWidget.attachment;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.attachment != null) return;
      setState(() => _heldAttachment = null);
    });
  }

  Offset _toLocal(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return global;
    return box.globalToLocal(global);
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final attachment =
        widget.attachment ??
        (engine.keepSurfaceWhenParked ? null : _heldAttachment);
    if (attachment == null && !engine.keepSurfaceWhenParked) {
      return const SizedBox.shrink();
    }

    final size =
        attachment?.size ??
        widget.overlayParkSize ??
        _heldAttachment?.size ??
        Size(widget.parkWidth, widget.parkHeight);
    final offset = attachment != null
        ? _toLocal(attachment.offset)
        : Offset(-size.width - widget.parkClearancePx, 0);

    const textureAspect = kVideoControllerWidth / kVideoControllerHeight;
    final reported = widget.videoAspect;
    final aspect = reported != null && reported.isFinite && reported > 0
        ? reported
        : textureAspect;
    final fitPicture = attachment?.fitVideoHeight == true;
    final pictureWidth = fitPicture
        ? math.min(size.width, size.height * aspect)
        : size.width;
    final pictureHeight = fitPicture ? pictureWidth / aspect : size.height;
    final textureHeight = fitPicture
        ? math.max(pictureHeight, pictureWidth / textureAspect)
        : size.height;
    final textureWidth = fitPicture
        ? textureHeight * textureAspect
        : size.width;
    Widget stageFor(double w, double h) {
      if (w <= 0 || h <= 0) return const SizedBox.shrink();
      return widget.stageBuilder(engine, maxWidth: w, maxHeight: h);
    }

    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: offset.dx,
          top: offset.dy,
          width: size.width,
          height: size.height,
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: IgnorePointer(
              ignoring: attachment == null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: SizedBox(
                      width: pictureWidth,
                      height: pictureHeight,
                      child: ClipRect(
                        child: OverflowBox(
                          minWidth: textureWidth,
                          maxWidth: textureWidth,
                          minHeight: textureHeight,
                          maxHeight: textureHeight,
                          child: stageFor(textureWidth, textureHeight),
                        ),
                      ),
                    ),
                  ),
                  if (attachment?.overlayBuilder != null)
                    attachment!.overlayBuilder!(context),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
