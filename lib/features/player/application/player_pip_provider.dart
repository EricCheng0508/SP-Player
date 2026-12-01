/// Picture-in-picture state for the expanded player.
///
/// There is exactly one engine surface ([PlayerSurfaceHost] follows the
/// registry), so PiP never creates a second player: it shrinks the *same*
/// surface into a floating card in the corner and lets the page behind it
/// breathe. The transcript column stays where it was, which is the point of
/// the layout — the reading pane is never covered.
library;

import 'package:flutter_riverpod/legacy.dart';

/// Whether the floating picture-in-picture card is showing.
///
/// Session-scoped on purpose: leaving the player resets it (the shell
/// unmounts, the provider is not kept alive), so reopening a video always
/// starts on the full stage.
final playerPipActiveProvider = StateProvider<bool>((ref) => false);
