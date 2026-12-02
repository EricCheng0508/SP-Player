/// Pure function that turns an [AsrResult] into time-aligned
/// [TranscriptLine]s.
///
/// Mirrors the webapp's `transcript-segmentation` pipeline (per the spec):
///
/// 1. **Word-level** when [AsrSegment.words] is non-empty with timings —
///    group consecutive words until `maxLineDurationMs` / `maxLineChars`
///    / a sentence terminator / a long pause (> 350 ms) is reached.
///    Afterwards [minLineDurationMs] extends each too-short line's end
///    into the gap before the next line (never past it, never shortening,
///    never moving the next line's start); the last line is left as-is.
/// 2. **Segment-level** when the segments carry no words (the local
///    faster-whisper service: one `{start, end, text}` per VAD region and no
///    word timings at all) — a segment that exceeds the line budget is first
///    split at a boundary its own text provides (clause punctuation, then a
///    likely speaker turn, then the nearest word gap), then the pieces are
///    coalesced until the char/duration budget, a terminator, or a meaningful
///    gap (`pauseThresholdMs`) is reached. Splitting never edits the text and
///    never moves a timestamp outside the original segment span. A segment
///    that stops on a terminator and leaves only a word or two behind has lost
///    the opening of the next sentence: that run is handed to the following
///    segment when the recognizer's own punctuation and capitalisation say they
///    are one utterance and the merged cue still fits the budget, so the short
///    cue is regrouped at the boundary the recognizer already wrote.
/// 3. **Plain-text** fallback when no timings are available — distribute
///    evenly across [mediaDurationMs] with one line per terminator or
///    `maxLineChars`.
/// 4. **Empty input** — return `[]`; the controller surfaces a friendly
///    "no speech detected" message and does **not** persist a row.
///
/// The function is intentionally deterministic: identical input +
/// duration → identical output. This guarantees SC-004 (re-generation
/// produces byte-equal `timelineJson` for the same input).
library;

import 'package:enjoy_player/core/utils/text_normalization.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';

const _sentenceTerminators = <String>{'.', '?', '!', '。', '？', '！'};

final Set<int> _terminatorCodeUnits = _sentenceTerminators
    .map((t) => t.codeUnitAt(0))
    .toSet();

/// Clause punctuation — a natural place to break a segment that runs past the
/// line budget but carries no sentence terminator ("…, but the…").
const _clausePunctuation = <String>{',', ';', ':', '—', '，', '；', '：', '、'};

final Set<int> _clauseCodeUnits = _clausePunctuation
    .map((t) => t.codeUnitAt(0))
    .toSet();

const int _kDefaultMinLineDurationMs = 800;
const int _kDefaultMaxLineDurationMs = 6000;
const int _kDefaultMaxLineChars = 140;
const int _kDefaultPauseThresholdMs = 350;

/// Hard ceiling for a word-less (segment-level) line, applied on top of
/// `maxLineChars`.
///
/// Two ~42-character subtitle rows is what the player renders without
/// shrinking the type, and it is the budget the local transcription sidecar
/// already aims at for its own cues. Only the segment path is clamped: word
/// timings let the word path break on real pauses instead, so a caller asking
/// for a wider budget there still gets it.
const int _kSegmentLineCharBudget = 84;

/// Shortest token run worth splitting. Below this the text offers no boundary
/// that can be trusted, and the cue is left exactly as the recognizer made it.
const int _kMinSplitTokens = 4;

/// Shortest piece a split may leave on either side. A cut that produces a
/// two-word stub reads worse than the long cue it replaced.
const int _kMinSplitChars = 12;

/// Generous spoken-span bound: [chars] characters never take longer than
/// `_kPlausibleMsBase + _kPlausibleMsPerChar * chars` to say. Used only to
/// decide whether a reported cue duration carries pause information at all.
const int _kPlausibleMsBase = 400;
const int _kPlausibleMsPerChar = 120;

