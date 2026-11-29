import 'package:enjoy_player/features/dictation/domain/dictation_diff.dart';
import 'package:enjoy_player/features/dictation/domain/dictation_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('dictationWordOf', () {
    test('normalizes casing and strips apostrophes and punctuation', () {
      expect(dictationWordOf("It's"), 'its');
      expect(dictationWordOf('don’t'), 'dont');
      expect(dictationWordOf('Hello,'), 'hello');
      expect(dictationWordOf('world!'), 'world');
      expect(dictationWordOf('semi;colon:'), 'semicolon');
      expect(dictationWordOf('[brackets]'), 'brackets');
      expect(dictationWordOf('dash-dash—em'), 'dashdashem');
    });
  });

  group('tokenizeDictationWords', () {
    test('splits whitespace and skips empty entries', () {
      expect(tokenizeDictationWords('  Hello   world \t from \n dart  '), [
        'Hello',
        'world',
        'from',
        'dart',
      ]);
    });
  });

  group('computeDictationDiff', () {
    test('returns 100% accuracy and correct tokens for identical input', () {
      final res = computeDictationDiff('Hello, world!', 'hello WORLD');
      expect(res.accuracy, 100);
      expect(res.correctWords, 2);
      expect(res.missedWords, 0);
      expect(res.extraWords, 0);
      expect(res.tokens.map((t) => (t.word, t.op)), [
        ('Hello,', DictationWordDiffOp.correct),
        ('world!', DictationWordDiffOp.correct),
      ]);
    });

    test('distinguishes omitted words from replaced words', () {
      final res = computeDictationDiff('the quick brown fox', 'the fast fox');
      expect(res.correctWords, 2);
      expect(res.missedWords, 1);
      expect(res.wrongWords, 1);
      expect(res.extraWords, 0);
      expect(res.accuracy, 50);
      expect(
        res.tokens.any(
          (token) =>
              token.word == 'brown' && token.op == DictationWordDiffOp.missed,
        ),
        isTrue,
      );
      expect(
        res.tokens.any(
          (token) =>
              token.word == 'quick' &&
              token.userWord == 'fast' &&
              token.op == DictationWordDiffOp.wrong,
        ),
        isTrue,
      );
    });

    test('embedded translation never counts as an omitted English word', () {
      const english = "But doctor, if I'm not able to keep any food down.";
      final res = computeDictationDiff('$english\n[可是医生，我要是吃什么都吐。]', english);
      expect(res.correctWords, 11);
      expect(res.missedWords, 0);
      expect(res.wrongWords, 0);
      expect(res.extraWords, 0);
      expect(res.accuracy, 100);
    });

    test('one wrong word is not also missed and extra', () {
      final res = computeDictationDiff(
        'keep any food down',
        'keep any foot down',
      );
      expect(res.correctWords, 3);
      expect(res.wrongWords, 1);
      expect(res.missedWords, 0);
      expect(res.extraWords, 0);
      expect(res.accuracy, 75);
      expect(
        res.tokens
            .singleWhere((token) => token.op == DictationWordDiffOp.wrong)
            .userWord,
        'foot',
      );
    });

    test('handles completely empty input and reference', () {
      final resEmpty = computeDictationDiff('', '');
      expect(resEmpty.accuracy, 100);
      expect(resEmpty.tokens, isEmpty);

      final resMissed = computeDictationDiff('hello world', '');
      expect(resMissed.accuracy, 0);
      expect(resMissed.missedWords, 2);
      expect(resMissed.correctWords, 0);
    });

    test(
      'ignores standalone dashes and punctuation in accuracy calculation',
      () {
        final res = computeDictationDiff('Hello — world', 'hello world');
        expect(res.accuracy, 100);
        expect(res.correctWords, 2);
        expect(res.missedWords, 0);
        expect(res.extraWords, 0);
        expect(res.tokens.map((t) => t.word), ['Hello', 'world']);
      },
    );
  });
}
