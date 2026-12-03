part of 'transcript_repository.dart';

/// Module-private helpers shared by the [TranscriptRepository] part files:
/// track-summary mapping and source normalization / ordering. (Timeline
/// decoding, cache keying, and the preload threshold live in
/// `transcript_timeline_codec.dart` — issue #766.)

TranscriptTrack _trackFromSummary(TranscriptTrackSummary summary) {
  return TranscriptTrack(
    id: summary.id,
    targetType: summary.targetType,
    targetId: summary.targetId,
    language: summary.language,
    source: summary.source,
    label: summary.label,
    trackIndex: summary.trackIndex,
    referenceId: summary.referenceId,
    createdAt: summary.createdAt,
  );
}

int _sourcePriority(String source) {
  switch (source) {
    case 'official':
      return 0;
    case 'auto':
      return 1;
    case 'ai':
      return 2;
    case 'user':
      return 3;
    default:
      return 4;
  }
}

void _sortTranscriptRows(List<TranscriptRow> rows) {
  rows.sort((a, b) {
    final pa = _sourcePriority(a.source);
    final pb = _sourcePriority(b.source);
    if (pa != pb) return pa.compareTo(pb);
    return a.createdAt.compareTo(b.createdAt);
  });
}

void _sortTranscriptSummaries(List<TranscriptTrackSummary> summaries) {
  summaries.sort((a, b) {
    final pa = _sourcePriority(a.source);
    final pb = _sourcePriority(b.source);
    if (pa != pb) return pa.compareTo(pb);
    return a.createdAt.compareTo(b.createdAt);
  });
}

TranscriptTimelineRevision _revisionOf(TranscriptRow row) => (
  updatedAt: row.updatedAt,
  jsonLength: timelineJsonCharacterCount(row.timelineJson),
);

String _normalizeSource(String raw) {
  switch (raw) {
    case 'official':
    case 'auto':
    case 'ai':
    case 'user':
      return raw;
    default:
      return 'official';
  }
}

Future<void> _assignPrimaryTranscriptIfAbsent(
  AppDatabase db,
  String targetType,
  String targetId,
  String transcriptId,
) async {
  final session = await db.echoSessionDao.getLatestForTarget(
    targetType,
    targetId,
  );
  if (session?.transcriptId != null) return;
  await db.echoSessionDao.updatePrimaryTranscriptForTarget(
    targetType,
    targetId,
    transcriptId,
  );
}

bool _primaryTranscriptStillResolved(
  String? transcriptId,
  List<TranscriptRow> rows,
) {
  return transcriptId != null && rows.any((r) => r.id == transcriptId);
}

final Logger _log = logNamed('TranscriptRepository');