/// Longest run of words a segment may leave *after* its last sentence
/// terminator and still be treated as the opening of the next sentence rather
/// than as speech of its own.
const int _kMaxTailFragmentTokens = 3;
const int _kMaxTailFragmentChars = 24;

/// Tokens whose trailing period ends an abbreviation, not a sentence. A short
/// run after one of these ("… Mr. Smith") is part of the same sentence and must
/// never be handed to the following segment.
const _abbreviations = <String>{
  'mr.',
  'mrs.',
  'ms.',
  'dr.',
  'prof.',
  'st.',
  'jr.',
  'sr.',
  'vs.',
  'etc.',
  'mt.',
  'ft.',
  'no.',
  'fig.',
  'inc.',
  'ltd.',
  'ave.',
  'blvd.',
  'u.s.',
  'a.m.',
  'p.m.',
};

List<TranscriptLine> buildAsrTranscriptLines({
  required AsrResult result,
  required int mediaDurationMs,
  int minLineDurationMs = _kDefaultMinLineDurationMs,
  int maxLineDurationMs = _kDefaultMaxLineDurationMs,
  int maxLineChars = _kDefaultMaxLineChars,
  int pauseThresholdMs = _kDefaultPauseThresholdMs,
}) {
  if (result.text.trim().isEmpty &&
      (result.segments == null || result.segments!.isEmpty)) {
    return const <TranscriptLine>[];
  }

  final segments = result.segments;
  // Only the Qwen sidecar guarantees strictly monotonic word timings. Whisper
  // words arrive with their own cross-attention timings and can be slightly
  // out of order, which must not fail an otherwise good transcript.
  if (result.requiresWordTimings) {
    result.validateRequiredWordTimings();
  }
  if (segments != null && segments.isNotEmpty) {
    final firstWithWords = segments
        .where((s) => s.words != null && s.words!.isNotEmpty)
        .firstOrNull;
    if (firstWithWords != null) {
      return _extendShortLines(
        lines: _groupFromWords(
          segments: segments,
          maxLineDurationMs: maxLineDurationMs,
          maxLineChars: maxLineChars,
          pauseThresholdMs: pauseThresholdMs,
        ),
        minDurationMs: minLineDurationMs,
      );
    }
    return _groupFromSegments(
      localWhisper: result.engine == AsrResult.localWhisperEngine,
      segments: segments,
      maxLineDurationMs: maxLineDurationMs,
      maxLineChars: maxLineChars,
      pauseThresholdMs: pauseThresholdMs,
    );
  }

  return _distributePlainText(
    text: result.text,
    mediaDurationMs: mediaDurationMs,
    maxLineChars: maxLineChars,
  );
}

List<TranscriptLine> _extendShortLines({
  required List<TranscriptLine> lines,
  required int minDurationMs,
}) {
  if (minDurationMs <= 0) return lines;
  for (var i = 0; i < lines.length - 1; i++) {
    final line = lines[i];
    final next = lines[i + 1];
    if (line.durationMs <= 0) continue;
    final available = next.startMs - (line.startMs + line.durationMs);
    final wanted = minDurationMs - line.durationMs;
    if (available <= 0 || wanted <= 0) continue;
    final extension = wanted < available ? wanted : available;
    lines[i] = TranscriptLine(
      text: line.text,
      startMs: line.startMs,
      durationMs: line.durationMs + extension,
      timeline: line.timeline,
    );
  }
  return lines;
}

