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

/// Real local faster-whisper `large-v3-turbo` output: a word-less VAD region
/// whose text runs past a readable cue because the speaker never paused.
const _unstoppableTownLine =
    'here in town there is oh yes how unfortunate that some babies will not '
    'be able to be';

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
          result: AsrResult(
            engine: AsrResult.localWhisperEngine,
            text: '',
            segments: segments,
          ),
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
          result: AsrResult(
            engine: AsrResult.localWhisperEngine,
            text: '',
            segments: segments,
          ),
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
        result: AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: '',
          segments: _whisperLike(),
        ),
        mediaDurationMs: 22 * 60 * 1000,
      );
      for (final line in lines) {
        expect(line.durationMs, lessThanOrEqualTo(6000));
        expect(line.text.length, lessThanOrEqualTo(140));
      }
    });

    test('a word-less line past the cue budget is split, not kept whole', () {
      // Recorded defect: a 112-character VAD region with no sentence break
      // became one cue that the player could only render by shrinking the type.
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: _unstoppableTownLine,
          segments: [
            AsrSegment(
              start: 286.6,
              end: 294.66,
              text: _unstoppableTownLine,
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 22 * 60 * 1000,
      );

      expect(lines.length, greaterThan(1));
      for (final line in lines) {
        expect(line.text.length, lessThanOrEqualTo(84));
      }
      // No word timings exist, so the cue text must survive verbatim.
      expect(lines.map((line) => line.text).join(' '), _unstoppableTownLine);
      // Split times are interpolated inside the original span, never outside.
      expect(lines.first.startMs, 286600);
      expect(
        lines.last.startMs + lines.last.durationMs,
        lessThanOrEqualTo(294660),
      );
    });

    test('a degraded 60 s chunk is not sliced into two-word cues', () {
      // The Qwen path's 60 s / ~120-character chunk carries no usable timing.
      // Splitting it by wall clock produced a dozen stubs per chunk, which is
      // why that path was dropped. The segment path must stay coarse here.
      final lines = buildAsrTranscriptLines(
        result: AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: '',
          segments: _qwenLike(),
        ),
        mediaDurationMs: 22 * 60 * 1000,
      );
      for (final line in lines) {
        expect(
          line.text.length,
          greaterThanOrEqualTo(30),
          reason: 'a cue must never degrade into a two-word stub',
        );
      }
    });

    test('whisper-sized sentences map to one line each, evenly', () {
      final lines = buildAsrTranscriptLines(
        result: AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: '',
          segments: _whisperLike(),
        ),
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
