/// Contract between the capture loop and whichever recognizer powers the
/// live-caption page. Implemented by [QwenLiveAsr] (native Qwen3-ASR streaming
/// session).
///
/// Every capture source owns its **own** recognizer stream. One stream per
/// source is what keeps callbacks attributable: a single shared stream cannot
/// tell which microphone produced a word, so it has to guess (the previous
/// implementation stamped every callback with the first active source).
library;

import 'dart:typed_data';

/// What a recognizer can do concurrently, so the page can adapt instead of
/// assuming one engine shape.
final class LiveStreamingCapabilities {
  const LiveStreamingCapabilities({
    this.maxConcurrentSessions = 1,
    this.reportsWaiting = false,
    this.reportsRevision = false,
  });

  /// Streams this recognizer can decode at the same time. Engines that report
  /// nothing are assumed serialized.
  final int maxConcurrentSessions;

  /// Whether a stream can be alive but not yet decoding (`/live/state`
  /// reporting `waiting`) when the engine cannot admit another session.
  final bool reportsWaiting;

  /// Whether the engine numbers its text revisions, so a late poll can be
  /// dropped instead of moving the text backwards.
  final bool reportsRevision;
}

/// Implemented by recognizers that can describe their concurrency.
abstract interface class LiveCapabilityReporting {
  LiveStreamingCapabilities get liveCapabilities;
}

/// Capabilities of a stream, defaulting to the conservative single-session
/// engine for implementations that do not report anything.
extension LiveStreamingAsrCapabilities on LiveStreamingAsr {
  LiveStreamingCapabilities get capabilities => this is LiveCapabilityReporting
      ? (this as LiveCapabilityReporting).liveCapabilities
      : const LiveStreamingCapabilities();
}

/// One live recognizer stream bound to a capture source.
abstract interface class LiveStreamingAsr {
  /// Feeds 16 kHz mono s16le PCM bytes. Decoded output is delivered through
  /// the [onPartial] / [onFinal] callbacks given at creation.
  void feedPcm(Uint8List chunk);

  /// Starts a fresh utterance (call after a final was emitted).
  void reset();

  /// Flushes buffered audio; the remaining text arrives via [onFinal] before
  /// the returned future completes.
  Future<void> finish();

  /// Releases this stream.
  void close();
}

typedef LivePartialCallback = void Function(String text);
typedef LiveFinalCallback = void Function(String text);
typedef LiveEngineErrorCallback = void Function(Object error);

/// Creates one engine-backed stream for [sessionId].
///
/// [sessionId] identifies this stream on the sidecar, so two sources never
/// share server-side text state. Returns null when the recognizer cannot be
/// started; the returned future resolves once the stream is ready to feed.
typedef LiveStreamingAsrFactory =
    Future<LiveStreamingAsr?> Function({
      required String sessionId,
      required LivePartialCallback onPartial,
      required LiveFinalCallback onFinal,
      required LiveEngineErrorCallback onFatal,
    });
