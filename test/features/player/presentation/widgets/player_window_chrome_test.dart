import 'package:enjoy_player/features/player/presentation/widgets/player_window_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Windows chrome is merged only while the player is mounted', (
    tester,
  ) async {
    const channel = MethodChannel('window_manager');
    final styles = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setTitleBarStyle') {
        styles.add((call.arguments as Map)['titleBarStyle'] as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerWindowChrome(
          child: Builder(
            builder: (context) =>
                Text(PlayerWindowChrome.of(context) ? 'merged' : 'native'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('merged'), findsOneWidget);
    expect(styles, ['hidden']);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(styles, ['hidden', 'normal']);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
