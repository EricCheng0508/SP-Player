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
/// A line ends at the *last complete punctuation* inside the stable text, so a
/// round that runs out of tokens mid-clause ("Hi everyone! Did you guys do")
/// commits "Hi everyone!" and keeps "Did you guys do" plus the unfixed tail as
/// the draft the next round continues from. Punctuation, closing marks and
/// whitespace stay with the line they belong to: a comma or full stop the engine
/// only produces *after* a line was cut is dropped at the seam instead of
/// starting the next line with it. Nothing is trimmed out of the middle: the
/// draft is the remainder of the same string, never a de-duplicated copy of it.
///
/// The two fallbacks are bounded so they cannot split a clause that is still
/// being spoken:
///
/// * the length cap only cuts at a word or punctuation boundary within
///   [kLiveCapSlackChars] of [kLiveMaxLineChars];
/// * a pause only closes a clause the engine has finished decoding, because a
///   non-empty `partial` is the rest of the same clause. Cutting there is what
///   produced "Hi everyone! Did you guys do" followed by "your homework".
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

/// How far past [kLiveMaxLineChars] a capped line may look for a word or
/// punctuation boundary before it has to cut inside a token.
const kLiveCapSlackChars = 40;

/// How much already-shown text a re-anchored engine may repeat. Matches the
/// engine's recovery carry (24 tokens) with headroom.
const kLiveCarryOverlapChars = 96;

/// Smallest overlap that is treated as the engine repeating itself.
const kLiveMinOverlapChars = 2;

/// Overlap trusted when the engine did *not* report a re-anchor: only token
/// re-spacing / punctuation drift, never a whole repeated sentence.
const kLiveDriftOverlapChars = 8;

/// Punctuation that can end a caption line.
const _kStrongPunctuation = '。．.！？!?…；;';

/// Punctuation that belongs to the line before it.
const _kWeakPunctuation = ',，、:：';

/// Marks that close the text before them and must never start a line.
const _kClosers = '”’）]】》」』';

/// Quote marks that can open or close. They are deliberately *not* treated as
/// closers: a new sentence may legitimately begin with one (`He said "hello."`),
/// so only [_endsSentence] tolerates them after punctuation.
const _kQuotes = '"\'';

/// Marks that open a quote or bracket. Unlike [_kClosers] they may start a line,
/// so they only matter when deciding whether a line has any content at all.
const _kOpeners = '([（【《「『“‘';

final _strongUnits = _kStrongPunctuation.codeUnits.toSet();
final _weakUnits = _kWeakPunctuation.codeUnits.toSet();
final _closerUnits = _kClosers.codeUnits.toSet();
final _quoteUnits = _kQuotes.codeUnits.toSet();
final _openerUnits = _kOpeners.codeUnits.toSet();

bool _isStrong(int unit) => _strongUnits.contains(unit);

bool _isWeak(int unit) => _weakUnits.contains(unit);

bool _isCloser(int unit) => _closerUnits.contains(unit);

bool _isQuote(int unit) => _quoteUnits.contains(unit);