List<TranscriptLine> _groupFromWords({
  required List<AsrSegment> segments,
  required int maxLineDurationMs,
  required int maxLineChars,
  required int pauseThresholdMs,
}) {
  final words = <_Word>[];
  for (final seg in segments) {
    final ws = seg.words;
    if (ws == null) continue;
    for (final w in ws) {
      if (w.word.trim().isEmpty) continue;
      words.add(
        _Word(
          text: _wordText(w.word),
          startMs: (w.start * 1000).round(),
          endMs: (w.end * 1000).round(),
        ),
      );
    }
  }
  if (words.isEmpty) return const <TranscriptLine>[];

  final lines = <_Line>[];
  final first = words.first;
  var current = _Line(words: <_Word>[first], hasWordTimings: true);
  var currentTextLength = first.text.length;
  var currentEndsTerminated = _endsWithTerminator(first.text);
  for (var i = 1; i < words.length; i++) {
    final next = words[i];
    final gap = next.startMs - current.words.last.endMs;
    final wouldTextLength = currentTextLength + 1 + next.text.length;
    final wouldDuration = next.endMs - current.words.first.startMs;

    final shouldBreak =
        currentEndsTerminated ||
        gap > pauseThresholdMs ||
        wouldDuration > maxLineDurationMs ||
        wouldTextLength > maxLineChars;

    if (shouldBreak && current.words.isNotEmpty) {
      lines.add(current);
      current = _Line(words: <_Word>[next], hasWordTimings: true);
      currentTextLength = next.text.length;
    } else {
      current.words.add(next);
      currentTextLength = wouldTextLength;
    }
    currentEndsTerminated = _endsWithTerminator(next.text);
  }
  if (current.words.isNotEmpty) lines.add(current);

  return lines.map(_lineToTranscriptLine).toList(growable: false);
}

List<TranscriptLine> _groupFromSegments({
  required bool localWhisper,
  required List<AsrSegment> segments,
  required int maxLineDurationMs,
  required int maxLineChars,
  required int pauseThresholdMs,
}) {
  final charBudget = !localWhisper || maxLineChars < _kSegmentLineCharBudget
      ? maxLineChars
      : _kSegmentLineCharBudget;
  final atoms = <_Word>[];
  for (final seg in segments) {
    final segText = seg.text.trim();
    if (segText.isEmpty) continue;
    final startMs = (seg.start * 1000).round();
    final endMs = (seg.end * 1000).round();
    if (!localWhisper) {
      atoms.add(_Word(text: segText, startMs: startMs, endMs: endMs));
      continue;
    }
    _splitIntoCueAtoms(
      text: segText,
      startMs: startMs,
      endMs: endMs > startMs ? endMs : startMs,
      maxLineChars: charBudget,
      maxLineDurationMs: maxLineDurationMs,
      out: atoms,
    );
  }
  if (localWhisper) {
    _rejoinSplitSentenceOpenings(
      atoms: atoms,
      maxLineChars: charBudget,
      maxLineDurationMs: maxLineDurationMs,
      pauseThresholdMs: pauseThresholdMs,
    );
  }
  if (atoms.isEmpty) return const <TranscriptLine>[];

  final lines = <_Line>[];
  var current = _Line(words: <_Word>[atoms.first]);
  var currentTextLength = atoms.first.text.length;
  for (var i = 1; i < atoms.length; i++) {
    final next = atoms[i];
    final gapMs = next.startMs - current.words.last.endMs;
    final candidateDuration = next.endMs - current.words.first.startMs;
    final candidateTextLength = currentTextLength + 1 + next.text.length;

    final previousText = current.words.last.text;
    final closesPrevious =
        localWhisper &&
        gapMs <= pauseThresholdMs &&
        candidateDuration <= maxLineDurationMs + 400 &&
        candidateTextLength <= charBudget + _kMaxTailFragmentChars + 1 &&
        !_endsWithAny(previousText, _clauseCodeUnits) &&
        !previousText.endsWith('…') &&
        _startsLower(next.text) &&
        next.text.length <= _kMaxTailFragmentChars &&
        next.text.split(' ').length <= _kMaxTailFragmentTokens &&
        _endsWithTerminator(next.text);
    final shouldBreak =
        !closesPrevious &&
        (_endsWithTerminator(previousText) ||
            (localWhisper &&
                (gapMs > pauseThresholdMs || previousText.endsWith('…'))) ||
            (localWhisper
                ? candidateDuration > maxLineDurationMs
                : candidateDuration >= maxLineDurationMs) ||
            candidateTextLength > charBudget);

    if (shouldBreak) {
      lines.add(current);
      current = _Line(words: <_Word>[next]);
      currentTextLength = next.text.length;
    } else {
      current.words.add(next);
      currentTextLength = candidateTextLength;
    }
  }
  lines.add(current);

  return lines.map(_lineToTranscriptLine).toList(growable: false);
}

