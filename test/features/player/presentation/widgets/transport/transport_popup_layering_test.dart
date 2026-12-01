import 'package:drift/native.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/player/application/player_engine_test_double_provider.dart';
import 'package:enjoy_player/features/player/application/player_preferences_provider.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_popup_host.dart';
import 'package:enjoy_player/features/player/presentation/widgets/transport/transport_volume_button.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../support/fake_player_engine.dart';

/// Shell mirror: the player page (and therefore every transport control)
/// lives in a **nested** [Overlay] — the shell navigator's — which sits below
/// the permanent video surface layer `RootShell` stacks on top of it. A popup
/// mounted into that nearest overlay is painted *and hit-tested* under the
/// surface: the reported "hover popup only visible below the video" bug.
///
/// `RootShell` therefore provides a [TransportPopupScope] and mounts a
/// [TransportPopupHost] as its topmost Stack child; the transport popups
/// insert their entries there. This harness mirrors that structure and proves
/// a tap inside the video rect reaches the popup.
void main() {
  late AppDatabase db;
  late FakePlayerEngine fake;
  var surfaceTaps = 0;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
    fake = FakePlayerEngine();
    surfaceTaps = 0;
  });

  tearDown(() async {
    await db.close();
    await fake.dispose();
  });

  Widget harness(GlobalKey<OverlayState> popupKey) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceGlobalAppDatabaseProvider.overrideWithValue(db),
        playerEngineTestDoubleProvider.overrideWithValue(fake),
      ],
    );
    addTearDown(container.dispose);
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: TransportPopupScope(
            overlayKey: popupKey,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Overlay(
                  initialEntries: [
                    OverlayEntry(
                      builder: (_) => const Align(
                        alignment: Alignment.bottomRight,
                        child: Padding(
                          padding: EdgeInsets.all(8),
                          child: TransportVolumeButton(),
                        ),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  right: 0,
                  height: 300,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => surfaceTaps++,
                    child: const ColoredBox(color: Colors.black12),
                  ),
                ),
                TransportPopupHost(overlayKey: popupKey),
              ],
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('the popup mounts into the shell top overlay, not the page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final popupKey = GlobalKey<OverlayState>();
    await tester.pumpWidget(harness(popupKey));
    await tester.pump();

    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(
      location: tester.getCenter(find.byType(TransportVolumeButton)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(Slider), findsOneWidget);
    expect(popupKey.currentState?.mounted, isTrue);

    final hostOverlay = find.byWidgetPredicate(
      (widget) => widget is Overlay && widget.key == popupKey,
    );
    expect(
      find.descendant(of: hostOverlay, matching: find.byType(Slider)),
      findsOneWidget,
      reason:
          'the popup must live in the shell top overlay; the nearest overlay '
          'paints and hit-tests below the permanent video surface layer',
    );
  });

  testWidgets('a popup tap inside the video rect reaches the slider', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final popupKey = GlobalKey<OverlayState>();
    await tester.pumpWidget(harness(popupKey));
    await tester.pump();

    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(
      location: tester.getCenter(find.byType(TransportVolumeButton)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(Slider), findsOneWidget);
    final popupRect = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is SizedBox && w.width == 44 && w.height == 152,
      ),
    );
    expect(
      popupRect.top,
      lessThan(300),
      reason: 'the popup must reach above the video surface rect',
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(TransportVolumeButton)),
    );
    expect(container.read(playerPreferencesCtrlProvider).volume, 1.0);

    await tester.tapAt(popupRect.center);
    await tester.pump();
    await tester.pump();

    expect(
      surfaceTaps,
      0,
      reason: 'the video surface must not swallow the popup tap',
    );
    expect(
      container.read(playerPreferencesCtrlProvider).volume,
      lessThan(1.0),
      reason: 'the popup must sit above the video surface, not below it',
    );
  });
}
