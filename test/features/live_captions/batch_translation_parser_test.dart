import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/features/live_captions/domain/batch_translation_parser.dart';

void main() {
  test('maps reordered exact identifiers rather than response positions', () {
    expect(parseBatchTranslation('2. 第二句\n1. 第一句', [1, 2]), {
      1: '第一句',
      2: '第二句',
    });
  });

  test('accepts CRLF and outer whitespace without changing values', () {
    expect(parseBatchTranslation('  7. 名词 OpenAI  \r\n3. 另一句\r\n', [3, 7]), {
      7: '名词 OpenAI',
      3: '另一句',
    });
  });

  for (final response in [
    '',
    '1. 第一行',
    '1. 第一行\n1. 重复',
    '1. 第一行\n3. 意外编号',
    '1. 第一行\n2. 第二行\n3. 额外行',
    '译文如下：\n1. 第一行\n2. 第二行',
    '1. 第一行\n2. 第二行\n以上是翻译。',
    '1. 第一行\n无编号的解释',
    '1. 第一行\n2. ',
    '1. 第一行\n2. \t ',
    '1. 第一行\n\n2. 第二行',
    '```\n1. 第一行\n2. 第二行\n```',
    '01. 第一行\n2. 第二行',
    '0. 第一行\n2. 第二行',
    '1: 第一行\n2: 第二行',
    '1. 第一行\n- 2. 第二行',
    '1. 第一行\n999999999999999999999999999. 第二行',
  ]) {
    test(
      'rejects incomplete or ambiguous reply ${response.replaceAll('\n', '|')}',
      () {
        expect(parseBatchTranslation(response, [1, 2]), isNull);
      },
    );
  }

  test('rejects invalid expected identifiers', () {
    expect(parseBatchTranslation('1. 译文', []), isNull);
    expect(parseBatchTranslation('1. 译文', [1, 1]), isNull);
    expect(parseBatchTranslation('0. 译文', [0]), isNull);
    expect(parseBatchTranslation('-1. 译文', [-1]), isNull);
  });
}
