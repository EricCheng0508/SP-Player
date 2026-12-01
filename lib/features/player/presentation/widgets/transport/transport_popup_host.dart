/// Root-level popup layer for the transport hover popups (rate menu, volume).
///
/// `RootShell` paints the permanent `PlayerSurfaceHost` — the engine video
/// stage — as a Stack layer *above* the routed page. A popup mounted into the
/// shell navigator's own `Overlay` (the nearest one for every transport
/// control, and what `OverlayChildLocation.rootOverlay` degrades to behind the
/// route `LookupBoundary`) is therefore painted and hit-tested **below** the
/// video: only the part of the panel that falls outside the video rect stayed
/// visible, and hovering/clicking the covered part hit the video instead.
///
/// The fix is an explicit top layer in the shell Stack, above the surface
/// host, that the transport popups insert `OverlayEntry`s into. The video keeps
/// playing underneath (no surface parking — the media_kit stage composites
/// in-scene and parking blanks it, ADR-0066), and the WebView park rules for
/// real routes are untouched.
library;

import 'package:flutter/material.dart';

/// Exposes the shell's top popup [Overlay] to the transport controls.
class TransportPopupScope extends InheritedWidget {
  const TransportPopupScope({
    required this.overlayKey,
    required super.child,
    super.key,
  });

  /// Key of the shell's top popup overlay ([TransportPopupHost]).
  final GlobalKey<OverlayState> overlayKey;

  /// The shell's top popup overlay, or null when the caller is not under
  /// `RootShell` (widget tests, gallery scenes).
  static OverlayState? overlayOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<TransportPopupScope>()
      ?.overlayKey
      .currentState;

  @override
  bool updateShouldNotify(TransportPopupScope oldWidget) =>
      overlayKey != oldWidget.overlayKey;
}

/// Top layer of the shell Stack: a screen-sized [Overlay] the transport
/// popups mount into, so they paint above the video surface host.
///
/// Mount this **last** in the shell Stack — after the surface host and after
/// the floating fullscreen dock. Empty, it hit-tests nothing, so the video and
/// the dock keep their gestures.
class TransportPopupHost extends StatelessWidget {
  const TransportPopupHost({required this.overlayKey, super.key});

  final GlobalKey<OverlayState> overlayKey;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Overlay(
        key: overlayKey,
        clipBehavior: Clip.none,
        initialEntries: const [],
      ),
    );
  }
}

/// One insertable popup layer for a transport control.
///
/// Owns the [OverlayEntry] lifetime so the owning widget only has to say
/// "show" / "hide" from its existing hover + pin state machine. The entry
/// targets the shell's [TransportPopupHost] when present and falls back to the
/// nearest overlay otherwise (a control mounted outside `RootShell`).
class TransportPopupEntry {
  TransportPopupEntry({required this.builder});

  final WidgetBuilder builder;

  OverlayEntry? _entry;
  OverlayState? _overlay;

  bool get isShowing => _entry != null;

  void show(BuildContext context) {
    if (_entry != null) {
      _entry!.markNeedsBuild();
      return;
    }
    final overlay =
        TransportPopupScope.overlayOf(context) ?? Overlay.maybeOf(context);
    if (overlay == null) return;
    _overlay = overlay;
    final entry = OverlayEntry(builder: builder);
    _entry = entry;
    overlay.insert(entry);
  }

  /// Rebuilds the visible popup (hover / pin / mode changes).
  void refresh() => _entry?.markNeedsBuild();

  void hide() {
    final entry = _entry;
    final overlay = _overlay;
    _entry = null;
    _overlay = null;
    if (entry == null) return;
    if (overlay == null || !overlay.mounted) return;
    entry.remove();
  }
}
