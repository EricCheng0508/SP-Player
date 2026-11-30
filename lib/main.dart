import 'dart:async';
import 'dart:ui';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kDebugMode, kProfileMode, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:screen_retriever/screen_retriever.dart';

import 'app.dart';
import 'core/network/proxy/proxy_http_overrides.dart';
import 'core/network/proxy/proxy_providers.dart';
import 'core/platform/device_form_factor.dart';
import 'core/window/desktop_window.dart' show kMainWindowMinimumSize;
import 'core/platform/espeak_android_provisioner.dart';
import 'core/recovery/widget_error_surface.dart';
import 'core/logging/log.dart';
import 'core/logging/setup_logging.dart';
import 'core/platform/linux_url_scheme_handler.dart';
import 'core/webview/platform_webview_environment.dart';
import 'features/local_components/data/component_store.dart';

Future<void> main() async {
  await runZonedGuarded<Future<void>>(_bootstrap, _onZoneError);
}

final Logger _bootstrapLog = logNamed('bootstrap');

Future<void> _bootstrap() async {
  final sw = Stopwatch()..start();
  void mark(String label) {
    _bootstrapLog.info('[boot-timing] $label at ${sw.elapsedMilliseconds}ms');
  }

  WidgetsFlutterBinding.ensureInitialized();
  mark('bindings');
  await _applyDeviceOrientationPolicy();
  if (!kDebugMode) {
    installReleaseWidgetErrorBuilder();
  }
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  GoogleFonts.config.allowRuntimeFetching = false;
  await setupAppLogging();
  mark('logging');
  final proxyCoordinator = installSystemProxyOverrides();
  if (defaultTargetPlatform == TargetPlatform.windows) {
    unawaited(ensureWindowsWebViewEnvironment());
  }
  if (defaultTargetPlatform == TargetPlatform.linux) {
    unawaited(ensureLinuxWebViewEnvironment());
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    unawaited(_provisionAndroidEspeak());
  }
  _installFrameworkErrorHandlers();
  if (defaultTargetPlatform == TargetPlatform.linux) {
    unawaited(ensureEnjoyplayerSchemeHandler());
  }

  if (defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux) {
    unawaited(ComponentStore(rootOverride: null).sweepLegacyFiles());
  }
  // 本地版：千问 sidecar 在首次调用时懒启动（实测冷启动约 0.3 秒），
  // 不再预热随包已移除的 faster-whisper 服务。
  MediaKit.ensureInitialized();

  if (defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux) {
    // Must complete BEFORE runApp: a fire-and-forget config races the first
    // frame and the window pops up at the OS default (small) size first —
    // the "flash" report. waitUntilReadyToShow keeps the window hidden until
    // the engine reports ready-to-show, and WindowOptions gives it the
    // correct size at creation.
    await _configureDesktopWindow();
    mark('window-ready');
  }

  final root = ProviderScope(
    overrides: [
      systemProxyCoordinatorProvider.overrideWithValue(proxyCoordinator),
    ],
    child: const EnjoyApp(),
  );
  Widget app = root;
  if (defaultTargetPlatform == TargetPlatform.windows &&
      (kDebugMode || kProfileMode)) {
    app = ExcludeSemantics(child: root);
  }
  mark('runApp');
  runApp(app);
}

Future<void> _configureDesktopWindow() async {
  try {
    await windowManager.ensureInitialized();
    // The display query is a platform-channel round trip. Start it here and
    // create the window at the fallback size so it never sits on the startup
    // path; the window is still hidden when the result lands, so the resize
    // below is never visible.
    final preferred = _preferredWindowSize();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: _kFallbackWindowSize,
        minimumSize: kMainWindowMinimumSize,
        center: true,
        title: 'SP Player',
      ),
      // Stay hidden here: EnjoyApp reveals the window once the real router
      // UI has painted stable frames — the boot skeleton is never visible.
      () async {},
    );
    // Applied off the startup path: the window is still hidden, so the resize
    // lands before the first visible frame without delaying window-ready.
    unawaited(
      preferred.then((size) async {
        try {
          await windowManager.setSize(size);
          await windowManager.center();
        } on Object catch (e, st) {
          _bootstrapLog.warning('window sizing failed', e, st);
        }
      }),
    );
    // Safety net: if the app fails to signal ready within 8s, show anyway.
    Future.delayed(const Duration(seconds: 8), () async {
      if (!(await windowManager.isVisible())) {
        await windowManager.show();
        await windowManager.focus();
      }
    });
  } on Object catch (e, st) {
    _bootstrapLog.warning('desktop window setup failed', e, st);
  }
}