/// Rejoins short sentence openings only within the configured pause threshold.
void _rejoinSplitSentenceOpenings({
  required List<_Word> atoms,
  required int maxLineChars,
  required int maxLineDurationMs,
  required int pauseThresholdMs,
}) {
  for (var i = 0; i < atoms.length - 1; i++) {
    final previous = atoms[i];
    final next = atoms[i + 1];
    if (next.startMs - previous.endMs > pauseThresholdMs) continue;
    if (_hasIrregularWhitespace(previous.text) ||
        _hasIrregularWhitespace(next.text)) {
      continue;
    }
    final tokens = previous.text.split(' ');
    final terminatorIndex = tokens.lastIndexWhere(_endsWithTerminator);
    if (terminatorIndex < 0 || terminatorIndex == tokens.length - 1) continue;
    final tail = tokens.sublist(terminatorIndex + 1);
    if (tail.length > _kMaxTailFragmentTokens) continue;
    final tailText = tail.join(' ');
    if (tailText.length > _kMaxTailFragmentChars) continue;
    if (_abbreviations.contains(tokens[terminatorIndex].toLowerCase())) {
      continue;
    }
    if (!_startsUpper(tail.first) || !_startsLower(next.text)) continue;
    final head = tokens.sublist(0, terminatorIndex + 1).join(' ');
    if (tailText.length + 1 + next.text.length > maxLineChars) continue;
    final span = previous.endMs - previous.startMs;
    if (span < 2) continue;
    final boundaryMs =
        (previous.startMs +
                span * head.length / (head.length + tailText.length))
            .round()
            .clamp(previous.startMs + 1, previous.endMs - 1);
    final mergedDurationMs = next.endMs - boundaryMs;
    if (mergedDurationMs <= 0 || mergedDurationMs > maxLineDurationMs) continue;
    atoms[i] = _Word(text: head, startMs: previous.startMs, endMs: boundaryMs);
    atoms[i + 1] = _Word(
      text: '$tailText ${next.text}',
      startMs: boundaryMs,
      endMs: next.endMs,
    );
  }
}

bool _startsUpper(String text) {
  if (text.isEmpty) return false;
  final first = text.codeUnitAt(0);
  return first >= 0x41 && first <= 0x5A;
}

bool _startsLower(String text) {
  if (text.isEmpty) return false;
  final first = text.codeUnitAt(0);
  return first >= 0x61 && first <= 0x7A;
}

bool _hasIrregularWhitespace(String text) =>
    text.contains(RegExp(r'\s{2,}|^\s|\s$'));

