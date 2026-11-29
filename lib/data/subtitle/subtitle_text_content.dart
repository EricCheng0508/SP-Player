import 'package:enjoy_player/core/cache/lru_store.dart';
import 'package:enjoy_player/data/subtitle/subtitle_markup_parser.dart';

final _contentCache = L1Store<String, SubtitleTextContent>(capacity: 256);
final _lineBreak = RegExp(r'<br\s*/?>', caseSensitive: false);
final _rubyReading = RegExp(r'<rt\b[^>]*>[\s\S]*?</rt>', caseSensitive: false);
final _latinText = RegExp(r'[A-Za-z\u00C0-\u024F]');
final _cjkText = RegExp(
  r'[\u3400-\u9FFF\uF900-\uFAFF\u3040-\u30FF\uAC00-\uD7AF]',
);
final _speakerLabel = RegExp(r'^[A-Za-z ]{1,30}:$');

class SubtitleTextContent {
  const SubtitleTextContent({required this.original, this.translation});

  final String original;
  final String? translation;

  String get plainOriginal => plainTextFromSubtitleMarkup(original);
  String get scoringText => plainTextFromSubtitleMarkup(
    original.replaceAll(_rubyReading, ''),
  ).replaceAll(whitespaceSplitRegExp, ' ').trim();

  static SubtitleTextContent parse(String raw) {
    final cached = _contentCache.peek(raw);
    if (cached != null) return cached;
    final lines = raw
        .replaceAll('\r\n', '\n')
        .replaceAll(_lineBreak, '\n')
        .split('\n');
    bool? primaryCjk;
    for (final line in lines) {
      final plain = plainTextFromSubtitleMarkup(line).trim();
      if (plain.isEmpty ||
          _speakerLabel.hasMatch(plain) ||
          (plain.startsWith('[') && plain.endsWith(']')))
        continue;
      final latin = _latinText.hasMatch(plain);
      final cjk = _cjkText.hasMatch(plain);
      if (latin != cjk) primaryCjk = cjk;
      break;
    }
    final originals = <String>[];
    final translations = <String>[];
    for (final line in lines) {
      final plain = plainTextFromSubtitleMarkup(line).trim();
      final latin = _latinText.hasMatch(plain);
      final cjk = _cjkText.hasMatch(plain);
      final bracketed = plain.startsWith('[') && plain.endsWith(']');
      final opposite = primaryCjk == false
          ? cjk && (!latin || bracketed)
          : primaryCjk == true && latin && !cjk;
      final englishAnnotation =
          plain.startsWith('[') && plain.endsWith(']') && latin && !cjk;
      if (opposite &&
          originals.any((value) => value.trim().isNotEmpty) &&
          !englishAnnotation) {
        var translated = line.trim();
        if (translated.startsWith('[') && translated.endsWith(']'))
          translated = translated.substring(1, translated.length - 1).trim();
        translations.add(translated);
      } else {
        originals.add(line);
      }
    }
    final value = SubtitleTextContent(
      original: translations.isEmpty ? raw : originals.join('\n').trim(),
      translation: translations.isEmpty ? null : translations.join('\n').trim(),
    );
    _contentCache.put(raw, value);
    return value;
  }
}
