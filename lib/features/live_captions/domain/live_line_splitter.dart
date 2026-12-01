/// Turns the Qwen streaming engine's monotonic text plus its unfixed tail into
/// caption lines the page can commit (and translate).
///
/// The engine reports two things per decode round: `stable` (committed tokens,
/// never revised while the session keeps one text generation) and `partial`
/// (the unfixed tail the next round may still rewrite). Two invariants drive
/// the commit policy:
///
/// * only `stable` text is ever committed, so a revised tail can never make a
///   committed line reappear as a "new" line;
/// * `stable` is tracked as a *prefix*, not as free text: a line is the
///   difference between the current stable text and the prefix already
///   emitted, so a growing paragraph is emitted once.
///
/// A re-anchored engine (degenerate-output recovery) restarts its text from a
/// short carried tail, so the new stable text repeats words already shown. The
/// splitter detects that (an explicit `generation` bump when the engine reports
/// one, otherwise a stable text that no longer extends the committed prefix)
/// and drops exactly the repeated overlap instead of the whole committed
/// prefix — which is what keeps a genuinely repeated utterance, spoken after
/// the recovery, intact.
library;

import 'dart:math' as math;

/// Audio below this RMS counts as silence when segmenting lines.
const kLiveSpeechRms = 480.0;

/// Silence that ends a caption line.
const kLiveLineSilence = Duration(milliseconds: 900);

/// Minimum speech in a line before a pause may cut it.
const kLiveMinSpeech = Duration(milliseconds: 500);

/// Hard cap so a speaker who never pauses still gets readable lines.
const kLiveMaxLineChars = 140;

/// How much already-shown text a re-anchored engine may repeat. Matches the
/// engine's recovery carry (24 tokens) with headroom.
const kLiveCarryOverlapChars = 96;

/// Smallest overlap that is treated as the engine repeating itself.
const kLiveMinOverlapChars = 2;

/// Overlap trusted when the engine did *not* report a re-anchor: only token
/// re-spacing / punctuation drift, never a whole repeated sentence.
const kLiveDriftOverlapChars = 8;

final _kSentenceEnd = RegExp(r'[。．.！？!?…；;]\s*$');

final class LiveLineUpdate {
  const LiveLineUpdate({required this.partial, this.finalText});

  /// In-flight text shown under the committed lines (never retracted).
  final String partial;

  /// A completed line, when the current stable text ended a sentence, hit the
  /// length cap, or was followed by a pause.
  final String? finalText;
}

final class LiveLineSplitter {
  LiveLineSplitter({
    this.maxChars = kLiveMaxLineChars,
    this.lineSilence = kLiveLineSilence,
    this.minSpeech = kLiveMinSpeech,
    this.maxOverlap = kLiveCarryOverlapChars,
  });

  final int maxChars;
  final Duration lineSilence;
  final Duration minSpeech;
  final int maxOverlap;

  /// Stable text already emitted as finals (always a prefix of the last stable
  /// text handed to [accept]).
  String _committed = '';

  /// Text already emitted as finals, for diagnostics and tests.
  String get committed => _committed;

  int _generation = 0;

  /// Last engine text generation seen (bumped on a re-anchor).
  int get generation => _generation;

  int _revision = -1;
  String _partial = '';

  LiveLineUpdate accept(
    String stable,
    String partial, {
    required Duration speech,
    required Duration silence,
    bool force = false,
    int? revision,
    int? generation,
  }) {
    // A poll that resolves after a newer one must not move the text backwards.
    if (revision != null) {
      if (revision < _revision) return LiveLineUpdate(partial: _partial);
      _revision = revision;
    }
    final reanchored = generation == null || generation != _generation;
    if (generation != null) _generation = generation;
    _align(stable, reanchored: reanchored);
    final tail = stable.substring(_committed.length);
    final visible = '$tail$partial';
    if (force) {
      // Terminal flush: commit everything, including the unfixed tail.
      final text = visible.trim();
      _committed = stable;
      _partial = '';
      return LiveLineUpdate(partial: '', finalText: text.isEmpty ? null : text);
    }
    final sentence = _kSentenceEnd.hasMatch(stable.trimRight());
    final cap = visible.length >= maxChars;
    final pause = silence >= lineSilence && speech >= minSpeech;
    if (sentence || cap || pause) {
      final text = tail.trim();
      if (text.isNotEmpty) {
        _committed = stable;
        _partial = partial;
        return LiveLineUpdate(partial: partial, finalText: text);
      }
    }
    _partial = visible;
    return LiveLineUpdate(partial: visible);
  }

  /// Keeps [_committed] a prefix of [stable], trimming only the text the engine
  /// repeated after re-anchoring its output.
  void _align(String stable, {required bool reanchored}) {
    if (stable.startsWith(_committed)) return;
    final limit = reanchored
        ? maxOverlap
        : math.min(kLiveDriftOverlapChars, maxOverlap);
    _committed = stable.substring(
      0,
      _tailHeadOverlap(_committed, stable, limit),
    );
  }

  /// Longest suffix of [committed] that is also a prefix of [visible], capped
  /// at [limit] characters.
  static int _tailHeadOverlap(String committed, String visible, int limit) {
    final max = math.min(limit, math.min(committed.length, visible.length));
    for (var length = max; length >= kLiveMinOverlapChars; length--) {
      if (committed.endsWith(visible.substring(0, length))) return length;
    }
    return 0;
  }
}