/// Splits one word-less segment into readable pieces, appending them in
/// reading order.
///
/// The recognizer's text survives verbatim — the same tokens in the same order,
/// joined by single spaces. No punctuation is invented, and a split time is
/// only ever interpolated *inside* `[startMs, endMs]`, so a piece can never
/// claim speech its segment did not cover.
///
/// A split needs one of two things: the text overflowing [maxLineChars], or a
/// span longer than [maxLineDurationMs] whose timing is plausible for the text
/// it carries. Duration alone is not evidence of a boundary — a degraded
/// recognizer chunk can cover 60 s with 120 characters, and cutting that by
/// time would chop one sentence into a dozen two-word cues. An implausible
/// span is treated as untimed: only clause punctuation — the one boundary the
/// text states explicitly — may cut it.
void _splitIntoCueAtoms({
  required String text,
  required int startMs,
  required int endMs,
  required int maxLineChars,
  required int maxLineDurationMs,
  required List<_Word> out,
}) {
  final pending = <_Word>[_Word(text: text, startMs: startMs, endMs: endMs)];
  while (pending.isNotEmpty) {
    final atom = pending.removeLast();
    final overChars = atom.text.length > maxLineChars;
    final overTime = atom.endMs - atom.startMs > maxLineDurationMs;
    if (!overChars && !overTime) {
      out.add(atom);
      continue;
    }
    // Only single spaces are split on, so the tokens always rejoin into the
    // exact text the recognizer produced — no character is added, dropped, or
    // re-spaced. Any other whitespace shape is left untouched.
    if (_hasIrregularWhitespace(atom.text)) {
      out.add(atom);
      continue;
    }
    final tokens = atom.text.split(' ');
    if (tokens.length < _kMinSplitTokens || atom.endMs - atom.startMs < 2) {
      // One long token, or a span with no room to interpolate into: leave the
      // recognizer's cue untouched rather than guess a boundary.
      out.add(atom);
      continue;
    }
    final trustworthyTime = _isPlausibleSpanMs(
      atom.endMs - atom.startMs,
      atom.text.length,
    );
    // With the text inside budget, only a plausible over-long span — or a real
    // textual boundary — justifies a cut. The nearest-word-gap tier is the one
    // thing withheld, so an implausible chunk is never sliced by wall clock.
    final cut = _preferredSplitIndex(
      tokens,
      requireBoundary: !overChars && !trustworthyTime,
    );
    if (cut == null) {
      out.add(atom);
      continue;
    }
    final head = tokens.sublist(0, cut + 1).join(' ');
    final tail = tokens.sublist(cut + 1).join(' ');
    final span = atom.endMs - atom.startMs;
    final midMs =
        (atom.startMs + span * head.length / (head.length + tail.length))
            .round()
            .clamp(atom.startMs + 1, atom.endMs - 1);
    // Push the tail first so the head — and anything it splits into — is
    // emitted before it.
    pending.add(_Word(text: tail, startMs: midMs, endMs: atom.endMs));
    pending.add(_Word(text: head, startMs: atom.startMs, endMs: midMs));
  }
}

/// Last token index of the first half, or null when no usable cut exists.
///
/// Candidates are ranked by tier first — clause punctuation, then a likely
/// speaker turn, then a plain word gap — and by distance to the character
/// midpoint second. Cuts that would leave a stub shorter than
/// [_kMinSplitChars] on either side are dropped before ranking, so a lopsided
/// split can never win over a balanced one. With [requireBoundary] only clause
/// punctuation is accepted: a capitalised word is too often a proper noun
/// ("… a nice Christian lady") to justify a cut on its own, and nothing in this
/// pipeline does speaker diarization.
int? _preferredSplitIndex(
  List<String> tokens, {
  required bool requireBoundary,
}) {
  if (tokens.length < _kMinSplitTokens) return null;
  var total = 0;
  for (var i = 0; i < tokens.length; i++) {
    total += tokens[i].length + (i == 0 ? 0 : 1);
  }
  final target = total / 2;

  int? bestIndex;
  var bestTier = 3;
  var bestDistance = double.infinity;
  var prefix = 0;
  for (var i = 0; i < tokens.length - 1; i++) {
    prefix += tokens[i].length + (i == 0 ? 0 : 1);
    final tailChars = total - prefix - 1;
    if (prefix < _kMinSplitChars || tailChars < _kMinSplitChars) continue;
    final int tier;
    if (_endsWithAny(tokens[i], _clauseCodeUnits)) {
      tier = 0;
    } else if (_looksLikeTurnBoundary(tokens[i], tokens[i + 1])) {
      tier = 1;
    } else {
      tier = 2;
    }
    if (requireBoundary && tier != 0) continue;
    final distance = (prefix - target).abs();
    if (tier < bestTier || (tier == bestTier && distance < bestDistance)) {
      bestTier = tier;
      bestDistance = distance;
      bestIndex = i;
    }
  }
  return bestIndex;
}

