import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/presentation/widgets/fullscreen_transport_bar.dart'
    show playerCaptionBottomInsetProvider;

/// Positions the single on-video caption layer inside the picture rect.
///
/// Both the windowed video column and the OS-fullscreen stage mount this
/// wrapper around `VideoCaptionOverlay`, so any geometry decision made here —
/// picture fit, text scale, bottom clearance — applies to every caption path
/// instead of being duplicated per layout.
///
/// [playerCaptionBottomInsetProvider] carries the screen-space height of
/// floating chrome that overlaps the picture bottom (the fullscreen transport
/// dock). The inset is divided by the frame's own text scale before it is
/// applied, because everything inside the [FittedBox] is laid out at design
/// size and then scaled: an inset of `inset / scale` inside the box lands
/// exactly `inset` logical pixels above the picture edge on screen. The
/// picture itself is never moved — only the caption block slides up.
class VideoCaptionFrame extends ConsumerWidget {
  const VideoCaptionFrame({
    super.key,
    required this.fitVideoHeight,
    required this.child,
  });

  final bool fitVideoHeight;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reported = ref.watch(playerVideoAspectProvider).valueOrNull;
    final aspect = reported != null && reported.isFinite && reported > 0
        ? reported
        : 16 / 9;
    final bottomInset = ref.watch(playerCaptionBottomInsetProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          return const SizedBox.shrink();
        }
        final visibleWidth = math.min(width, height * aspect);
        final visibleHeight = visibleWidth / aspect;
        final scale = math
            .min(visibleHeight / 480.0, visibleWidth / 720.0)
            .clamp(0.0, 1.12);
        final letterboxBottom = math.max(0.0, (height - visibleHeight) / 2);
        final overlap = math.max(0.0, bottomInset - letterboxBottom);
        final clearance = overlap > 0
            ? math.min(overlap, visibleHeight * 0.6) / scale
            : 0.0;
        return Center(
          child: SizedBox(
            width: visibleWidth,
            height: visibleHeight,
            child: FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(
                width: visibleWidth / scale,
                height: visibleHeight / scale,
                child: clearance > 0
                    ? Padding(
                        padding: EdgeInsets.only(bottom: clearance),
                        child: child,
                      )
                    : child,
              ),
            ),
          ),
        );
      },
    );
  }
}
