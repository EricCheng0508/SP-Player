import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';

void main() {
  test(
    'AsrResult.fromJson parses transcriptionInfo when nested map is Map<dynamic, dynamic>',
    () {
      final nested = <dynamic, dynamic>{'language': 'en', 'duration': 1.25};
      final json = <String, dynamic>{
        'text': 'hello',
        'transcriptionInfo': nested,
      };
      final r = AsrResult.fromJson(json);
      expect(r.text, 'hello');
      expect(r.language, 'en');
      expect(r.duration, 1.25);
    },
  );

  test(
    'AsrResult.fromJson parses transcriptionInfo from jsonDecode nested maps',
    () {
      final decoded = jsonDecode(
        '{"text":"hello","transcriptionInfo":{"language":"en","duration":1.25}}',
      );
      final top = Map<String, dynamic>.from(decoded as Map);
      final r = AsrResult.fromJson(top);
      expect(r.text, 'hello');
      expect(r.language, 'en');
      expect(r.duration, 1.25);
    },
  );

  test('AsrResult.fromJson parses segments with words', () {
    final json = <String, dynamic>{
      'text': 'hello world',
      'segments': [
        {
          'start': 0.0,
          'end': 1.5,
          'text': 'hello',
          'words': [
            {'word': 'hello', 'start': 0.0, 'end': 0.8},
          ],
        },
        {'start': 1.5, 'end': 3.0, 'text': 'world'},
      ],
    };
    final r = AsrResult.fromJson(json);
    expect(r.segments, isNotNull);
    expect(r.segments!.length, 2);
    final seg0 = r.segments![0];
    expect(seg0.start, 0.0);
    expect(seg0.end, 1.5);
    expect(seg0.text, 'hello');
    expect(seg0.words, isNotNull);
    expect(seg0.words!.length, 1);
    expect(seg0.words![0].word, 'hello');
    expect(seg0.words![0].start, 0.0);
    expect(seg0.words![0].end, 0.8);
    final seg1 = r.segments![1];
    expect(seg1.words, isNull);
  });

  test('AsrSegment.fromJson handles missing fields gracefully', () {
    final seg = AsrSegment.fromJson(const {});
    expect(seg.start, 0);
    expect(seg.end, 0);
    expect(seg.text, '');
    expect(seg.words, isNull);
  });

  test('AsrWord.fromJson handles missing fields gracefully', () {
    final word = AsrWord.fromJson(const {});
    expect(word.word, '');
    expect(word.start, 0);
    expect(word.end, 0);
  });

  test('AsrResult.fromJson parses wordCount from snake_case', () {
    final json = <String, dynamic>{'text': 'test', 'word_count': 42};
    final r = AsrResult.fromJson(json);
    expect(r.wordCount, 42);
  });

  test('AsrResult.fromJson language falls back to top-level', () {
    final json = <String, dynamic>{'text': 'test', 'language': 'fr'};
    final r = AsrResult.fromJson(json);
    expect(r.language, 'fr');
  });
  test('repairs a cue whose alignment degraded to no words', () {
    const raw = AsrResult(
      text: 'hello world again',
      engine: 'qwen3-asr-wgpu',
      alignment: 'qwen3-forced-aligner-ultra',
      segments: [
        AsrSegment(start: 1, end: 2, text: 'hello world', words: []),
        AsrSegment(
          start: 2.5,
          end: 3,
          text: 'again',
          words: [AsrWord(word: 'again', start: 2.5, end: 3)],
        ),
      ],
    );

    final repaired = raw.withRepairedWordTimings();
    repaired.validateRequiredWordTimings();

    final first = repaired.segments!.first;
    expect(first.words, hasLength(2));
    expect(first.words!.first.word, 'hello');
    expect(first.words!.first.start, greaterThanOrEqualTo(1));
    expect(first.words!.last.end, lessThanOrEqualTo(2.0001));
    expect(
      repaired.segments!.last.words!.single.end,
      lessThanOrEqualTo(3.0001),
    );
  });

  test('trims an overlapping earlier cue instead of shifting the later one', () {
    const raw = AsrResult(
      text: 'a b',
      engine: 'qwen3-asr-wgpu',
      alignment: 'qwen3-forced-aligner-ultra',
      segments: [
        AsrSegment(
          start: 0,
          end: 2,
          text: 'a',
          words: [AsrWord(word: 'a', start: 0, end: 2)],
        ),
        AsrSegment(
          start: 1,
          end: 1.5,
          text: 'b',
          words: [AsrWord(word: 'b', start: 1, end: 1.5)],
        ),
      ],
    );

    // A degraded window can report an end that runs past the next cue. Pushing
    // the later cue forward (the old behaviour) shifted every following line
    // away from its real position; the earlier cue is trimmed instead, so the
    // rest of the transcript keeps its own timings.
    final repaired = raw.withRepairedWordTimings();
    repaired.validateRequiredWordTimings();
    final cues = repaired.segments!;
    expect(cues[1].start, 1.0);
    expect(cues[0].end, lessThanOrEqualTo(cues[1].start + 0.001));
    expect(cues[1].words!.single.start, greaterThanOrEqualTo(1.0 - 0.001));
  });
}
