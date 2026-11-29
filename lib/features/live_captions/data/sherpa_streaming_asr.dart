library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

final _log = logNamed('sherpa-streaming');

Directory? streamingModelDir({ComponentStore? store}) {
  final components = store ?? ComponentStore(rootOverride: null);
  final spec = specOf(ComponentKind.liveAsr);
  return components.isInstalled(spec) ? components.installDir(spec) : null;
}

bool get streamingAsrInstalled => streamingModelDir() != null;

/// One live recognizer bound to a capture source.
abstract interface class LiveStreamingAsr {
  void feedPcm(Uint8List chunk);
  String decodeAndGetText();
  bool get isEndpoint;
  void reset();
  String finish();
  void close();
}

final class SherpaStreamingAsr implements LiveStreamingAsr {
  SherpaStreamingAsr._(this._recognizer, this._stream);
  static bool _bindingsReady = false;

  final sherpa.OnlineRecognizer _recognizer;
  final sherpa.OnlineStream _stream;
  bool _closed = false;

  /// Model display info for the status bar.
  static String get engineLabel => '流式引擎';

  /// Creates the recognizer from the installed model dir.
  /// Returns null when the streaming component is not installed.
  static SherpaStreamingAsr? tryCreate({
    ComponentStore? store,
    String? bindingsDirectory,
  }) {
    final dir = streamingModelDir(store: store);
    if (dir == null) return null;
    final p = '${dir.path}${Platform.pathSeparator}';
    sherpa.OnlineRecognizer? recognizer;
    try {
      if (!_bindingsReady) {
        final nativeDir =
            bindingsDirectory ?? File(Platform.resolvedExecutable).parent.path;
        if (Platform.isWindows) {
          DynamicLibrary.open(
            '$nativeDir${Platform.pathSeparator}onnxruntime.dll',
          );
          sherpa.initBindings(nativeDir);
        } else {
          sherpa.initBindings(bindingsDirectory);
        }
        _bindingsReady = true;
      }
      recognizer = sherpa.OnlineRecognizer(
        sherpa.OnlineRecognizerConfig(
          model: sherpa.OnlineModelConfig(
            transducer: sherpa.OnlineTransducerModelConfig(
              encoder: '${p}encoder.int8.onnx',
              decoder: '${p}decoder.int8.onnx',
              joiner: '${p}joiner.int8.onnx',
            ),
            tokens: '${p}tokens.txt',
            provider: 'cpu',
            debug: false,
          ),
          enableEndpoint: true,
          rule1MinTrailingSilence: 0.6,
          rule2MinTrailingSilence: 1.2,
        ),
      );
      _log.info('sherpa streaming recognizer ready (${dir.path})');
      return SherpaStreamingAsr._(recognizer, recognizer.createStream());
    } on Object catch (e, st) {
      recognizer?.free();
      _log.warning('sherpa init failed: $e', e, st);
      return null;
    }
  }

  /// Feeds 16 kHz mono s16le PCM bytes.
  @override
  void feedPcm(Uint8List chunk) {
    if (_closed) return;
    final samples = chunk.length ~/ 2;
    if (samples == 0) return;
    final bd = ByteData.view(chunk.buffer, chunk.offsetInBytes, chunk.length);
    final floats = Float32List(samples);
    for (var i = 0; i < samples; i++) {
      floats[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    _stream.acceptWaveform(sampleRate: 16000, samples: floats);
  }

  /// Decodes whatever is buffered; returns the current text (partial or,
  /// after [isEndpoint], final for this utterance).
  @override
  String decodeAndGetText() {
    if (_closed) return '';
    while (_recognizer.isReady(_stream)) {
      _recognizer.decode(_stream);
    }
    return _recognizer.getResult(_stream).text.trim();
  }

  /// True when the recognizer's endpoint rule fired (trailing silence).
  @override
  bool get isEndpoint => !_closed && _recognizer.isEndpoint(_stream);

  /// Starts a fresh utterance (call after emitting a line).
  @override
  void reset() {
    if (_closed) return;
    _recognizer.reset(_stream);
  }

  @override
  String finish() {
    if (_closed) return '';
    _stream.acceptWaveform(sampleRate: 16000, samples: Float32List(16000));
    _stream.inputFinished();
    return decodeAndGetText();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _stream.free();
    } finally {
      _recognizer.free();
    }
  }
}
