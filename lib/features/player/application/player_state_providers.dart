/// Raw [PlayerEngine] transport streams for UI (playing / buffering).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'player_engine_capabilities.dart';
import 'player_engine_provider.dart';

Stream<T> _seedThenFollow<T>(T seed, Stream<T> rest) async* {
  yield seed;
  yield* rest;
}

final playerIsPlayingProvider = StreamProvider<bool>((ref) {
  final engine = ref.watch(playerEngineProvider);
  final snap = engine.transportSnapshot;
  return _seedThenFollow(snap.playing, engine.playing).distinct();
});

final playerIsBufferingProvider = StreamProvider<bool>((ref) {
  final engine = ref.watch(playerEngineProvider);
  final snap = engine.transportSnapshot;
  return _seedThenFollow(snap.buffering, engine.buffering).distinct();
});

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
