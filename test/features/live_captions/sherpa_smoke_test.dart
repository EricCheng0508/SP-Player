import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/data/sherpa_streaming_asr.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';

class _RealHttp extends HttpOverrides {}

class _SupportDirectory extends PathProviderPlatform {
  _SupportDirectory(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Uint8List _pcm16k(File wav) {
  final bytes = wav.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
  expect(ascii.decode(bytes.sublist(8, 12)), 'WAVE');
  int? rate;
  Uint8List? pcm;
  for (var offset = 12; offset + 8 <= bytes.length;) {
    final id = ascii.decode(bytes.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (id == 'fmt ') {
      expect(data.getUint16(start, Endian.little), 1);
      expect(data.getUint16(start + 2, Endian.little), 1);
      expect(data.getUint16(start + 14, Endian.little), 16);
      rate = data.getUint32(start + 4, Endian.little);
    } else if (id == 'data') {
      pcm = Uint8List.sublistView(bytes, start, start + size);
    }
    offset = start + size + (size & 1);
  }
  expect(rate, isNotNull);
  expect(pcm, isNotNull);
  if (rate == 16000) return pcm!;
  final input = ByteData.sublistView(pcm!);
  final count = pcm.length ~/ 2;
  final output = Uint8List((count * 16000 ~/ rate!) * 2);
  final result = ByteData.sublistView(output);
  for (var i = 0; i < output.length ~/ 2; i++) {
    final position = i * rate / 16000;
    final left = position.floor();
    final right = math.min(left + 1, count - 1);
    final fraction = position - left;
    final sample =
        input.getInt16(left * 2, Endian.little) * (1 - fraction) +
        input.getInt16(right * 2, Endian.little) * fraction;
    result.setInt16(i * 2, sample.round(), Endian.little);
  }
  return output;
}

List<String> _words(String text) => RegExp(
  r"[a-z0-9']+",
).allMatches(text.toLowerCase()).map((m) => m.group(0)!).toList();

Map<String, Object> _difference(String reference, String actual) {
  final expected = _words(reference);
  final observed = _words(actual);
  final costs = List.generate(
    expected.length + 1,
    (_) => List<int>.filled(observed.length + 1, 0),
  );
  for (var i = 0; i <= expected.length; i++) {
    costs[i][0] = i;
  }
  for (var j = 0; j <= observed.length; j++) {
    costs[0][j] = j;
  }
  for (var i = 1; i <= expected.length; i++) {
    for (var j = 1; j <= observed.length; j++) {
      costs[i][j] = math.min(
        costs[i - 1][j] + 1,
        math.min(
          costs[i][j - 1] + 1,
          costs[i - 1][j - 1] + (expected[i - 1] == observed[j - 1] ? 0 : 1),
        ),
      );
    }
  }
  return {
    'referenceWords': expected,
    'recognizedWords': observed,
    'wordEditDistance': costs.last.last,
    'wordErrorRate': costs.last.last / math.max(expected.length, 1),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final root = env['LIVE_CAPTIONS_COMPONENT_ROOT'];
  final native = env['LIVE_CAPTIONS_NATIVE_DIR'];
  final wavPath = env['LIVE_CAPTIONS_TEST_WAV'];
  final referencePath = env['LIVE_CAPTIONS_TEST_REFERENCE'];
  final evidencePath = env['LIVE_CAPTIONS_EVIDENCE'];
  final enabled = [
    root,
    native,
    wavPath,
    referencePath,
    evidencePath,
  ].every((v) => v != null && v.isNotEmpty);

  test(
    'real Nemotron streaming, endpoint reset, flush and session persistence',
    () async {
      final store = ComponentStore(rootOverride: root);
      final spec = specOf(ComponentKind.liveAsr);
      final before = <String, int>{};
      for (final file in spec.files) {
        final installed = File(
          '${store.installDir(spec).path}/${file.relativePath}',
        );
        if (installed.existsSync() &&
            installed.lengthSync() != file.expectedBytes) {
          fail('Refusing to overwrite differing user file: ${installed.path}');
        }
        final cached = File(
          '${store.root}/_downloads/live-asr/${file.relativePath}',
        );
        if (cached.existsSync())
          before[file.relativePath] = cached.lengthSync();
      }
      final encoderCache = File(
        '${store.root}/_downloads/live-asr/encoder.int8.onnx',
      );
      final cachedHash = encoderCache.existsSync()
          ? (await sha256.bind(encoderCache.openRead()).first).toString()
          : null;
      final progress = <String>[];
      if (env['LIVE_CAPTIONS_INSTALL'] == '1') {
        final missing = spec.files
            .where(
              (f) => !File(
                '${store.installDir(spec).path}/${f.relativePath}',
              ).existsSync(),
            )
            .toList();
        if (missing.isNotEmpty) {
          final pending = ComponentSpec(
            kind: spec.kind,
            displayName: spec.displayName,
            installDirName: spec.installDirName,
            host: spec.host,
            files: missing,
            sizeHint: spec.sizeHint,
          );
          await HttpOverrides.runWithHttpOverrides(
            () => store.install(pending, (p) {
              final phase = p.phase.name;
              if (progress.isEmpty || progress.last != phase)
                progress.add(phase);
            }),
            _RealHttp(),
          );
        }
      }
      expect(
        store.isInstalled(spec),
        isTrue,
        reason: 'Install Nemotron through ComponentStore first',
      );
      final installedFiles = <String, Object>{};
      for (final file in spec.files) {
        final installed = File(
          '${store.installDir(spec).path}/${file.relativePath}',
        );
        expect(installed.lengthSync(), file.expectedBytes);
        installedFiles[file.relativePath] = {
          'bytes': installed.lengthSync(),
          'sha256': (await sha256.bind(installed.openRead()).first).toString(),
        };
      }
      final evidence = <String, Object?>{
        'model': spec.displayName,
        'repository': spec.files.first.remotePath.split('/resolve/').first,
        'componentRoot': store.root,
        'nativeDirectory': native,
        'inputWav': wavPath,
        'inputWavSha256': (await sha256.bind(File(wavPath!).openRead()).first)
            .toString(),
        'inputKind': 'fixed synthesized English WAV; no microphone or capture',
        'sampleRate': 16000,
        'blockMilliseconds': 100,
        'firstPartialDefinition':
            'Wall time after model loading, from first PCM feed',
        'endDelayDefinition':
            'Wall time from latest input block with abs(s16)>500; not an annotated utterance boundary',
        'pacing':
            'Target 100ms per block; native decode may overrun the target',
        'inputResampling':
            'Mono s16 RIFF WAV; linear resampling to 16k when needed',
        'cacheBeforeBytes': before,
        'installationPhases': progress,
        'installedFiles': installedFiles,
        'encoderCacheReused':
            cachedHash != null &&
            cachedHash ==
                (installedFiles['encoder.int8.onnx'] as Map)['sha256'] &&
            !encoderCache.existsSync(),
      };
      final pcm = _pcm16k(File(wavPath));
      final recognizer = SherpaStreamingAsr.tryCreate(
        store: store,
        bindingsDirectory: native,
      );
      expect(
        recognizer,
        isNotNull,
        reason: 'Real native model loading is required',
      );
      final engine = recognizer!;
      final originalProvider = PathProviderPlatform.instance;
      final support = await Directory.systemTemp.createTemp(
        'nemotron-sessions-',
      );
      PathProviderPlatform.instance = _SupportDirectory(support.path);
      final sessionStore = LiveCaptionsStore();
      final session = LiveCaptionSession(
        id: 'nemotron-validation',
        startedAt: DateTime.now(),
        sources: [LiveCaptionSource.system],
        translated: false,
      );
      final partials = <Map<String, Object>>[];
      final finals = <Map<String, Object>>[];
      final clock = Stopwatch()..start();
      var lastText = '';
      int? firstPartialMs;
      var lastSpeechMs = 0;
      var audioBytes = 0;
      var resets = 0;
      Future<void> emit(String text, String kind) async {
        if (text.isEmpty) return;
        finals.add({
          'text': text,
          'kind': kind,
          'elapsedMs': clock.elapsedMilliseconds,
          'audioMs': audioBytes ~/ 32,
          'endDelayMs': clock.elapsedMilliseconds - lastSpeechMs,
        });
        session.lines.add(
          LiveCaptionLine(
            offsetSeconds: audioBytes / 32000,
            source: LiveCaptionSource.system,
            text: text,
          ),
        );
        await sessionStore.save(session);
      }

      try {
        for (var pass = 0; pass < 2; pass++) {
          final input = pass == 0
              ? pcm
              : Uint8List.sublistView(pcm, 0, pcm.length ~/ 4 * 2);
          final withSilence = Uint8List(
            input.length + (pass == 0 ? 32000 * 3 : 0),
          );
          withSilence.setRange(0, input.length, input);
          for (var offset = 0; offset < withSilence.length; offset += 3200) {
            final blockStart = clock.elapsedMilliseconds;
            final chunk = Uint8List.sublistView(
              withSilence,
              offset,
              math.min(offset + 3200, withSilence.length),
            );
            final samples = ByteData.sublistView(chunk);
            for (var i = 0; i < chunk.length; i += 2) {
              if (samples.getInt16(i, Endian.little).abs() > 500) {
                lastSpeechMs = clock.elapsedMilliseconds;
                break;
              }
            }
            audioBytes += chunk.length;
            engine.feedPcm(chunk);
            final text = engine.decodeAndGetText();
            if (text.isNotEmpty && text != lastText) {
              firstPartialMs ??= clock.elapsedMilliseconds;
              partials.add({
                'text': text,
                'elapsedMs': clock.elapsedMilliseconds,
                'audioMs': audioBytes ~/ 32,
              });
              lastText = text;
            }
            if (engine.isEndpoint) {
              await emit(text, 'endpoint');
              engine.reset();
              resets++;
              lastText = '';
            }
            final remaining = 100 - (clock.elapsedMilliseconds - blockStart);
            if (remaining > 0)
              await Future<void>.delayed(Duration(milliseconds: remaining));
          }
        }
        await emit(engine.finish(), 'stopFlush');
        expect(partials, isNotEmpty);
        expect(finals.where((f) => f['kind'] == 'endpoint'), isNotEmpty);
        expect(resets, greaterThan(0));
        expect(finals.where((f) => f['kind'] == 'stopFlush'), isNotEmpty);
        session.endedAt = DateTime.now();
        await sessionStore.save(session);
        final loaded = (await sessionStore.loadAll()).single;
        expect(
          loaded.lines.map((l) => l.text),
          session.lines.map((l) => l.text),
        );
        final exported = await sessionStore.exportText(loaded);
        final transcript = await File(exported).readAsString();
        for (final line in loaded.lines) {
          expect(transcript, contains(line.text));
        }
        evidence.addAll({
          'firstPartialMs': firstPartialMs,
          'elapsedMs': clock.elapsedMilliseconds,
          'audioDurationMs': audioBytes ~/ 32,
          'partials': partials,
          'finals': finals,
          'resets': resets,
          'savedSession': loaded.toJson(),
          'exportedText': transcript,
          'reference': await File(referencePath!).readAsString(),
          'wordComparisonFirstPass': _difference(
            await File(referencePath).readAsString(),
            finals
                .where(
                  (f) => (f['audioMs'] as int) <= (pcm.length ~/ 32 + 3000),
                )
                .map((f) => f['text'])
                .join(' '),
          ),
        });
      } finally {
        evidence.addAll({
          'firstPartialMs': firstPartialMs,
          'elapsedMs': clock.elapsedMilliseconds,
          'audioDurationMs': audioBytes ~/ 32,
          'partials': partials,
          'finals': finals,
          'resets': resets,
          'stopFlushFixture': 'second pass stopped halfway through fixed WAV',
        });
        engine.close();
        engine.close();
        expect(engine.decodeAndGetText(), '');
        expect(engine.isEndpoint, isFalse);
        evidence['cleanupClosed'] = true;
        PathProviderPlatform.instance = originalProvider;
        await support.delete(recursive: true);
        await File(
          evidencePath!,
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(evidence));
      }
    },
    skip: enabled
        ? false
        : 'Opt in with LIVE_CAPTIONS_COMPONENT_ROOT, LIVE_CAPTIONS_NATIVE_DIR, LIVE_CAPTIONS_TEST_WAV, LIVE_CAPTIONS_TEST_REFERENCE and LIVE_CAPTIONS_EVIDENCE',
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
