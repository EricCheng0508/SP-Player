import 'package:enjoy_player/features/player/application/player_state_providers.dart';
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
    expect(large.bottom, tester.getRect(find.byKey(viewportKey)).bottom);
    final small = await paint(const Size(360, 240), fitHeight: true);
    expect(small.height, closeTo(large.height / 2, 0.01));
    expect(small.bottom, tester.getRect(find.byKey(viewportKey)).bottom);
    final narrow = await paint(const Size(360, 480), fitHeight: true);
    expect(narrow.height, closeTo(small.height, 0.01));
    final contained = await paint(const Size(360, 480), fitHeight: false);
    expect(
      contained.bottom,
      lessThan(tester.getRect(find.byKey(viewportKey)).bottom),
    );
  });
}
