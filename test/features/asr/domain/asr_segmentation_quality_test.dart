import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/asr/domain/asr_timeline_builder.dart';

/// The long unstoppable sentence a 60 s Qwen chunk produces: one block of
/// speech with no sentence break and no word timings (alignment degraded).
const _qwenChunkText =
    'we just shut down another abortion clinic and nobody said a word about it '
    'and now you want me to pretend that never happened';

/// A Whisper segment: one natural sentence, 3–8 s of speech.
const _whisperSentence = 'You can go home and think about it.';

List<AsrSegment> _qwenLike() => [
  for (var i = 0; i < 22; i++)
    AsrSegment(start: i * 60.0, end: i * 60.0 + 60.0, text: _qwenChunkText),
];

List<AsrSegment> _whisperLike() => [
  for (var i = 0; i < 22; i++)
    AsrSegment(start: i * 4.0, end: i * 4.0 + 3.5, text: _whisperSentence),
];

void main() {
  group('segmentation quality', () {
    test('never emits a line longer than the character budget', () {
      for (final segments in [_qwenLike(), _whisperLike()]) {
        final lines = buildAsrTranscriptLines(
          result: AsrResult(text: '', segments: segments),
          mediaDurationMs: 22 * 60 * 1000,
        );
        for (final line in lines) {
          expect(
            line.text.length,
            lessThanOrEqualTo(140),
            reason: 'a subtitle line must stay readable',
          );
        }
      }
    });

    test('line timings stay ordered and never overlap', () {
      for (final segments in [_qwenLike(), _whisperLike()]) {
        final lines = buildAsrTranscriptLines(
          result: AsrResult(text: '', segments: segments),
          mediaDurationMs: 22 * 60 * 1000,
        );
        for (var i = 1; i < lines.length; i++) {
          expect(
            lines[i].startMs,
            greaterThanOrEqualTo(lines[i - 1].startMs),
            reason: 'timeline must be monotonic',
          );
          expect(
            lines[i].startMs,
            greaterThanOrEqualTo(
              lines[i - 1].startMs + lines[i - 1].durationMs,
            ),
            reason: 'a line must not overlap the previous one',
          );
        }
      }
    });

    test('whisper sentences stay inside the six second budget', () {
      final lines = buildAsrTranscriptLines(
        result: AsrResult(text: '', segments: _whisperLike()),
        mediaDurationMs: 22 * 60 * 1000,
      );
      for (final line in lines) {
        expect(line.durationMs, lessThanOrEqualTo(6000));
        expect(line.text.length, lessThanOrEqualTo(140));
      }
    });

    // Recorded defect of the Qwen path, and the reason it was dropped from
    // offline subtitles: the builder treats one segment as one sentence, so a
    // 60 s chunk becomes a single 60 s line holding hundreds of characters.
    test('one 60 s chunk becomes one 60 s line (why Qwen was dropped)', () {
      final lines = buildAsrTranscriptLines(
        result: AsrResult(text: '', segments: _qwenLike()),
        mediaDurationMs: 22 * 60 * 1000,
      );
      expect(lines.length, 22);
      for (final line in lines) {
        expect(line.durationMs, 60000);
        expect(line.text.length, greaterThan(100));
      }
    });

    test('whisper-sized sentences map to one line each, evenly', () {
      final lines = buildAsrTranscriptLines(
        result: AsrResult(text: '', segments: _whisperLike()),
        mediaDurationMs: 22 * 60 * 1000,
      );
      expect(lines.length, 22);
      final lengths = lines.map((line) => line.text.length).toSet();
      expect(
        lengths.length,
        1,
        reason: 'identical sentences produce identical lines',
      );
    });
  });
}
