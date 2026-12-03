import 'dart:convert';

final class TranscriptGenerationInfo {
  const TranscriptGenerationInfo({
    required this.kind,
    required this.origin,
    required this.completedAt,
    this.engine,
  });

  final String kind;
  final String? origin;
  final DateTime completedAt;
  final String? engine;

  static TranscriptGenerationInfo? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) return null;
      final kind = data['kind'];
      final at = DateTime.tryParse('${data['completedAt']}');
      if (at == null || (kind != 'recognition' && kind != 'translation'))
        return null;
      final origin = data['origin'];
      return TranscriptGenerationInfo(
        kind: kind as String,
        origin: origin == 'local' || origin == 'cloud'
            ? origin as String
            : null,
        completedAt: at,
        engine: data['engine'] is String ? data['engine'] as String : null,
      );
    } on Object {
      return null;
    }
  }

  String encode() => jsonEncode({
    'kind': kind,
    'origin': origin,
    'completedAt': completedAt.toUtc().toIso8601String(),
    if (engine != null) 'engine': engine,
  });
}
