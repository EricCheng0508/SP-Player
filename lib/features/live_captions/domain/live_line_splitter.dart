/// Turns the Qwen streaming engine's monotonic text plus its unfixed tail into
/// caption lines the page can commit (and translate).
library;

/// Audio below this RMS counts as silence when segmenting lines.
const kLiveSpeechRms = 480.0;

/// Silence that ends a caption line.
const kLiveLineSilence = Duration(milliseconds: 900);

/// Minimum speech in a line before a pause may cut it.
const kLiveMinSpeech = Duration(milliseconds: 500);

/// Hard cap so a speaker who never pauses still gets readable lines.
const kLiveMaxLineChars = 140;

final _kSentenceEnd = RegExp(r'[。．.！？!?…；;]\s*$');

final class LiveLineUpdate {
  const LiveLineUpdate({required this.partial, this.finalText});

  /// In-flight text shown under the committed lines (never retracted).
  final String partial;

  /// A completed line, when the current text ended a sentence, hit the length
  /// cap, or was followed by a pause.
  final String? finalText;
}

/// Committed output never retracts: once a prefix is handed to `finalText`,
/// later engine revisions only extend it. If the engine re-anchors its text
/// state (degenerate-output recovery) the committed prefix is dropped and the
/// new text starts a fresh line instead of duplicating old words.
final class LiveLineSplitter {
  LiveLineSplitter({
    this.maxChars = kLiveMaxLineChars,
    this.lineSilence = kLiveLineSilence,
    this.minSpeech = kLiveMinSpeech,
  });

  final int maxChars;
  final Duration lineSilence;
  final Duration minSpeech;

  String _committed = '';

  /// Text already emitted as finals.
  String get committed => _committed;

  LiveLineUpdate accept(
    String stable,
    String partial, {
    required Duration speech,
    required Duration silence,
    bool force = false,
  }) {
    final visible = '$stable$partial';
    if (!visible.startsWith(_committed)) _committed = '';
    final current = visible.startsWith(_committed)
        ? visible.substring(_committed.length)
        : visible;
    final pending = current.trim();
    if (pending.isEmpty) return LiveLineUpdate(partial: current);
    final sentence = _kSentenceEnd.hasMatch(visible.trimRight());
    final cap = current.length >= maxChars;
    final pause = silence >= lineSilence && speech >= minSpeech;
    if (force || sentence || cap || pause) {
      _committed = visible;
      return LiveLineUpdate(partial: '', finalText: pending);
    }
    return LiveLineUpdate(partial: current);
  }
}
