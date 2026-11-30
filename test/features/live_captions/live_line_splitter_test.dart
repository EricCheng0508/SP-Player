import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/live_captions/domain/live_line_splitter.dart';

void main() {
  const quiet = Duration.zero;
  const pause = Duration(milliseconds: 950);
  const speech = Duration(seconds: 2);

  test('sentence end commits the visible text', () {
    final splitter = LiveLineSplitter();
    final update = splitter.accept(
      'Hello there.',
      '',
      speech: speech,
      silence: quiet,
    );
    expect(update.finalText, 'Hello there.');
    expect(update.partial, isEmpty);
    expect(splitter.committed, 'Hello there.');
  });

  test('unfixed tail stays a partial until a pause', () {
    final splitter = LiveLineSplitter();
    final update = splitter.accept(
      'The quick brown',
      ' fox jumps',
      speech: speech,
      silence: quiet,
    );
    expect(update.finalText, isNull);
    expect(update.partial, 'The quick brown fox jumps');
  });

  test('a pause after speech commits without punctuation', () {
    final splitter = LiveLineSplitter();
    final update = splitter.accept(
      'The quick brown fox',
      '',
      speech: speech,
      silence: pause,
    );
    expect(update.finalText, 'The quick brown fox');
  });

  test('silence alone never creates a line', () {
    final splitter = LiveLineSplitter();
    final update = splitter.accept('', '', speech: quiet, silence: pause);
    expect(update.finalText, isNull);
    expect(update.partial, isEmpty);
  });

  test('a long unpunctuated stretch is capped', () {
    final splitter = LiveLineSplitter();
    final text = 'word ' * 40;
    final update = splitter.accept(text, '', speech: speech, silence: quiet);
    expect(update.finalText, isNotNull);
    expect(update.finalText!.length, greaterThanOrEqualTo(140));
  });

  test('committed text is not repeated in the next line', () {
    final splitter = LiveLineSplitter();
    splitter.accept('第一句。', '', speech: speech, silence: quiet);
    final next = splitter.accept(
      '第一句。第二句',
      '还没说完',
      speech: speech,
      silence: quiet,
    );
    expect(next.partial, '第二句还没说完');
    expect(next.finalText, isNull);
  });

  test('an engine re-anchor starts a fresh line instead of duplicating', () {
    final splitter = LiveLineSplitter();
    splitter.accept('Hello there.', '', speech: speech, silence: quiet);
    // Recovery dropped the old text state; the new candidate does not extend
    // what was already committed.
    final update = splitter.accept(
      'A brand new sentence.',
      '',
      speech: speech,
      silence: quiet,
    );
    expect(update.finalText, 'A brand new sentence.');
  });

  test('forced commit flushes the tail at stop time', () {
    final splitter = LiveLineSplitter();
    final update = splitter.accept(
      'tail without punctuation',
      '',
      speech: quiet,
      silence: quiet,
      force: true,
    );
    expect(update.finalText, 'tail without punctuation');
  });
}
