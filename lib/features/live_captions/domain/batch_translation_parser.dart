Map<int, String>? parseBatchTranslation(
  String response,
  Iterable<int> expectedIds,
) {
  final expected = expectedIds.toList();
  final ids = expected.toSet();
  if (ids.isEmpty ||
      ids.length != expected.length ||
      ids.any((id) => id <= 0)) {
    return null;
  }
  final rows = response.trim().split(RegExp(r'\r?\n'));
  if (rows.length != ids.length) return null;
  final entry = RegExp(r'^([1-9]\d*)\.\s+(.+)$');
  final parsed = <int, String>{};
  for (final row in rows) {
    final match = entry.firstMatch(row.trim());
    if (match == null) return null;
    final id = int.tryParse(match[1]!);
    final value = match[2]!.trim();
    if (id == null ||
        !ids.contains(id) ||
        parsed.containsKey(id) ||
        value.isEmpty) {
      return null;
    }
    parsed[id] = value;
  }
  return parsed.length == ids.length ? Map.unmodifiable(parsed) : null;
}