bool _isSpace(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x0A ||
    unit == 0x0D ||
    unit == 0xA0 ||
    unit == 0x3000;

/// True for a character that trails the text before it: spaces, punctuation and
/// closing marks. It never starts a line.
bool _isTrailing(int unit) =>
    _isSpace(unit) || _isStrong(unit) || _isWeak(unit) || _isCloser(unit);

/// True for a character that carries no word of its own, so a line made only of
/// punctuation is never committed.
bool _isPunctuation(int unit) =>
    _isTrailing(unit) || _isQuote(unit) || _openerUnits.contains(unit);

bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// True when [text] ends a sentence, tolerating the closing quotes and spaces
/// the engine emits after the punctuation (`He said "hello."`).
bool _endsSentence(String text) {
  var i = text.length;
  while (i > 0) {
    final unit = text.codeUnitAt(i - 1);
    if (_isSpace(unit) || _isCloser(unit) || _isQuote(unit)) {
      i--;
      continue;
    }
    return _isStrong(unit);
  }
  return false;
}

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
    // Characters that belong to the line already emitted: the separator, and
    // any punctuation the engine only produced after that line was cut. Keeping
    // them out of the draft is what stops a line from starting with ", ".
    final lead = _leadingBreak(tail, attach: _committed.isNotEmpty);
    final stableLength = tail.length - lead;
    final visible = '${tail.substring(lead)}$partial';
    if (force) {
      // Terminal flush: commit everything, including the unfixed tail.
      final text = visible.trim();
      _committed = stable;
      _partial = '';
      return LiveLineUpdate(partial: '', finalText: text.isEmpty ? null : text);
    }
    final cut = _lineBreak(
      visible,
      stableLength: stableLength,
      hasUnfixed: partial.trim().isNotEmpty,
      speech: speech,
      silence: silence,
    );
    if (cut == null || cut <= 0) {
      _partial = visible;
      return LiveLineUpdate(partial: visible);
    }
    final text = visible.substring(0, cut).trim();
    final rest = visible.substring(cut).trimLeft();
    if (text.isEmpty) {
      _partial = visible;
      return LiveLineUpdate(partial: visible);
    }
    _committed = stable.substring(0, _committed.length + lead + cut);
    _partial = rest;
    return LiveLineUpdate(partial: rest, finalText: text);
  }

  /// Length of the next line inside [visible], or null while it must grow.
  ///
  /// [stableLength] is how much of [visible] is stable text; the rest is the
  /// unfixed tail and is never committed. [hasUnfixed] says the engine is still
  /// decoding the current clause, so a pause must not close it.
  int? _lineBreak(
    String visible, {
    required int stableLength,
    required bool hasUnfixed,
    required Duration speech,
    required Duration silence,
  }) {
    if (stableLength <= 0) return null;
    final firstContent = _firstContent(visible);
    if (firstContent >= stableLength) return null;
    // 1. Confirmed sentence punctuation. The last complete one wins, so the
    //    remainder of the same decode round stays a draft instead of being
    //    cut mid-clause.
    var cut = 0;
    final window = math.min(stableLength, maxChars);
    for (var i = 0; i < window; i++) {
      if (!_isStrong(visible.codeUnitAt(i))) continue;
      final end = _afterBreak(visible, i + 1, stableLength);
      if (end > cut && end > firstContent) cut = end;
    }
    // A stable text that ends a sentence is complete even when the last
    // punctuation sits exactly on the cap.
    if (stableLength > cut &&
        stableLength <= maxChars &&
        _endsSentence(visible.substring(0, stableLength))) {
      cut = stableLength;
    }
    if (cut > 0) return cut;
    // 2. Bounded length fallback: a speaker who never pauses still gets lines.
    if (stableLength >= maxChars) {
      final capped = _capBreak(visible, stableLength);
      if (capped > firstContent) return capped;
      return stableLength;
    }
    // 3. Bounded pause fallback. A non-empty unfixed tail is the rest of the
    //    clause the speaker is still in, so the pause keeps it as a draft.
    if (!hasUnfixed &&
        silence >= lineSilence &&
        speech >= minSpeech &&
        stableLength > 0) {
      return stableLength;
    }
    return null;
  }

  /// Number of leading characters of [tail] that belong to the previous line:
  /// always the separator, and — once a line exists — the stray punctuation the
  /// engine inserted at the seam.
  static int _leadingBreak(String tail, {required bool attach}) {
    var i = 0;
    while (i < tail.length && _isSpace(tail.codeUnitAt(i))) {
      i++;
    }
    if (!attach) return i;
    while (i < tail.length && _isTrailing(tail.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  /// Index of the first character that starts a word: a line made only of
  /// punctuation is never committed on its own.
  static int _firstContent(String text) {
    for (var i = 0; i < text.length; i++) {
      if (_isPunctuation(text.codeUnitAt(i))) continue;
      return i;
    }
    return text.length;
  }

  /// Start of the next clause, clamped to the stable text: skips the spaces,
  /// further punctuation and closing marks that belong to the line being cut.
  static int _afterBreak(String text, int from, int limit) {
    var i = from;
    while (i < limit) {
      final unit = text.codeUnitAt(i);
      if (_isTrailing(unit)) {
        i++;
        continue;
      }
      // A quote glued to the punctuation closes the same sentence
      // (`"hello."`), while a quote after a space opens the next one
      // (`said. "Hello"`).
      if (_isQuote(unit) && i > from && !_isSpace(text.codeUnitAt(i - 1))) {
        i++;
        continue;
      }
      break;
    }
    return math.min(i, limit);
  }

  /// Break for a stretch with no usable punctuation: the first word or
  /// punctuation boundary at or after [maxChars], else a hard cut.
  int _capBreak(String visible, int stableLength) {
    final limit = math.min(stableLength, maxChars + kLiveCapSlackChars);
    for (var i = maxChars; i < limit; i++) {
      final unit = visible.codeUnitAt(i);
      if (_isSpace(unit)) return i;
      if (_isStrong(unit)) return _afterBreak(visible, i + 1, stableLength);
      if (_isWeak(unit) || _isCloser(unit)) return i + 1;
    }
    var end = math.min(stableLength, maxChars);
    if (end < stableLength && _isLowSurrogate(visible.codeUnitAt(end))) {
      end--;
    }
    return end;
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
