import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/features/player/application/engines/media_kit/media_kit_player_engine.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'video_caption_overlay.dart';

const _pipChannel = MethodChannel('sp_player/video_pip');
typedef _PipFrame = ({int textureId, double aspect});

class PlayerPipOverlay extends ConsumerStatefulWidget {
  const PlayerPipOverlay({required this.engine, super.key});

  final MediaKitPlayerEngine engine;

  @override
  ConsumerState<PlayerPipOverlay> createState() => _PlayerPipOverlayState();
}

class _PlayerPipOverlayState extends ConsumerState<PlayerPipOverlay> {
  static _PlayerPipOverlayState? _channelOwner;
  _PipFrame? _requested;
  bool _nativeMayBeOpen = false;
  String _caption = '';
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _channelOwner = this;
      _pipChannel.setMethodCallHandler((call) async {
        if (mounted && call.method == 'closed') {
          ref.read(playerPipActiveProvider.notifier).state = false;
        }
      });
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      if (identical(_channelOwner, this)) {
        _channelOwner = null;
        _pipChannel.setMethodCallHandler(null);
      }
      if (_nativeMayBeOpen) unawaited(_close());
    }
    super.dispose();
  }

  Future<void> _close() async {
    try {
      await _pipChannel.invokeMethod<void>('close');
    } on PlatformException catch (error) {
      logNamed('player.pip').warning('Could not close the PiP window', error);
    } on MissingPluginException {
      return;
    }
  }

  void _sync(_PipFrame? frame) {
    if (frame == _requested) return;
    _requested = frame;
    final revision = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !identical(_channelOwner, this) || _revision != revision)
        return;
      if (frame == null) {
        _nativeMayBeOpen = false;
        await _close();
        return;
      }
      _nativeMayBeOpen = true;
      var shown = false;
      try {
        shown =
            await _pipChannel.invokeMethod<bool>('show', [
              frame.textureId,
              frame.aspect,
            ]) ??
            false;
      } on Object catch (error) {
        logNamed('player.pip').warning('Could not open the PiP window', error);
      }
      if (!mounted ||
          _revision != revision ||
          !ref.read(playerPipActiveProvider))
        return;
      if (!shown) {
        ref.read(playerPipActiveProvider.notifier).state = false;
        return;
      }
      ref.read(playerPipShownProvider.notifier).state = true;
      await _sendCaption();
    });
  }

  Future<void> _sendCaption() async {
    try {
      await _pipChannel.invokeMethod<void>('caption', _caption);
    } on PlatformException catch (error) {
      logNamed('player.pip').warning('Could not update PiP captions', error);
    } on MissingPluginException {
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.windows) {
      return const SizedBox.shrink();
    }
    final active = ref.watch(playerPipActiveProvider);
    if (!active || !widget.engine.nativeBackendAllowed) {
      _sync(null);
      return const SizedBox.shrink();
    }
    String textOf(VideoCaptionCue cue) => [
      cue.original,
      cue.translation,
    ].where((text) => text.isNotEmpty).join('\n');
    _caption = textOf(ref.read(videoCaptionCueProvider));
    ref.listen(videoCaptionCueProvider, (previous, next) {
      final caption = textOf(next);
      if (_caption == caption) return;
      _caption = caption;
      if (ref.read(playerPipShownProvider)) unawaited(_sendCaption());
    });
    final aspect = ref.watch(playerVideoAspectProvider).valueOrNull;
    final ratio = aspect != null && aspect.isFinite && aspect > 0
        ? aspect
        : 16 / 9;
    return ValueListenableBuilder<int?>(
      valueListenable: widget.engine.videoController.id,
      builder: (context, id, _) {
        _sync(id == null || id <= 0 ? null : (textureId: id, aspect: ratio));
        return const SizedBox.shrink();
      },
    );
  }
}
