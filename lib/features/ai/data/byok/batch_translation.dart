/// Numbered subtitle translation over an [LlmCapability].
library;

import 'package:enjoy_player/core/application/app_language_catalog.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/llm_capability.dart';
import 'package:enjoy_player/features/ai/domain/prompts/translation_prompt.dart';

/// Builds the system prompt for numbered multi-line translation.
String buildBatchTranslationSystemPrompt({
  required String sourceLanguage,
  required String targetLanguage,
}) {
  return 'You are a professional subtitle translator. Translate numbered '
      'subtitle lines from $sourceLanguage to $targetLanguage. '
      'Output ONLY the translated lines, keeping the exact same numbering '
      'format ("1." style), one line per input line, no extra blank lines, '
      'no commentary. Keep subtitle style: short, natural, spoken. '
      'Use neighboring lines for context, but do not merge or split lines. '
      'Keep pronouns and terminology consistent.';
}

/// Builds the user prompt: numbered input lines.
String buildBatchTranslationUserPrompt(Iterable<String> lines) {
  final buffer = StringBuffer();
  var n = 1;
  for (final line in lines) {
    buffer.writeln('$n. ${line.trim()}');
    n++;
  }
  return buffer.toString().trimRight();
}

List<String>? parseBatchTranslationReply(String reply, int expectedCount) {
  if (expectedCount <= 0) return null;
  final slots = parseBatchTranslationSlots(reply, expectedCount);
  if (slots.any((value) => value == null)) return null;
  return slots.cast<String>();
}

/// Keeps translations at their explicit indexes; absent or ambiguous slots stay null.
List<String?> parseBatchTranslationSlots(String reply, int expectedCount) {
  if (expectedCount <= 0) return const [];
  final slots = List<String?>.filled(expectedCount, null);
  final seen = <int>{};
  final pattern = RegExp(r'^\s*(\d+)\s*[.、)）．:：]\s*(.*)$');
  for (final raw in reply.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final match = pattern.firstMatch(line);
    if (match == null) continue;
    final index = int.tryParse(match.group(1)!);
    if (index == null || index < 1 || index > expectedCount) continue;
    final text = match.group(2)!.trim();
    slots[index - 1] = seen.add(index) && text.isNotEmpty ? text : null;
  }
  return slots;
}

/// Translates [lines] and preserves the position of missing replies.
Future<List<String?>> translateLinesBatch({
  required LlmCapability llm,
  required List<String> lines,
  required String sourceLanguage,
  required String targetLanguage,
}) async {
  if (lines.isEmpty) return const [];
  final reply = await llm.generateText(
    systemPrompt: buildBatchTranslationSystemPrompt(
      sourceLanguage: workerLanguageBase(sourceLanguage),
      targetLanguage: workerLanguageBase(targetLanguage),
    ),
    userPrompt: buildBatchTranslationUserPrompt(lines),
    temperature: 0.1,
    maxTokens:
        (lines.fold<int>(0, (n, line) => n + line.length) * 2 +
                lines.length * 16)
            .clamp(128, 4096),
  );
  return parseBatchTranslationSlots(reply, lines.length);
}

/// Strips the decorations a model adds to a one-line answer.
String cleanSingleLineReply(String reply) {
  var text = reply.trim();
  if (text.startsWith('```') && text.endsWith('```') && text.length > 6) {
    text = text.substring(3, text.length - 3).trim();
  }
  text = text.replaceFirst(
    RegExp(
      r'^\s*(?:\d+\s*[.、)）．:：]|翻译[:：]|translation[:：])\s*',
      caseSensitive: false,
    ),
    '',
  );
  const quotes = {'"', "'", '“', '”', '「', '」', '『', '』'};
  while (text.length >= 2 &&
      quotes.contains(text.substring(0, 1)) &&
      quotes.contains(text.substring(text.length - 1))) {
    text = text.substring(1, text.length - 1).trim();
  }
  return text.trim();
}

/// Translates a single subtitle line without the numbered-batch contract.
///
/// The batch path asks for `1. <translation>` back and discards everything when
/// the numbering does not match. Reusing it for the per-line fallback made that
/// fallback fail exactly like the batch did: one line still has no numbering to
/// echo, so a model that answers with plain text (or with a label the strict
/// parser does not recognise) produced nothing at all. A single line needs no
/// numbering, so this path asks for the bare translation and cleans the reply.
Future<String?> translateLineAlone({
  required LlmCapability llm,
  required String line,
  required String sourceLanguage,
  required String targetLanguage,
}) async {
  final text = line.trim();
  if (text.isEmpty) return null;
  final reply = await llm.generateText(
    systemPrompt:
        'You are a professional subtitle translator. '
        'Translate the subtitle line from ${workerLanguageBase(sourceLanguage)} '
        'to ${workerLanguageBase(targetLanguage)}. '
        'Keep it short and natural, the way it is spoken. '
        'Reply with only the translated line — no numbering, no quotes, '
        'no labels, no commentary.',
    userPrompt: text,
    temperature: 0.3,
    maxTokens: 512,
  );
  final cleaned = cleanSingleLineReply(reply);
  return cleaned.isEmpty ? null : cleaned;
}

/// Translates ONE cue through the native translation prompt route.
///
/// The managed local TranslateGemma server is a translation model, not a chat
/// model: it is served with `--no-jinja`, so the numbered batch contract
/// degenerates into a plain-text request the model answers with syntactically
/// valid but shifted numbering — every Chinese line then landed on the NEXT
/// English cue. Asking one cue at a time through [buildTranslationSystemPrompt]
/// (the same prompt the per-line translation capability uses) removes the
/// numbering contract, so a reply can only be this cue's translation.
Future<String?> translateLineNative({
  required LlmCapability llm,
  required String line,
  required String sourceLanguage,
  required String targetLanguage,
}) async {
  final text = line.trim();
  if (text.isEmpty) return null;
  final reply = await llm.generateText(
    systemPrompt: buildTranslationSystemPrompt(
      sourceLanguage: sourceLanguage,
      targetLanguage: targetLanguage,
    ),
    userPrompt: buildTranslationUserPrompt(text),
    temperature: 0.1,
    maxTokens: 512,
  );
  final cleaned = cleanSingleLineReply(reply);
  return cleaned.isEmpty ? null : cleaned;
}
