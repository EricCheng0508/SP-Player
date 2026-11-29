import 'package:enjoy_player/data/subtitle/subtitle_text_content.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('splits bracketed Chinese translation from the English original', () {
    final parts = SubtitleTextContent.parse(
      "But doctor, if I'm not able to keep any food down.\n[可是医生，我要是吃什么都吐。]",
    );
    expect(
      parts.original,
      "But doctor, if I'm not able to keep any food down.",
    );
    expect(parts.translation, '可是医生，我要是吃什么都吐。');
  });
  test('preserves wrapped English original lines', () {
    final parts = SubtitleTextContent.parse('We should\nstay here.');
    expect(parts.original, 'We should\nstay here.');
    expect(parts.translation, isNull);
    expect(parts.scoringText, 'We should stay here.');
  });
  test('preserves Chinese originals and bracketed sound cues', () {
    expect(SubtitleTextContent.parse('我们今天\n早点回家。').original, '我们今天\n早点回家。');
    expect(SubtitleTextContent.parse('[笑声]').original, '[笑声]');
  });
  test('supports Chinese original with an English translation', () {
    final parts = SubtitleTextContent.parse('我们回家。\nWe go home.');
    expect(parts.original, '我们回家。');
    expect(parts.translation, 'We go home.');
  });
  test('keeps ambiguous code switching in the original', () {
    final parts = SubtitleTextContent.parse(
      'Say 你好 to your friend.\nThen wave.',
    );
    expect(parts.translation, isNull);
    expect(parts.original, contains('你好'));
  });
  test('recognizes markup line breaks and translated English terms', () {
    final parts = SubtitleTextContent.parse('Keep the food.<br>[保留 food。]');
    expect(parts.original, 'Keep the food.');
    expect(parts.translation, '保留 food。');
  });
  test('scoring excludes ruby readings and translation', () {
    final parts = SubtitleTextContent.parse(
      '<ruby>food<rt>fuːd</rt></ruby>\n[食物]',
    );
    expect(parts.scoringText, 'food');
  });
  test('preserves whitespace and markup when there is no translation', () {
    for (final raw in ['<br>after break', '\nhello\n', ' <b>Hello</b> ']) {
      final parts = SubtitleTextContent.parse(raw);
      expect(parts.original, raw);
      expect(parts.translation, isNull);
    }
  });
  test('reuses the cached parse', () {
    expect(
      identical(
        SubtitleTextContent.parse('Hello\n[你好]'),
        SubtitleTextContent.parse('Hello\n[你好]'),
      ),
      isTrue,
    );
  });
}
