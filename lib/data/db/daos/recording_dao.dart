part of '../app_database.dart';

@DriftAccessor(tables: [Recordings])
class RecordingDao extends DatabaseAccessor<AppDatabase>
    with _$RecordingDaoMixin, BulkPkRowsMixin<AppDatabase, RecordingRow> {
  RecordingDao(super.db);

  @override
  TableInfo<Table, RecordingRow> get bulkPkTable => recordings;

  @override
  String Function(RecordingRow row) get bulkPkRowId =>
      (row) => row.id;

  /// [rows] narrowed to [mode], or unchanged when [mode] is null.
  ///
  /// The capture mode of a take is the name of its WAV's parent folder
  /// (`recordings/echo` vs `recordings/dictate`, see
  /// [recordingCaptureModeOfLocalPath]), so this filter runs in Dart rather
  /// than as a `LIKE` on `local_path`: the same predicate then matches Windows
  /// and POSIX separators, and legacy rows written straight into
  /// `recordings/` keep classifying as 跟读.
  List<RecordingRow> _byCaptureMode(
    List<RecordingRow> rows,
    RecordingCaptureMode? mode,
  ) {
    if (mode == null) return rows;
    return [
      for (final row in rows)
        if (recordingCaptureModeOfLocalPath(row.localPath) == mode) row,
    ];
  }

  Stream<List<RecordingRow>> watchByTarget(
    String targetType,
    String targetId, {
    RecordingCaptureMode? mode,
  }) =>
      (select(recordings)
            ..where(
              (t) =>
                  t.targetType.equals(targetType) & t.targetId.equals(targetId),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch()
          .map((rows) => _byCaptureMode(rows, mode))
          .distinctBy(listEquals);

  SimpleSelectStatement<$RecordingsTable, RecordingRow> _selectByEchoRegion({
    required String targetType,
    required String targetId,
    required String language,
    required int echoStartMs,
    required int echoEndMs,
  }) => select(recordings)
    ..where((t) {
      final recordingEnd = t.referenceStart + t.referenceDuration;
      return t.targetType.equals(targetType) &
          t.targetId.equals(targetId) &
          t.language.equals(language) &
          t.referenceStart.isSmallerThanValue(echoEndMs) &
          recordingEnd.isBiggerThanValue(echoStartMs);
    })
    ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);

  Stream<List<RecordingRow>> watchByEchoRegion({
    required String targetType,
    required String targetId,
    required String language,
    required int echoStartMs,
    required int echoEndMs,
    RecordingCaptureMode? mode,
  }) => _selectByEchoRegion(
    targetType: targetType,
    targetId: targetId,
    language: language,
    echoStartMs: echoStartMs,
    echoEndMs: echoEndMs,
  ).watch().map((rows) => _byCaptureMode(rows, mode)).distinctBy(listEquals);

  Future<List<RecordingRow>> listByEchoRegion({
    required String targetType,
    required String targetId,
    required String language,
    required int echoStartMs,
    required int echoEndMs,
    RecordingCaptureMode? mode,
  }) async => _byCaptureMode(
    await _selectByEchoRegion(
      targetType: targetType,
      targetId: targetId,
      language: language,
      echoStartMs: echoStartMs,
      echoEndMs: echoEndMs,
    ).get(),
    mode,
  );

  Future<RecordingRow?> getById(String id) =>
      (select(recordings)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertRow(RecordingRow row) =>
      into(recordings).insert(row, mode: InsertMode.insertOrReplace);

  Future<void> updateAssessment({
    required String id,
    required int? pronunciationScore,
    required String? assessmentJson,
    required DateTime updatedAt,
  }) => (update(recordings)..where((t) => t.id.equals(id))).write(
    RecordingsCompanion(
      pronunciationScore: Value(pronunciationScore),
      assessmentJson: Value(assessmentJson),
      updatedAt: Value(updatedAt),
      syncStatus: const Value('local'),
    ),
  );

  Future<void> deleteId(String id) =>
      (delete(recordings)..where((t) => t.id.equals(id))).go();
}
