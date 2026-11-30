/// Contract between the capture loop and whichever recognizer powers the
/// live-caption page. Implemented by [QwenLiveAsr] (native Qwen3-ASR 1.7B
/// streaming session).
library;

import 'dart:typed_data';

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

/// Creates one engine-backed stream. Returns null when the recognizer cannot
/// be started; the returned future resolves once the stream is ready to feed.
typedef LiveStreamingAsrFactory =
    Future<LiveStreamingAsr?> Function({
      required LivePartialCallback onPartial,
      required LiveFinalCallback onFinal,
      required LiveEngineErrorCallback onFatal,
    });