const Size _kFallbackWindowSize = Size(1280, 800);

Future<Size> _preferredWindowSize() async {
  try {
    final display = await screenRetriever.getPrimaryDisplay();
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final ratio = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
    if (display.size.width > 0 && display.size.height > 0 && ratio > 0) {
      final logical = display.size / ratio;
      return Size(
        (logical.width * 0.72).clamp(1024.0, 1680.0).toDouble(),
        (logical.height * 0.80).clamp(680.0, 1040.0).toDouble(),
      );
    }
    return _kFallbackWindowSize;
  } on Object {
    return _kFallbackWindowSize;
  }
}

/// eSpeak-NG provisioning runs off the startup critical path; alignment
/// stays fail-closed (`spokenReferenceUnavailable`) until the provisioner
/// pins the resolved paths.
Future<void> _provisionAndroidEspeak() async {
  try {
    await ensureAndroidEspeakRuntime();
  } on Object catch (e, st) {
    _bootstrapLog.warning('eSpeak provisioning failed', e, st);
  }
}

/// Phone: portrait lock. Tablet: all orientations. Desktop: no-op.
///
/// Uses the view's [Display] shortest side (not window [FlutterView.physicalSize])
/// so a zero/letterboxed window cannot misclassify a tablet as a phone.
/// When metrics are not ready yet, defers via [onMetricsChanged] instead of
/// guessing phone — a wrong portrait lock pillarboxes tablets in landscape.
///
/// Failures are logged and must not block [runApp].
Future<void> _applyDeviceOrientationPolicy() async {
  try {
    if (await _tryApplyDeviceOrientationPolicy()) return;

    _bootstrapLog.warning(
      'orientation policy: no usable display size yet; '
      'deferring until metrics are available',
    );

    final dispatcher = PlatformDispatcher.instance;
    final previous = dispatcher.onMetricsChanged;
    dispatcher.onMetricsChanged = () {
      previous?.call();
      unawaited(_applyDeferredOrientationPolicy(previous));
    };
  } on Object catch (e, st) {
    _bootstrapLog.warning('orientation policy failed', e, st);
  }
}

/// Returns `true` when a form factor was resolved and orientations applied
/// (or desktop no-op). Returns `false` when mobile metrics are still unknown.
Future<bool> _tryApplyDeviceOrientationPolicy() async {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return false;

  final shortest = logicalShortestSideFromView(views.first);
  final formFactor = resolveDeviceFormFactor(
    platform: defaultTargetPlatform,
    shortestSideLogical: shortest,
  );
  if (formFactor == null) return false;

  await applyPreferredOrientationsForFormFactor(formFactor);
  return true;
}

Future<void> _applyDeferredOrientationPolicy(
  void Function()? previousMetricsChanged,
) async {
  final dispatcher = PlatformDispatcher.instance;
  try {
    if (await _tryApplyDeviceOrientationPolicy()) {
      dispatcher.onMetricsChanged = previousMetricsChanged;
    }
  } on Object catch (e, st) {
    dispatcher.onMetricsChanged = previousMetricsChanged;
    _bootstrapLog.warning('orientation policy failed', e, st);
  }
}

void _installFrameworkErrorHandlers() {
  FlutterError.onError = (FlutterErrorDetails details) {
    _bootstrapLog.severe(
      'FlutterError: ${details.exceptionAsString()}',
      details.exception,
      details.stack,
    );
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    _bootstrapLog.severe('PlatformDispatcher error', error, stack);
    return true;
  };
}

void _onZoneError(Object error, StackTrace stack) {
  _bootstrapLog.severe('Uncaught zone error', error, stack);
}
