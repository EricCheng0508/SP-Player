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

  test('only the stable text is committed, never the revised tail', () {
    final splitter = LiveLineSplitter();
    // A tail that happens to end in a full stop must not be committed: the next
    // round would rewrite it and the prefix would be emitted twice.
    final first = splitter.accept(
      'The fox',
      ' jumps.',
      speech: speech,
      silence: quiet,
    );
    expect(first.finalText, isNull);
    expect(first.partial, 'The fox jumps.');
    final second = splitter.accept(
      'The fox jumps over the dog.',
      '',
      speech: speech,
      silence: quiet,
    );
    expect(second.finalText, 'The fox jumps over the dog.');
  });

  test('a growing paragraph is emitted once', () {
    final splitter = LiveLineSplitter();
    final finals = <String>[];
    for (final stable in [
      'First sentence.',
      'First sentence.Second',
      'First sentence.Second one.',
    ]) {
      final update = splitter.accept(
        stable,
        '',
        speech: speech,
        silence: quiet,
      );
      if (update.finalText != null) finals.add(update.finalText!);
    }
    expect(finals, ['First sentence.', 'Second one.']);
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

  test('a reported re-anchor trims only the repeated overlap', () {
    final splitter = LiveLineSplitter();
    splitter.accept(
      'We were talking about the weather.',
      '',
      speech: speech,
      silence: quiet,
    );
    // The engine restarted from a carried tail, so the new stable text repeats
    // the previous words and then continues.
    final update = splitter.accept(
      'about the weather.And then it rained.',
      '',
      speech: speech,
      silence: quiet,
      revision: 2,
      generation: 1,
    );
    expect(update.finalText, 'And then it rained.');
    expect(splitter.generation, 1);
  });

  test('a genuine repeat inside one generation is kept', () {
    final splitter = LiveLineSplitter();
    final finals = <String>[];
    void feed(String stable, int revision) {
      final update = splitter.accept(
        stable,
        '',
        speech: speech,
        silence: quiet,
        revision: revision,
        generation: 0,
      );
      if (update.finalText != null) finals.add(update.finalText!);
    }

    feed('请再说一遍。', 1);
    // The speaker really repeated themselves: the stable text grew, so this is
    // an extension and not an engine re-anchor.
    feed('请再说一遍。请再说一遍。', 2);
    expect(finals, ['请再说一遍。', '请再说一遍。']);
  });

  test('a stale revision is ignored', () {
    final splitter = LiveLineSplitter();
    final finals = <String>[];
    final first = splitter.accept(
      'Later text.',
      '',
      speech: speech,
      silence: quiet,
      revision: 5,
    );
    if (first.finalText != null) finals.add(first.finalText!);
    final stale = splitter.accept(
      'Earlier text.',
      '',
      speech: speech,
      silence: quiet,
      revision: 3,
    );
    if (stale.finalText != null) finals.add(stale.finalText!);
    expect(finals, ['Later text.']);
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

  test('forced commit after a final does not repeat it', () {
    final splitter = LiveLineSplitter();
    splitter.accept('Done here.', '', speech: speech, silence: quiet);
    final update = splitter.accept(
      'Done here.',
      '',
      speech: quiet,
      silence: quiet,
      force: true,
    );
    expect(update.finalText, isNull);
  });
}
