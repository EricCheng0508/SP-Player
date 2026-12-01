import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/presentation/widgets/fullscreen_transport_bar.dart';
import 'package:enjoy_player/features/player/presentation/widgets/video_caption_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('captions scale with the visible picture, not the window', (
    tester,
  ) async {
    const viewportKey = ValueKey('viewport');
    const caption = 'A readable caption';
    Future<Rect> paint(Size size, {required bool fitHeight}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playerVideoAspectProvider.overrideWith((_) => Stream.value(16 / 9)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox.fromSize(
                  key: viewportKey,
                  size: size,
                  child: VideoCaptionFrame(
                    fitVideoHeight: fitHeight,
                    child: const Align(
                      alignment: Alignment.bottomCenter,
                      child: Text(caption, style: TextStyle(fontSize: 30)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getRect(find.text(caption));
    }

    final large = await paint(const Size(720, 480), fitHeight: true);
    expect(
      large.bottom,
      lessThan(tester.getRect(find.byKey(viewportKey)).bottom),
    );
    final small = await paint(const Size(360, 240), fitHeight: true);
    expect(small.height, closeTo(large.height / 2, 0.01));
    expect(
      small.bottom,
      lessThan(tester.getRect(find.byKey(viewportKey)).bottom),
    );
    final narrow = await paint(const Size(360, 480), fitHeight: true);
    expect(narrow.height, closeTo(small.height, 0.01));
    final contained = await paint(const Size(360, 480), fitHeight: false);
    expect(
      contained.bottom,
      lessThan(tester.getRect(find.byKey(viewportKey)).bottom),
    );
  });

  group('fullscreen dock clearance', () {
    const viewportKey = ValueKey('caption-viewport');
    const caption = 'Caption over the dock';
    const viewport = Size(720, 480);

    Future<Rect> paintWithInset(WidgetTester tester, double inset) async {
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(inset),
          overrides: [
            playerVideoAspectProvider.overrideWith((_) => Stream.value(16 / 9)),
            playerCaptionBottomInsetProvider.overrideWith((ref) => inset),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox.fromSize(
                  key: viewportKey,
                  size: viewport,
                  child: const VideoCaptionFrame(
                    fitVideoHeight: true,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Text(caption, style: TextStyle(fontSize: 30)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getRect(find.text(caption));
    }

    testWidgets('the dock inset lifts the caption clear of the dock', (
      tester,
    ) async {
      final baseline = await paintWithInset(tester, 0);
      final viewportRect = tester.getRect(find.byKey(viewportKey));
      expect(viewportRect.size, viewport);
      final pictureBottom = baseline.bottom;
      final letterboxBottom = viewportRect.bottom - pictureBottom;
      expect(letterboxBottom, greaterThan(0));

      const inset = 120.0;
      final lifted = await paintWithInset(tester, inset);
      expect(
        lifted.bottom,
        lessThanOrEqualTo(viewportRect.bottom - inset),
        reason: 'the caption must sit above the floating dock',
      );
      expect(
        lifted.bottom,
        closeTo(pictureBottom - (inset - letterboxBottom), 0.5),
        reason:
            'only the part of the inset that overlaps the picture may move the '
            'caption; the letterbox band already keeps it clear',
      );
    });

    testWidgets('no inset leaves the caption on the picture edge', (
      tester,
    ) async {
      final baseline = await paintWithInset(tester, 0);
      final viewportRect = tester.getRect(find.byKey(viewportKey));
      expect(baseline.bottom, lessThan(viewportRect.bottom));
      expect(
        viewportRect.bottom - baseline.bottom,
        closeTo((viewport.height - viewport.width / (16 / 9)) / 2, 1.0),
      );
    });
  });

  test('the dock inset covers the bar plus its caption gap', () {
    expect(
      fullscreenDockCaptionInset(dockVisible: true),
      kFullscreenTransportBarHeight + kFullscreenDockCaptionGap,
    );
    expect(fullscreenDockCaptionInset(dockVisible: false), 0);
  });
}
