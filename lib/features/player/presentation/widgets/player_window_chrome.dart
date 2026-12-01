import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'package:enjoy_player/core/logging/log.dart';

class PlayerWindowChrome extends StatefulWidget {
  const PlayerWindowChrome({required this.child, super.key});

  final Widget child;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_WindowChromeScope>()
          ?.merged ??
      false;

  @override
  State<PlayerWindowChrome> createState() => _PlayerWindowChromeState();
}

class _PlayerWindowChromeState extends State<PlayerWindowChrome> {
  static var _frameChanges = Future<void>.value();
  bool _merged = false;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    _frameChanges = _frameChanges.then((_) async {
      if (!mounted) return;
      try {
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
        if (mounted) setState(() => _merged = true);
      } on Object catch (error) {
        logNamed(
          'player.window',
        ).warning('Could not merge window chrome', error);
      }
    });
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _frameChanges = _frameChanges.then((_) async {
        try {
          await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        } on Object catch (error) {
          logNamed(
            'player.window',
          ).warning('Could not restore window chrome', error);
        }
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _WindowChromeScope(merged: _merged, child: widget.child);
}

class _WindowChromeScope extends InheritedWidget {
  const _WindowChromeScope({required this.merged, required super.child});

  final bool merged;

  @override
  bool updateShouldNotify(_WindowChromeScope oldWidget) =>
      merged != oldWidget.merged;
}

class PlayerWindowDragRegion extends StatelessWidget {
  const PlayerWindowDragRegion({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!PlayerWindowChrome.of(context)) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        const Positioned.fill(child: DragToMoveArea(child: SizedBox.expand())),
        child,
      ],
    );
  }
}

class PlayerWindowButtons extends StatefulWidget {
  const PlayerWindowButtons({super.key});

  @override
  State<PlayerWindowButtons> createState() => _PlayerWindowButtonsState();
}

class _PlayerWindowButtonsState extends State<PlayerWindowButtons>
    with WindowListener {
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_readMaximized());
  }

  Future<void> _readMaximized() async {
    try {
      final maximized = await windowManager.isMaximized();
      if (mounted) setState(() => _maximized = maximized);
    } on Object catch (error) {
      logNamed('player.window').warning('Could not read window state', error);
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => _maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 34,
          child: WindowCaptionButton.minimize(
            brightness: brightness,
            onPressed: () => unawaited(windowManager.minimize()),
          ),
        ),
        SizedBox(
          width: 34,
          child: _maximized
              ? WindowCaptionButton.unmaximize(
                  brightness: brightness,
                  onPressed: () => unawaited(windowManager.unmaximize()),
                )
              : WindowCaptionButton.maximize(
                  brightness: brightness,
                  onPressed: () => unawaited(windowManager.maximize()),
                ),
        ),
        SizedBox(
          width: 34,
          child: WindowCaptionButton.close(
            brightness: brightness,
            onPressed: () => unawaited(windowManager.close()),
          ),
        ),
      ],
    );
  }
}