/// True when [previous] closes a spoken clause and [next] opens a new one —
/// the shape a merged two-speaker region leaves behind ("… the bathroom" +
/// "Sure thing, Jesus").
///
/// Deliberately narrow: at least two letters on both sides, lowercase then
/// uppercase. It cannot tell a turn from a proper noun, so callers may only
/// use it to choose among candidate cut points.
bool _looksLikeTurnBoundary(String previous, String next) {
  if (previous.length < 2 || next.isEmpty) return false;
  final last = previous.codeUnitAt(previous.length - 1);
  final first = next.codeUnitAt(0);
  final endsLower = last >= 0x61 && last <= 0x7A;
  final startsUpper = first >= 0x41 && first <= 0x5A;
  return endsLower && startsUpper;
}

bool _endsWithAny(String text, Set<int> codeUnits) {
  final trimmed = text.trimRight();
  if (trimmed.isEmpty) return false;
  return codeUnits.contains(trimmed.codeUnitAt(trimmed.length - 1));
}

/// Whether [spanMs] is short enough that [chars] characters could plausibly
/// fill it.
///
/// The bound is deliberately generous — 120 ms per character is slower than
/// natural speech — so it only rejects timings that cannot be real, such as a
/// degraded recognizer chunk reporting 60 s for a 120-character line. Those
/// spans carry no usable pause information, so callers must not derive a split
/// time from them.
bool _isPlausibleSpanMs(int spanMs, int chars) =>
    spanMs <= _kPlausibleMsBase + _kPlausibleMsPerChar * chars;

List<TranscriptLine> _distributePlainText({
  required String text,
  required int mediaDurationMs,
  required int maxLineChars,
}) {
  final raw = collapseWhitespace(text);
  if (raw.isEmpty) return const <TranscriptLine>[];
  if (mediaDurationMs <= 0) {
    return <TranscriptLine>[
      TranscriptLine(text: raw, startMs: 0, durationMs: 0),
    ];
  }

  final chunks = <String>[];
  final buf = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final unit = raw.codeUnitAt(i);
    buf.writeCharCode(unit);
    if (_terminatorCodeUnits.contains(unit) || buf.length >= maxLineChars) {
      chunks.add(buf.toString().trim());
      buf.clear();
    }
  }
  if (buf.isNotEmpty) chunks.add(buf.toString().trim());
  if (chunks.isEmpty) return const <TranscriptLine>[];

  final perChunk = mediaDurationMs ~/ chunks.length;
  final out = <TranscriptLine>[];
  for (var i = 0; i < chunks.length; i++) {
    final t = chunks[i];
    if (t.isEmpty) continue;
    final startMs = perChunk * i;
    final isLast = i == chunks.length - 1;
    final durationMs = isLast
        ? (mediaDurationMs - startMs).clamp(0, mediaDurationMs)
        : perChunk;
    out.add(TranscriptLine(text: t, startMs: startMs, durationMs: durationMs));
  }
  return out;
}

TranscriptLine _lineToTranscriptLine(_Line line) {
  final startMs = line.words.first.startMs;
  final endMs = line.words.last.endMs;
  final durationMs = (endMs - startMs).clamp(0, 1 << 31);
  final text = line.text.trimRight();
  return TranscriptLine(
    text: text,
    startMs: startMs,
    durationMs: durationMs,
    timeline: line.hasWordTimings
        ? line.words
              .map(
                (word) => TranscriptWord(
                  text: word.text,
                  startMs: word.startMs - startMs,
                  durationMs: word.endMs - word.startMs,
                ),
              )
              .toList(growable: false)
        : null,
  );
}

String _wordText(String s) {
  return s.startsWith(' ') ? s.substring(1) : s;
}

bool _endsWithTerminator(String s) {
  if (s.isEmpty) return false;
  return _terminatorCodeUnits.contains(s.codeUnitAt(s.length - 1));
}

class _Word {
  _Word({required this.text, required this.startMs, required this.endMs});
  final String text;
  final int startMs;
  final int endMs;
}

class _Line {
  _Line({required this.words, this.hasWordTimings = false});
  final bool hasWordTimings;
  final List<_Word> words;
  String get text => words.map((w) => w.text).join(' ');
}
