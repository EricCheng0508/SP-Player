import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:enjoy_player/features/player/application/engines/media_kit/media_kit_player_engine.dart';
import 'package:enjoy_player/features/player/application/player_pip_provider.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';
import 'package:enjoy_player/features/player/application/player_engine.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/player/application/player_controller.dart';
import 'package:enjoy_player/features/player/application/player_engine_test_double_provider.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/presentation/layouts/video_player_layout.dart';
import 'package:enjoy_player/features/player/presentation/player_page_split.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_surface_host.dart';
import 'package:enjoy_player/features/player/presentation/widgets/player_surface_target.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

import '../../support/fake_player_engine.dart';

class _TextureController implements VideoController {
  @override
  final id = ValueNotifier<int?>(4242);

  @override
  final rect = ValueNotifier<Rect?>(const Rect.fromLTWH(0, 0, 1920, 1080));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PipEngine extends MediaKitPlayerEngine {
  final texture = _TextureController();
  final surfaceKey = GlobalKey();

  @override
  bool get nativeBackendAllowed => true;

  @override
  VideoController get videoController => texture;

  @override
  Future<void> dispose() async {
    texture.id.dispose();
    texture.rect.dispose();
    await super.dispose();
  }
}

class _OffCaptions extends CaptionOverlaySettings {
  @override
  Future<CaptionOverlayMode> build() async => CaptionOverlayMode.off;
}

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
    Widget? pipTransport,
    Widget? rail,
    ValueChanged<double>? onWidthCommitted,
    PlayerEngine? engine,
  }) async {
    final fake = engine ?? FakePlayerEngine();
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
          captionOverlaySettingsProvider.overrideWith(_OffCaptions.new),
          playerControllerProvider.overrideWith(
            () => _SessionPlayerController(_session()),
          ),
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
                  pipTransport: pipTransport,
                  rail: rail,
                  onTranscriptSplitWidthCommitted: onWidthCommitted,
                ),
                PlayerSurfaceHost(
                  stageBuilder:
                      (engine, {required maxWidth, required maxHeight}) =>
                          engine is _PipEngine
                          ? Texture(
                              key: engine.surfaceKey,
                              textureId: engine.texture.id.value!,
                            )
                          : const SizedBox.shrink(),
                ),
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

  testWidgets('tall desktop keeps the rail and commits a drag once', (
    tester,
  ) async {
    final commits = <double>[];
    await pump(
      tester,
      size: const Size(880, 980),
      header: const SizedBox(key: ValueKey('hdr'), height: 44),
      transport: const SizedBox(key: ValueKey('dock'), height: 100),
      rail: const SizedBox(key: ValueKey('rail')),
      onWidthCommitted: commits.add,
    );
    final rail = find.byKey(const ValueKey('rail'));
    final stage = find.byType(PlayerSurfaceTarget).first;
    final before = tester.getRect(rail);
    expect(before.height, 980);
    expect(tester.getRect(stage).top, 44);
    expect(tester.getRect(stage).bottom, 880);
    final l10n = AppLocalizations.of(tester.element(rail))!;
    final handle = find.byTooltip(l10n.playerPanelResizeHandle);
    await tester.drag(handle, const Offset(-96, 0));
    await tester.pump();
    final after = tester.getRect(rail);
    expect(after.width, greaterThan(before.width));
    expect(commits, [after.width]);
    expect(tester.getRect(stage).right, lessThan(after.left));
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
    'Native PiP hides the main picture after opening and restores it on close',
    (tester) async {
      const channel = MethodChannel('sp_player/video_pip');
      final methods = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        methods.add(call);
        return call.method == 'show' ? true : null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final engine = _PipEngine();
      await pump(
        tester,
        size: const Size(1040, 630),
        engine: engine,
        header: const SizedBox(height: kPlayerPageHeaderHeight),
        transport: const SizedBox(height: 76, key: ValueKey('main-transport')),
        pipTransport: const SizedBox(
          height: 40,
          key: ValueKey('pip-transport'),
        ),
        rail: const SizedBox(key: ValueKey('rail')),
      );
      final target = find.byType(PlayerSurfaceTarget);
      final targetElement = tester.element(target);

      final stage = tester.getRect(target);
      final mainTransport = find.byKey(const ValueKey('main-transport'));
      final pipTransport = find.byKey(const ValueKey('pip-transport'));
      final dockBottom = tester.getRect(mainTransport).bottom;
      final rail = tester.getRect(find.byKey(const ValueKey('rail')));
      final provider = ProviderScope.containerOf(
        targetElement,
      ).read(playerPipActiveProvider.notifier);
      provider.state = true;
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(methods.first.method, 'show');
      expect(methods.first.arguments, [4242, 16 / 9]);
      expect(methods.any((call) => call.method == 'caption'), isTrue);
      expect(target, findsNothing);
      expect(find.byType(Texture), findsNothing);
      expect(mainTransport, findsNothing);
      expect(pipTransport, findsOneWidget);
      expect(tester.getRect(pipTransport).bottom, dockBottom);
      expect(tester.getRect(find.byKey(const ValueKey('rail'))), rail);
      final closed = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('closed'),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        closed,
        (_) {},
      );
      await tester.pump();
      expect(provider.state, isFalse);
      expect(methods.last.method, 'close');
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(pipTransport, findsNothing);
      expect(tester.getRect(mainTransport).bottom, dockBottom);
      expect(tester.getRect(target), stage);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  test('only windowed desktop video places the transport inline', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      playerUsesInlineTransport(fullscreen: false, mediaType: 'video'),
      isTrue,
    );
    expect(
      playerUsesInlineTransport(fullscreen: false, mediaType: 'audio'),
      isFalse,
    );
    expect(
      playerUsesInlineTransport(fullscreen: true, mediaType: 'video'),
      isFalse,
    );
  });
}
