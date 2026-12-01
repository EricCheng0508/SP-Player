import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_engine_test_double_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/presentation/layouts/video_player_layout.dart';
import 'package:enjoy_player/features/player/presentation/player_page_split.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_surface_host.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_surface_target.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

import '../../support/fake_player_engine.dart';

class _SessionPlayerController extends PlayerController {
  _SessionPlayerController(this._session);

  final PlaybackSession _session;

  @override
  PlaybackSession? build() => _session;
}

PlaybackSession _session() {
  final now = DateTime(2026, 1, 1);
  return PlaybackSession(
    mediaId: 'rail-test',
    dexieTargetType: 'Video',
    mediaType: 'video',
    mediaTitle: 'Rail test',
    durationSeconds: 120,
    currentTimeSeconds: 0,
    currentSegmentIndex: 0,
    language: 'en',
    startedAt: now,
    lastActiveAt: now,
  );
}

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required Size size,
    Widget? header,
    Widget? transport,
    Widget? rail,
    List<Override> overrides = const [],
  }) async {
    final fake = FakePlayerEngine();
    addTearDown(fake.dispose);
    final view = tester.view;
    view.physicalSize = size * 3;
    view.devicePixelRatio = 3;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);

    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF003366));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerEngineTestDoubleProvider.overrideWithValue(fake),
          playerControllerProvider.overrideWith(
            () => _SessionPlayerController(_session()),
          ),
          ...overrides,
        ],
        child: MaterialApp(
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [EnjoyThemeTokens.build(scheme)],
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Stack(
              children: [
                VideoPlayerLayout(
                  engine: fake,
                  transcript: const Text('TR_STUB'),
                  header: header,
                  transport: transport,
                  rail: rail,
                ),
                const PlayerSurfaceHost(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets(
    'two-column desktop: dock sits inside the left column, rail is its own column',
    (tester) async {
      await pump(
        tester,
        size: const Size(1440, 900),
        header: const SizedBox(key: ValueKey('hdr'), height: 44),
        transport: const SizedBox(key: ValueKey('dock'), height: 120),
        rail: const SizedBox(key: ValueKey('rail'), width: 400),
      );

      final headerRect = tester.getRect(find.byKey(const ValueKey('hdr')));
      final dockRect = tester.getRect(find.byKey(const ValueKey('dock')));
      final railRect = tester.getRect(find.byKey(const ValueKey('rail')));
      final stageRect = tester.getRect(find.byType(PlayerSurfaceTarget).first);

      // Header starts at the very top-left of the page.
      expect(headerRect.left, closeTo(0, 1));
      expect(headerRect.top, closeTo(0, 1));

      // The dock is inside the left column: it ends before the rail starts.
      expect(dockRect.right, lessThanOrEqualTo(railRect.left));

      // The rail owns the full window height — it is a sibling column, not a
      // panel under a full-width dock.
      expect(railRect.top, closeTo(0, 1));
      expect(railRect.bottom, closeTo(900, 1));

      // Video stage lives between header and dock in the left column.
      expect(stageRect.top, greaterThanOrEqualTo(headerRect.bottom - 1));
      expect(stageRect.bottom, lessThanOrEqualTo(dockRect.top + 1));
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('rail hidden: page falls back to the single-column layout', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(1440, 900),
      rail: const SizedBox(key: ValueKey('rail')),
      overrides: [playerRailVisibleProvider.overrideWith((ref) => false)],
    );

    expect(find.byKey(const ValueKey('rail')), findsNothing);
    expect(find.text('TR_STUB'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  group('playerUsesInlineTransport', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('is on for desktop video with a visible rail in landscape', () {
      expect(
        playerUsesInlineTransport(
          fullscreen: false,
          mediaType: 'video',
          railVisible: true,
          width: 1440,
          height: 900,
        ),
        isTrue,
      );
    });

    test('is off for audio, portrait, fullscreen and a hidden rail', () {
      bool at({
        bool fullscreen = false,
        String? mediaType = 'video',
        bool railVisible = true,
        double width = 1440,
        double height = 900,
      }) => playerUsesInlineTransport(
        fullscreen: fullscreen,
        mediaType: mediaType,
        railVisible: railVisible,
        width: width,
        height: height,
      );

      expect(at(mediaType: 'audio'), isFalse);
      expect(at(mediaType: null), isFalse);
      expect(at(width: 600, height: 900), isFalse);
      expect(at(fullscreen: true), isFalse);
      expect(at(railVisible: false), isFalse);
    });
  });
}
