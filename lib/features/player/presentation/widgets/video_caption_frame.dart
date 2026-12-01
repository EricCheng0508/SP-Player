import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';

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
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          return const SizedBox.shrink();
        }
        final visibleWidth = math.min(width, height * aspect);
        final visibleHeight = fitVideoHeight
            ? height
            : math.min(height, width / aspect);
        final scale = math
            .min(visibleHeight / 480.0, visibleWidth / 720.0)
            .clamp(0.0, 1.45);
        return Center(
          child: SizedBox(
            width: visibleWidth,
            height: visibleHeight,
            child: FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(
                width: visibleWidth / scale,
                height: visibleHeight / scale,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}
