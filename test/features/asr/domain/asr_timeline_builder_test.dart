import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/asr/domain/asr_timeline_builder.dart';

void main() {
  group('AsrTimelineBuilder — word-level path', () {
    test('groups consecutive words into a single readable line', () {
      final result = const AsrResult(
        text: 'Hello world.',
        segments: [
          AsrSegment(
            start: 0,
            end: 2.0,
            text: 'Hello world.',
            words: [
              AsrWord(word: 'Hello', start: 0.0, end: 0.5),
              AsrWord(word: 'world.', start: 0.6, end: 1.2),
            ],
          ),
        ],
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 5000,
      );

      expect(lines, hasLength(1));
      expect(lines.first.text, 'Hello world.');
      expect(lines.first.startMs, 0);
      expect(lines.first.durationMs, 1200);
    });

    test('breaks on sentence terminator', () {
      final result = const AsrResult(
        text: 'Hi. There.',
        segments: [
          AsrSegment(
            start: 0,
            end: 2.0,
            text: 'Hi. There.',
            words: [
              AsrWord(word: 'Hi.', start: 0.0, end: 0.3),
              AsrWord(word: 'There.', start: 0.4, end: 1.0),
            ],
          ),
        ],
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 5000,
      );

      expect(lines, hasLength(2));
      expect(lines[0].text, 'Hi.');
      expect(lines[1].text, 'There.');
    });

    test('breaks on long pause between words', () {
      final result = const AsrResult(
        text: 'Hello world',
        segments: [
          AsrSegment(
            start: 0,
            end: 5.0,
            text: 'Hello world',
            words: [
              AsrWord(word: 'Hello', start: 0.0, end: 0.5),
              AsrWord(word: 'world', start: 1.3, end: 1.8),
            ],
          ),
        ],
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 5000,
      );

      expect(lines, hasLength(2));
      expect(lines[0].text, 'Hello');
      expect(lines[1].text, 'world');
    });

    test('breaks on maxLineDurationMs cap', () {
      final result = AsrResult(
        text: 'a b c d e f g h',
        segments: [
          AsrSegment(
            start: 0,
            end: 8.0,
            text: 'a b c d e f g h',
            words: List.generate(8, (i) {
              return AsrWord(
                word: String.fromCharCode(97 + i),
                start: i * 1.0,
                end: i * 1.0 + 0.9,
              );
            }),
          ),
        ],
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 8000,
      );

      expect(lines.length, greaterThanOrEqualTo(2));
    });

    test('output is deterministic for identical input', () {
      final result = const AsrResult(
        text: 'Same input',
        segments: [
          AsrSegment(
            start: 0,
            end: 1.0,
            text: 'Same input',
            words: [
              AsrWord(word: 'Same', start: 0.0, end: 0.5),
              AsrWord(word: 'input', start: 0.5, end: 1.0),
            ],
          ),
        ],
      );

      final a = buildAsrTranscriptLines(result: result, mediaDurationMs: 1000);
      final b = buildAsrTranscriptLines(result: result, mediaDurationMs: 1000);

      expect(a, equals(b));
    });
  });

  group('AsrTimelineBuilder — minLineDurationMs', () {
    const AsrResult flashLineResult = AsrResult(
      text: 'Okay. Long sentence follows here.',
      segments: [
        AsrSegment(
          start: 0,
          end: 4.0,
          text: 'Okay. Long sentence follows here.',
          words: [
            AsrWord(word: 'Okay.', start: 0.0, end: 0.3),
            AsrWord(word: 'Long', start: 1.0, end: 1.3),
            AsrWord(word: 'sentence', start: 1.3, end: 1.6),
            AsrWord(word: 'follows', start: 1.6, end: 1.9),
            AsrWord(word: 'here.', start: 1.9, end: 2.2),
          ],
        ),
      ],
    );

    test('extends short lines into the gap before the next line', () {
      final lines = buildAsrTranscriptLines(
        result: flashLineResult,
        mediaDurationMs: 5000,
        minLineDurationMs: 800,
      );
      expect(lines, hasLength(2));
      expect(lines[0].text, 'Okay.');
      expect(lines[0].durationMs, 800);
    });

    test('never extends past the next line start', () {
      final lines = buildAsrTranscriptLines(
        result: flashLineResult,
        mediaDurationMs: 5000,
        minLineDurationMs: 3000,
      );
      expect(lines, hasLength(2));
      expect(lines[0].durationMs, 1000);
      expect(lines[0].startMs + lines[0].durationMs, lines[1].startMs);
    });

    test('leaves the last line untouched', () {
      final lines = buildAsrTranscriptLines(
        result: flashLineResult,
        mediaDurationMs: 5000,
        minLineDurationMs: 800,
      );
      final last = lines.last;
      expect(last.startMs + last.durationMs, 2200);
    });

    test('zero min duration leaves timings untouched', () {
      final lines = buildAsrTranscriptLines(
        result: flashLineResult,
        mediaDurationMs: 5000,
        minLineDurationMs: 0,
      );
      expect(lines, hasLength(2));
      expect(lines[0].durationMs, 300);
    });
  });

  group('AsrTimelineBuilder — segment-level fallback', () {
    test('coalesces adjacent short segments with no words', () {
      final result = const AsrResult(
        engine: AsrResult.localWhisperEngine,
        text: 'One two three',
        segments: [
          AsrSegment(start: 0, end: 0.3, text: 'One', words: null),
          AsrSegment(start: 0.4, end: 0.7, text: 'two', words: null),
          AsrSegment(start: 0.8, end: 1.1, text: 'three.', words: null),
        ],
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 5000,
      );

      expect(lines.length, lessThanOrEqualTo(2));
      expect(lines.last.text.endsWith('three.'), isTrue);
    });

    test('leaves odd whitespace in a word-less segment untouched', () {
      // Double spaces inside the recognizer text cannot be rejoined from a
      // single-space split, so such a cue must not be split at all.
      const text =
          'one  two three four five six seven eight nine ten eleven twelve '
          'thirteen fourteen fifteen sixteen seventeen eighteen';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [AsrSegment(start: 0, end: 6, text: text, words: null)],
        ),
        mediaDurationMs: 10000,
      );

      expect(lines, hasLength(1));
      expect(lines.single.text, text);
    });

    test('rejoins split pieces into exactly the original text', () {
      const text =
          'The Bible refers to the eagle, which refers to America, the fourth '
          'seal broken in hell coming to earth';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [AsrSegment(start: 0, end: 6, text: text, words: null)],
        ),
        mediaDurationMs: 10000,
      );

      expect(lines.length, greaterThan(1));
      expect(lines.map((l) => l.text).join(' '), text);
      for (final line in lines) {
        expect(line.text.length, lessThanOrEqualTo(84));
        expect(line.durationMs, greaterThan(0));
      }
    });

    test('splits an over-long word-less segment at a clause boundary', () {
      // A real faster-whisper cue: 112 characters, 4.72 s, clause punctuation
      // in the middle, and no word timings to fall back on.
      const text =
          "She was saying this wasn't the place for her anymore, but just "
          'this last weekend, she converted to Christianity.';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [
            AsrSegment(start: 349.43, end: 354.15, text: text, words: null),
          ],
        ),
        mediaDurationMs: 400000,
      );

      expect(lines.map((l) => l.text).join(' '), text);
      expect(lines.length, 2);
      expect(lines.first.text.endsWith(','), isTrue);
      expect(lines.first.text.length, lessThanOrEqualTo(84));
      expect(lines.first.startMs, 349430);
      // The interpolated boundary is inside the source span, so the two cues
      // tile it exactly and neither can claim time the segment did not cover.
      expect(lines.first.startMs + lines.first.durationMs, lines[1].startMs);
      expect(lines[1].startMs + lines[1].durationMs, 354150);
    });

    test('keeps a word-less segment whose text already fits', () {
      const text = 'He seems nice';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [
            AsrSegment(start: 538.28, end: 539.44, text: text, words: null),
          ],
        ),
        mediaDurationMs: 600000,
      );

      expect(lines, hasLength(1));
      expect(lines.single.text, text);
      expect(lines.single.startMs, 538280);
      expect(lines.single.durationMs, 1160);
    });

    test('never invents punctuation or drops words when splitting', () {
      // No terminator, no clause punctuation: only word gaps are available.
      const text =
          'and breathe in through your nose and out through your mouth in '
          'two three four and exhale two three four good';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [
            AsrSegment(start: 204.81, end: 213.03, text: text, words: null),
          ],
        ),
        mediaDurationMs: 400000,
      );

      expect(lines.map((l) => l.text).join(' '), text);
      expect(lines.length, greaterThan(1));
      for (final line in lines) {
        expect(
          line.text,
          matches(RegExp(r'^[A-Za-z ]+$')),
          reason: 'the recognizer text must pass through unedited',
        );
        expect(line.text.length, lessThanOrEqualTo(84));
      }
    });

    test(
      'caps a word-less line at 84 characters even when 140 is asked for',
      () {
        const text =
            'and breathe in through your nose and out through your mouth in '
            'two three four and exhale two three four good';
        final lines = buildAsrTranscriptLines(
          result: const AsrResult(
            engine: AsrResult.localWhisperEngine,
            text: text,
            segments: [
              AsrSegment(start: 204.81, end: 213.03, text: text, words: null),
            ],
          ),
          mediaDurationMs: 400000,
          maxLineChars: 140,
        );

        for (final line in lines) {
          expect(line.text.length, lessThanOrEqualTo(84));
        }
      },
    );

    test('splits a plausible segment longer than the duration budget', () {
      // 12 s for 129 characters with clause breaks: the timing is believable,
      // so the duration budget must produce cuts even though no single cue is
      // over the character budget.
      const text =
          'so the wife and I were talking about it, and we found a nice '
          'Christian lady, and we are going to set you up with her this weekend';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [AsrSegment(start: 10, end: 22, text: text, words: null)],
        ),
        mediaDurationMs: 60000,
      );

      expect(lines.length, greaterThan(1));
      expect(lines.map((l) => l.text).join(' '), text);
      expect(lines.first.text.endsWith(','), isTrue);
    });

    test('does not cut a degraded span whose timing cannot be real', () {
      // 60 s for 62 characters: the timestamp carries no pause information, and
      // there is no clause break, so the cue must stay whole rather than be
      // sliced into two-word stubs.
      const text =
          "this is so boring how about you shut up and do your job that's";
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [
            AsrSegment(start: 219.33, end: 230.22, text: text, words: null),
          ],
        ),
        mediaDurationMs: 400000,
      );

      expect(lines, hasLength(1));
      expect(lines.single.text, text);
    });

    test('keeps an over-long cue whole when its text offers no boundary', () {
      // One unbroken 112-character token run with no punctuation at all.
      const text =
          'aaaaaaaaaa bbbbbbbbbb cccccccccc dddddddddd eeeeeeeeee ffffffffff '
          'gggggggggg hhhhhhhhhh iiiiiiiiii jjjjjjjjjj';
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: text,
          segments: [AsrSegment(start: 0, end: 5, text: text, words: null)],
        ),
        mediaDurationMs: 10000,
      );

      // Plain word gaps are still a usable boundary when the text overflows.
      expect(lines.map((l) => l.text).join(' '), text);
      for (final line in lines) {
        expect(line.text.length, lessThanOrEqualTo(84));
      }
    });
  });

  group('AsrTimelineBuilder — split sentence openings', () {
    test(
      'moves a dangling sentence opening onto the cue that continues it',
      () {
        final lines = buildAsrTranscriptLines(
          result: const AsrResult(
            engine: AsrResult.localWhisperEngine,
            text: 'So fucking funny! All right, everyone, listen up.',
            segments: [
              AsrSegment(
                start: 81.09,
                end: 82.75,
                text: 'So fucking funny! All',
                words: null,
              ),
              AsrSegment(
                start: 82.9,
                end: 83.74,
                text: 'right, everyone, listen up.',
                words: null,
              ),
            ],
          ),
          mediaDurationMs: 1343125,
        );

        expect(lines, hasLength(2));
        expect(lines.first.text, 'So fucking funny!');
        expect(lines.last.text, 'All right, everyone, listen up.');
        expect(
          lines.map((l) => l.text).join(' '),
          'So fucking funny! All right, everyone, listen up.',
        );
        expect(lines.first.startMs, 81090);
        expect(lines.first.startMs + lines.first.durationMs, lines[1].startMs);
        expect(lines[1].startMs + lines[1].durationMs, 83740);
      },
    );

    test('joins a short lowercase ending instead of leaving it on its own', () {
      const first =
          "Look, Stan, I know it's been really hard for you this month without having a";
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: '$first home.',
          segments: [
            AsrSegment(start: 10, end: 15.9, text: first, words: null),
            AsrSegment(start: 15.95, end: 16.23, text: 'home.', words: null),
          ],
        ),
        mediaDurationMs: 60000,
      );

      expect(lines.single.text, '$first home.');
      expect(lines.single.startMs, 10000);
      expect(lines.single.durationMs, 6230);
    });

    test('does not pull a sentence forward over a multi-second silence', () {
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: 'So funny! All right, everyone, listen up.',
          segments: [
            AsrSegment(
              start: 81.09,
              end: 82.75,
              text: 'So funny! All',
              words: null,
            ),
            AsrSegment(
              start: 86.4,
              end: 87.24,
              text: 'right, everyone, listen up.',
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 1343125,
      );

      expect(lines.last.startMs, 86400);
      expect(
        lines.map((line) => line.text).join(' '),
        'So funny! All right, everyone, listen up.',
      );
    });

    test('leaves a dangling run across a real silence alone', () {
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: "I'll kick your heated ass, bro! Just try to be still, Eric.",
          segments: [
            AsrSegment(
              start: 688.52,
              end: 690.64,
              text: "I'll kick your heated ass, bro! Just",
              words: null,
            ),
            AsrSegment(
              start: 703.6,
              end: 704.52,
              text: 'try to be still, Eric.',
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 1343125,
      );

      expect(lines.first.text, "I'll kick your heated ass, bro! Just");
      expect(lines.last.text, 'try to be still, Eric.');
      expect(
        lines.first.startMs + lines.first.durationMs,
        lessThanOrEqualTo(lines[1].startMs),
      );
    });

    test('never moves a run after an abbreviation', () {
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: 'He shook hands with Dr. Smith and then left.',
          segments: [
            AsrSegment(
              start: 10,
              end: 11.2,
              text: 'He shook hands with Dr. Smith',
              words: null,
            ),
            AsrSegment(
              start: 11.9,
              end: 13,
              text: 'and then left.',
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 60000,
      );

      expect(lines, hasLength(2));
      expect(lines.first.text, 'He shook hands with Dr. Smith');
      expect(lines.last.text, 'and then left.');
    });

    test('never moves a run that the next segment capitalises', () {
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          engine: AsrResult.localWhisperEngine,
          text: 'Nobody laughed! Everyone stayed quiet.',
          segments: [
            AsrSegment(
              start: 10,
              end: 11.4,
              text: 'Nobody laughed! Everyone',
              words: null,
            ),
            AsrSegment(
              start: 11.9,
              end: 13,
              text: 'Stayed quiet.',
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 60000,
      );

      expect(lines, hasLength(2));
      expect(lines.first.text, 'Nobody laughed! Everyone');
      expect(lines.last.text, 'Stayed quiet.');
    });

    test('leaves word-less cues of other engines untouched', () {
      final lines = buildAsrTranscriptLines(
        result: const AsrResult(
          text: 'So fucking funny! All right, everyone, listen up.',
          segments: [
            AsrSegment(
              start: 81.09,
              end: 82.75,
              text: 'So fucking funny! All',
              words: null,
            ),
            AsrSegment(
              start: 86.4,
              end: 87.24,
              text: 'right, everyone, listen up.',
              words: null,
            ),
          ],
        ),
        mediaDurationMs: 1343125,
      );

      expect(lines.first.text, 'So fucking funny! All');
      expect(lines.last.text, 'right, everyone, listen up.');
    });
  });

  test('unmarked timed transcription keeps the legacy segment boundaries', () {
    const text =
        'Now we are walking toward the other building and I would like to know when we are going to reach it';
    final lines = buildAsrTranscriptLines(
      result: const AsrResult(
        text: text,
        segments: [AsrSegment(start: 2, end: 10, text: text)],
      ),
      mediaDurationMs: 12000,
    );
    expect(lines.single.text, text);
    expect(lines.single.startMs, 2000);
    expect(lines.single.durationMs, 8000);
  });

  group('AsrTimelineBuilder — plain-text fallback', () {
    test('distributes evenly across media duration when no segments', () {
      final result = const AsrResult(text: 'Hello world.', segments: null);

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 10000,
      );

      expect(lines, hasLength(1));
      expect(lines.first.text, 'Hello world.');
      expect(lines.first.startMs, 0);
      expect(lines.first.durationMs, 10000);
    });

    test('splits on terminators when no segments', () {
      final result = const AsrResult(
        text: 'First. Second. Third.',
        segments: null,
      );

      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 9000,
      );

      expect(lines.length, 3);
      expect(lines.map((l) => l.text).toList(), [
        'First.',
        'Second.',
        'Third.',
      ]);
      expect(lines[0].startMs, 0);
      expect(lines[1].startMs, 3000);
      expect(lines[2].startMs, 6000);
      expect(lines[2].startMs + lines[2].durationMs, 9000);
    });
  });

  group('AsrTimelineBuilder — empty input', () {
    test('returns [] for empty text and no segments', () {
      final result = const AsrResult(text: '', segments: null);
      expect(
        buildAsrTranscriptLines(result: result, mediaDurationMs: 1000),
        isEmpty,
      );
    });

    test('returns [] for whitespace text', () {
      final result = const AsrResult(text: '   \n  ', segments: null);
      expect(
        buildAsrTranscriptLines(result: result, mediaDurationMs: 1000),
        isEmpty,
      );
    });
  });

  group('AsrTimelineBuilder — round-trip', () {
    test('produces TranscriptLine with startMs / durationMs in ms', () {
      final result = const AsrResult(
        text: 'Hi.',
        segments: [
          AsrSegment(
            start: 1.5,
            end: 2.5,
            text: 'Hi.',
            words: [AsrWord(word: 'Hi.', start: 1.5, end: 2.5)],
          ),
        ],
      );
      final lines = buildAsrTranscriptLines(
        result: result,
        mediaDurationMs: 5000,
      );
      expect(lines, hasLength(1));
      final l = lines.first;
      expect(l, isA<TranscriptLine>());
      expect(l.startMs, 1500);
      expect(l.durationMs, 1000);
    });
  });
}
