import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/ai/data/byok/batch_translation.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/chat_message.dart';
import 'package:enjoy_player/features/ai/domain/prompts/translation_prompt.dart'
    as prompt;

typedef _Call = ({String? systemPrompt, String userPrompt});

class _CapturingLlm implements LlmCapability {
  _CapturingLlm(this._reply);

  final String _reply;
  final calls = <_Call>[];

  @override
  Future<String> generateText({
    String? systemPrompt,
    required String userPrompt,
    double? temperature,
    int? maxTokens,
  }) async {
    calls.add((systemPrompt: systemPrompt, userPrompt: userPrompt));
    return _reply;
  }

  @override
  Future<String> generateChatCompletion({
    required List<ChatMessage> messages,
    double? temperature,
    int? maxTokens,
    Map<String, dynamic>? responseFormat,
  }) => throw UnimplementedError();
}

void main() {
  group('buildBatchTranslationUserPrompt', () {
    test('numbers every line', () {
      final prompt = buildBatchTranslationUserPrompt(['Hey!', 'Wake up.']);
      expect(prompt, '1. Hey!\n2. Wake up.');
    });

    test('trims each line', () {
      final prompt = buildBatchTranslationUserPrompt(['  hey  ']);
      expect(prompt, '1. hey');
    });
  });

  group('parseBatchTranslationReply', () {
    test('maps numbered reply back to lines', () {
      final parsed = parseBatchTranslationReply(
        '1. 嘿嘿嘿！醒醒！\n2. 我一点也不怀念 Tegrity。\n3. 住手。',
        3,
      );
      expect(parsed, ['嘿嘿嘿！醒醒！', '我一点也不怀念 Tegrity。', '住手。']);
    });

    test('tolerates blank lines and missing trailing lines order', () {
      final parsed = parseBatchTranslationReply('\n2. 乙\n\n1. 甲\n', 2);
      expect(parsed, ['甲', '乙']);
    });

    test('accepts CJK and paren numbering variants', () {
      final parsed = parseBatchTranslationReply('1、甲\n2）乙', 2);
      expect(parsed, ['甲', '乙']);
    });

    test('returns null when a line is missing', () {
      final parsed = parseBatchTranslationReply('1. 甲\n3. 丙', 3);
      expect(parsed, isNull);
    });

    test('returns null when a mapped line is empty', () {
      final parsed = parseBatchTranslationReply('1. 甲\n2. ', 2);
      expect(parsed, isNull);
    });

    test('returns null for garbage without numbering', () {
      expect(parseBatchTranslationReply('no numbering at all', 1), isNull);
    });

    test('ignores out-of-range numbering', () {
      final parsed = parseBatchTranslationReply('1. 甲\n9. 越界', 1);
      expect(parsed, ['甲']);
    });

    test('empty expected count returns null', () {
      expect(parseBatchTranslationReply('1. 甲', 0), isNull);
    });
  });

  test(
    'partial numbered reply keeps explicit slots and rejects duplicate IDs',
    () {
      expect(parseBatchTranslationSlots('4. 丁\n1. 甲\n3. 丙\n3. 重复', 5), [
        '甲',
        null,
        null,
        '丁',
        null,
      ]);
    },
  );
  group('cleanSingleLineReply', () {
    test('strips the numbering a batch prompt asked for', () {
      expect(cleanSingleLineReply('1. 我们只是把另一家诊所关掉了。'), '我们只是把另一家诊所关掉了。');
    });

    test('strips a label and typographic quotes', () {
      expect(cleanSingleLineReply('Translation: “关门了。”'), '关门了。');
    });

    test('unwraps a fenced code block', () {
      expect(cleanSingleLineReply('```\n好，老板。\n```'), '好，老板。');
    });

    test('keeps plain text untouched', () {
      expect(cleanSingleLineReply('  好的，老板。  '), '好的，老板。');
    });
  });

  group('translateLineNative', () {
    test('asks one cue through the native translation prompt', () async {
      final llm = _CapturingLlm('我们只是把另一家诊所关掉了。');
      final out = await translateLineNative(
        llm: llm,
        line: '  We just closed the other clinic.  ',
        sourceLanguage: 'en-US',
        targetLanguage: 'zh-CN',
      );
      expect(out, '我们只是把另一家诊所关掉了。');
      expect(llm.calls, hasLength(1));
      expect(llm.calls.single.userPrompt, 'We just closed the other clinic.');
      expect(
        llm.calls.single.systemPrompt,
        prompt.buildTranslationSystemPrompt(
          sourceLanguage: 'en-US',
          targetLanguage: 'zh-CN',
        ),
      );
      expect(
        llm.calls.single.systemPrompt,
        isNot(contains('numbering')),
        reason: 'the numbering contract is exactly what the local model shifts',
      );
    });

    test('strips a numbered label a small model still emits', () async {
      final llm = _CapturingLlm('1. 好，老板。');
      expect(
        await translateLineNative(
          llm: llm,
          line: 'Okay, boss.',
          sourceLanguage: 'en',
          targetLanguage: 'zh-CN',
        ),
        '好，老板。',
      );
    });

    test('a blank cue never reaches the model', () async {
      final llm = _CapturingLlm('unused');
      expect(
        await translateLineNative(
          llm: llm,
          line: '   ',
          sourceLanguage: 'en',
          targetLanguage: 'zh-CN',
        ),
        isNull,
      );
      expect(llm.calls, isEmpty);
    });
  });

  group('shifted numbered reply is why the local path is per-cue', () {
    test('a reply numbered 0..n-1 still parses, so it must not be trusted', () {
      // TranslateGemma answers the numbered request with the numbering of the
      // PREVIOUS prompt, so every translation lands one cue early. The parser
      // is syntactically happy — which is exactly the row shift users saw.
      const reply = '0. 嘿嘿嘿！醒醒！\n1. 我一点也不怀念 Tegrity。';
      expect(parseBatchTranslationSlots(reply, 2), ['我一点也不怀念 Tegrity。', null]);

      // The same reply is accepted as a complete batch for a 1-line request,
      // which is why the local path cannot rely on the numbering at all.
      expect(parseBatchTranslationSlots('1. 好，老板。', 1), ['好，老板。']);
    });
  });
}
