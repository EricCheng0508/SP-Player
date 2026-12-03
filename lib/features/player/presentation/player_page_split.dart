/// Geometry decisions for the two-column play page.
///
/// The play page splits into two independent columns: the left one owns the
/// title bar, the video and the transport dock; the right one is the subtitle
/// rail with its own header and footer. The shell therefore must *not* also
/// pin its dock across the full window width — that bar would cut underneath
/// the rail.
///
/// Both the shell (which decides whether to mount its bottom dock) and the
/// player body (which decides whether to draw the columns) ask this file, so
/// the two can never disagree and flicker a duplicate dock for a frame.
library;

import 'package:enjoy_player/core/window/desktop_window.dart';

/// Width of the drag strip between the video column and the rail.
const double kPlayerSplitterHitWidth = 12;

/// Height of the player's single desktop header row — the top bar, the
/// subtitle rail header and the drag band above the splitter all use it so
/// the 40 px lens switch fits on one row without a second band.
const double kPlayerPageHeaderHeight = 54;
const double kMinDesktopVideoColumnWidth = 428;

/// True when the player body draws the dock itself, inside the left column.
bool playerUsesInlineTransport({
  required bool fullscreen,
  required String? mediaType,
}) => isDesktop && !fullscreen && mediaType == 'video';
