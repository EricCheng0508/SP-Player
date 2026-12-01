/// Transport state for UI (playing / buffering).
///
/// Event streams alone proved unreliable: the mpv allocation is lazy, and on
/// some Windows setups media_kit's `stream.playing` never fires to a late
/// subscriber — the dock's play/pause icon froze on ▶ while playback was
/// running (2026-11 field reports). These notifiers therefore poll
/// `transportSnapshot` (a direct mpv state read) on a short timer, with the
/// engine's event streams as the low-latency path; the engine's transport
/// streams park until the player is allocated, then replay current state.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'player_engine.dart';
import 'player_engine_capabilities.dart';
import 'player_engine_provider.dart';

/// Poll interval for the snapshot fallback. Pure in-memory mpv state reads,
/// so this is cheap; a missed stream event can delay a UI flip by at most
/// this long.
const _transportPollInterval = Duration(milliseconds: 300);

abstract base class _TransportSyncNotifier extends Notifier<bool> {
  ({bool playing, bool buffering}) _snapshotOf(PlayerEngine engine) =>
      engine.transportSnapshot;
  Stream<bool> _eventsOf(PlayerEngine engine);
  bool _pick(({bool playing, bool buffering}) snapshot);

  Timer? _poll;
  StreamSubscription<bool>? _sub;

  bool _valueOf(PlayerEngine engine) => _pick(_snapshotOf(engine));

  @override
  bool build() {
    final engine = ref.watch(playerEngineProvider);
    _teardown();
    _poll = Timer.periodic(_transportPollInterval, (_) {
      final value = _valueOf(engine);
      if (state != value) state = value;
    });
    _sub = _eventsOf(engine).listen(
      (event) {
        if (state != event) state = event;
      },
      // Snapshot polling keeps driving the state after a stream error.
      onError: (_) {},
      cancelOnError: false,
    );
    ref.onDispose(_teardown);
    return _valueOf(engine);
  }

  void _teardown() {
    _poll?.cancel();
    _poll = null;
    _sub?.cancel();
    _sub = null;
  }
}

base class PlayerIsPlayingNotifier extends _TransportSyncNotifier {
  @override
  Stream<bool> _eventsOf(PlayerEngine engine) => engine.playing;

  @override
  bool _pick(({bool playing, bool buffering}) snapshot) => snapshot.playing;
}

base class PlayerIsBufferingNotifier extends _TransportSyncNotifier {
  @override
  Stream<bool> _eventsOf(PlayerEngine engine) => engine.buffering;

  @override
  bool _pick(({bool playing, bool buffering}) snapshot) => snapshot.buffering;
}

/// Whether the active engine is playing. Fires on the engine's event stream
/// and on a 300 ms snapshot poll (see [_TransportSyncNotifier]).
final playerIsPlayingProvider = NotifierProvider<PlayerIsPlayingNotifier, bool>(
  PlayerIsPlayingNotifier.new,
);

/// Whether the active engine is buffering. Same sync discipline as
/// [playerIsPlayingProvider].
final playerIsBufferingProvider =
    NotifierProvider<PlayerIsBufferingNotifier, bool>(
      PlayerIsBufferingNotifier.new,
    );

/// Buffered-ahead end position for the scrubber's buffered band.
/// Empty on engines without buffered-range data (YouTube) → renders as 0.
final playerBufferEndProvider = StreamProvider<Duration>((ref) {
  final engine = ref.watch(playerEngineProvider);
  return engine.bufferEnd;
});

/// Display aspect ratio of the loaded video; null until the engine reports one.
final playerVideoAspectProvider = StreamProvider<double?>((ref) {
  final engine = ref.watch(playerEngineProvider);
  if (engine case final VideoGeometrySource source) {
    return source.videoAspectRatio;
  }
  return const Stream<double?>.empty();
});

/// Rendered height of the transport dock, measured from the live layout.
///
/// `0` until the dock is first laid out; callers fall back to a token value.
final playerTransportHeightProvider = StateProvider<double>((ref) => 0);

/// Width of the player's subtitle rail — the right-hand column of the
/// two-column play page.
///
/// The rail is a real column of its own (its own header, its own footer),
/// not a panel sharing the left column's top/bottom chrome. Width is
/// user-draggable and lives here so the splitter and the column agree on one
/// number.
final playerSubtitleRailWidthProvider = StateProvider<double?>((ref) => null);

/// Whether the right-hand subtitle column is showing.
///
/// The play page is two independent columns; hiding this one hands the whole
/// page to the video (the rail header's toggle writes it).
final playerRailVisibleProvider = StateProvider<bool>((ref) => true);
