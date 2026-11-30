import 'dart:math' as math;

import 'package:enjoy_player/core/json/json_cast.dart';

/// Whisper-style JSON response (keys camelCase after [ApiClient] decode).
final class AsrResult {
  factory AsrResult.fromJson(Map<String, dynamic> json) {
    final segs = json['segments'] as List<dynamic>?;
    final transcriptionInfo = castJsonObjectOrNull(json['transcriptionInfo']);
    return AsrResult(
      text: json['text'] as String? ?? '',
      segments: segs
          ?.map((e) => AsrSegment.fromJson(castJsonObjectOrNull(e) ?? const {}))
          .toList(),
      language:
          transcriptionInfo?['language'] as String? ??
          json['language'] as String?,
      duration: (transcriptionInfo?['duration'] as num?)?.toDouble(),
      wordCount: json['wordCount'] as int? ?? json['word_count'] as int?,
      engine: json['engine'] as String?,
      alignment: json['alignment'] as String?,
    );
  }
  const AsrResult({
    required this.text,
    this.segments,
    this.language,
    this.duration,
    this.wordCount,
    this.engine,
    this.alignment,
  });

  final String text;
  final List<AsrSegment>? segments;
  final String? language;
  final double? duration;
  final int? wordCount;
  final String? engine;
  final String? alignment;

  bool get requiresWordTimings => engine == 'qwen3-asr-wgpu';

  /// Fills in cue/word timings a degraded alignment pass could not produce.
  ///
  /// Real recordings make the aligner drop windows (`aligned_text_mismatch`);
  /// the native service then emits pseudo words, but a window can still arrive
  /// with gaps. Distributing the cue text across its own span keeps the whole
  /// transcript usable instead of failing the job on one bad window.
  AsrResult withRepairedWordTimings() {
    final cues = segments;
    if (cues == null || cues.isEmpty) return this;
    final repaired = <AsrSegment>[];
    var previousEnd = 0.0;
    for (final cue in cues) {
      final start = math.max(
        cue.start.isFinite && cue.start > 0 ? cue.start : previousEnd,
        previousEnd,
      );
      final end = cue.end.isFinite && cue.end > start ? cue.end : start + 0.6;
      final words = _repairedWords(cue, start, end);
      repaired.add(
        AsrSegment(start: start, end: end, text: cue.text, words: words),
      );
      previousEnd = words.isEmpty ? end : words.last.end;
    }
    return AsrResult(
      text: text,
      segments: repaired,
      language: language,
      duration: duration,
      wordCount: wordCount,
      engine: engine,
      alignment: alignment,
    );
  }

  static List<AsrWord> _repairedWords(
    AsrSegment cue,
    double start,
    double end,
  ) {
    final usable = <AsrWord>[];
    var cursor = start;
    for (final word in cue.words ?? const <AsrWord>[]) {
      if (word.word.trim().isEmpty ||
          !word.start.isFinite ||
          !word.end.isFinite) {
        continue;
      }
      final wordStart = math.max(word.start, cursor);
      final wordEnd = math.min(word.end, end);
      if (wordEnd - wordStart < 0.02) continue;
      usable.add(AsrWord(word: word.word, start: wordStart, end: wordEnd));
      cursor = wordEnd;
    }
    if (usable.isNotEmpty) return usable;

    final tokens = cue.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const <AsrWord>[];
    final weights = tokens.map((token) => math.max(1, token.length)).toList();
    final total = weights.fold<int>(0, (sum, weight) => sum + weight);
    final span = end - start;
    final built = <AsrWord>[];
    var tokenCursor = start;
    for (var i = 0; i < tokens.length; i++) {
      final isLast = i == tokens.length - 1;
      var tokenEnd = isLast ? end : tokenCursor + span * weights[i] / total;
      if (tokenEnd - tokenCursor < 0.02) {
        tokenEnd = math.min(end, tokenCursor + 0.02);
      }
      if (tokenEnd <= tokenCursor) break;
      built.add(AsrWord(word: tokens[i], start: tokenCursor, end: tokenEnd));
      tokenCursor = tokenEnd;
    }
    return built;
  }

  void validateRequiredWordTimings() {
    if (!requiresWordTimings) return;
    if (alignment != 'qwen3-forced-aligner-ultra') {
      throw const FormatException('Qwen alignment identity is required');
    }
    final cues = segments;
    if (text.trim().isEmpty && (cues == null || cues.isEmpty)) return;
    if (cues == null || cues.isEmpty) {
      throw const FormatException('Qwen word alignment is required');
    }
    double previousStart = -1;
    double previousEnd = -1;
    for (final cue in cues) {
      final words = cue.words;
      if (!cue.start.isFinite ||
          !cue.end.isFinite ||
          cue.start < 0 ||
          cue.end <= cue.start ||
          words == null ||
          words.isEmpty) {
        throw const FormatException('Invalid Qwen segment timing');
      }
      for (final word in words) {
        if (word.word.trim().isEmpty ||
            !word.start.isFinite ||
            !word.end.isFinite ||
            word.start < 0 ||
            word.end <= word.start ||
            word.start < previousStart ||
            word.end < previousEnd ||
            word.start < cue.start - 0.001 ||
            word.end > cue.end + 0.001 ||
            (word.end * 1000).round() <= (word.start * 1000).round()) {
          throw const FormatException('Invalid Qwen word timing');
        }
        previousStart = word.start;
        previousEnd = word.end;
      }
    }
  }
}

final class AsrSegment {
  factory AsrSegment.fromJson(Map<String, dynamic> json) {
    final w = json['words'] as List<dynamic>?;
    return AsrSegment(
      start: (json['start'] as num?)?.toDouble() ?? 0,
      end: (json['end'] as num?)?.toDouble() ?? 0,
      text: json['text'] as String? ?? '',
      words: w
          ?.map((e) => AsrWord.fromJson(castJsonObjectOrNull(e) ?? const {}))
          .toList(),
    );
  }
  const AsrSegment({
    required this.start,
    required this.end,
    required this.text,
    this.words,
  });

  final double start;
  final double end;
  final String text;
  final List<AsrWord>? words;
}

final class AsrWord {
  factory AsrWord.fromJson(Map<String, dynamic> json) {
    return AsrWord(
      // Azure/OpenAI 兼容端点用 `word`，本地 subgen 服务用 `text`。
      word: json['word'] as String? ?? json['text'] as String? ?? '',
      start: (json['start'] as num?)?.toDouble() ?? 0,
      end: (json['end'] as num?)?.toDouble() ?? 0,
    );
  }
  const AsrWord({required this.word, required this.start, required this.end});

  final String word;
  final double start;
  final double end;
}
