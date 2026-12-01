part of 'transcript_repository.dart';

/// External subtitle sources for [TranscriptRepository]: adjacent sidecar
/// `.srt` / `.vtt` discovery for local files, user-supplied subtitle import,
/// and embedded-stream extraction via ffmpeg.
extension _TranscriptRepositorySubtitleImport on TranscriptRepository {
  /// Internal step of [resolveOnOpen]: imports matching sidecar subtitle
  /// files next to a local media file.
  ///
  /// Returns the number of newly imported sidecar files.
  Future<int> _importSidecarSubtitles(String mediaId) async {
    final uri = await resolvePlayableSourceUri(_db, mediaId);
    if (uri == null) return 0;

    final tt = await dexieTargetTypeForId(_db, mediaId);
    if (tt == null) return 0;

    final sidecars = discoverSidecarSubtitleFiles(uri);
    if (sidecars.isEmpty) return 0;

    var imported = 0;
    for (final file in sidecars) {
      final name = p.basename(file.path);
      final language = languageHintFromSubtitleFileName(name);
      final added = await _importSubtitle(
        mediaId: mediaId,
        targetType: tt,
        file: XFile(file.path, name: name),
        language: language,
        label: p.basenameWithoutExtension(name),
        automatic: true,
      );
      if (added) imported++;
    }
    return imported;
  }

  Future<bool> _importSubtitle({
    required String mediaId,
    required XFile file,
    required String language,
    String? label,
    String? targetType,
    bool automatic = false,
  }) async {
    final tt = targetType ?? await dexieTargetTypeForId(_db, mediaId);
    if (tt == null) return false;
    const source = 'user';
    final id = enjoyTranscriptId(
      targetType: tt,
      targetId: mediaId,
      language: language,
      source: source,
    );
    final deletion = SettingsKeys.deletedSidecarSubtitleTracks.keyFor(id);
    Future<bool> skipAutomaticImport() async =>
        automatic &&
        (await _db.transcriptDao.getById(id) != null ||
            await _db.settingsDao.readSetting(deletion));

    if (await skipAutomaticImport()) return false;
    final text = await file.readAsString();
    final lines = await const SubtitleParserFacade().parseWithHintGated(
      text,
      fileName: file.name,
    );
    return _db.transaction(() async {
      if (await skipAutomaticImport()) return false;
      await _upsertTranscriptTrack(
        id: id,
        targetType: tt,
        targetId: mediaId,
        language: language,
        source: source,
        lines: lines,
        label: label ?? p.basenameWithoutExtension(file.name),
        createdAt: DateTime.now(),
      );
      if (!automatic) await _db.settingsDao.deleteSetting(deletion);
      await _assignPrimaryTranscriptIfAbsent(_db, tt, mediaId, id);
      return true;
    });
  }

  Future<int> _extractEmbeddedTracks({
    required String mediaId,
    required String sourceUri,
    List<mk.SubtitleTrack> playerSubtitleTracks = const [],
  }) async {
    final tt = await dexieTargetTypeForId(_db, mediaId);
    if (tt == null) return 0;

    final existing = await _db.transcriptDao.listForTarget(tt, mediaId);
    final existingIndices = existing
        .where((r) => r.trackIndex != null)
        .map((r) => r.trackIndex!)
        .toSet();

    final extracted = await const EmbeddedSubtitleService().extractTracks(
      targetId: mediaId,
      targetTypeDexie: tt,
      mediaSourceUri: sourceUri,
      tracks: playerSubtitleTracks,
      existingTrackIndices: existingIndices,
    );

    if (extracted.isEmpty) return 0;

    for (final row in extracted) {
      await _db.transcriptDao.upsert(row);
    }

    await _assignPrimaryTranscriptIfAbsent(
      _db,
      tt,
      mediaId,
      extracted.first.id,
    );

    return extracted.length;
  }
}
