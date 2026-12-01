import 'package:drift/native.dart';
import 'package:enjoy_player/core/echo/recording_capture_mode.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression: 跟读 and 听写 takes must be separable without touching the
/// schema — the split rides on the take's WAV folder, and takes persisted
/// before the split (directly under `recordings/`) stay 跟读.
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(executor: NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insert({
    required String id,
    required String? localPath,
    int referenceStart = 0,
    int referenceDuration = 1000,
  }) {
    final now = DateTime.utc(2026, 1, 1);
    return db.recordingDao.insertRow(
      RecordingRow(
        id: id,
        targetType: 'Video',
        targetId: 'media-1',
        referenceStart: referenceStart,
        referenceDuration: referenceDuration,
        referenceText: 'hello world',
        language: 'en',
        duration: 900,
        localPath: localPath,
        syncStatus: 'local',
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> seedMixed() async {
    await insert(id: 'echo-new', localPath: r'C:\r\echo\echo-new.wav');
    await insert(id: 'dictate-new', localPath: r'C:\r\dictate\dictate-new.wav');
    await insert(id: 'legacy', localPath: r'C:\r\legacy.wav');
    await insert(id: 'no-path', localPath: null);
  }

  group('RecordingDao capture-mode filtering', () {
    test('watchByTarget with no mode keeps every take', () async {
      await seedMixed();
      final rows = await db.recordingDao
          .watchByTarget('Video', 'media-1')
          .first;
      expect(rows, hasLength(4));
    });

    test('watchByTarget(mode: echo) returns 跟读 + legacy takes', () async {
      await seedMixed();
      final rows = await db.recordingDao
          .watchByTarget('Video', 'media-1', mode: RecordingCaptureMode.echo)
          .first;
      expect(
        rows.map((r) => r.id),
        containsAll(<String>['echo-new', 'legacy', 'no-path']),
      );
      expect(rows.map((r) => r.id), isNot(contains('dictate-new')));
    });

    test('watchByTarget(mode: dictate) returns only 听写 takes', () async {
      await seedMixed();
      final rows = await db.recordingDao
          .watchByTarget('Video', 'media-1', mode: RecordingCaptureMode.dictate)
          .first;
      expect(rows.map((r) => r.id), ['dictate-new']);
    });

    test('watchByEchoRegion filters by mode inside the window', () async {
      await seedMixed();
      final echoRows = await db.recordingDao
          .watchByEchoRegion(
            targetType: 'Video',
            targetId: 'media-1',
            language: 'en',
            echoStartMs: 0,
            echoEndMs: 2000,
            mode: RecordingCaptureMode.echo,
          )
          .first;
      expect(echoRows.map((r) => r.id), isNot(contains('dictate-new')));

      final dictateRows = await db.recordingDao
          .watchByEchoRegion(
            targetType: 'Video',
            targetId: 'media-1',
            language: 'en',
            echoStartMs: 0,
            echoEndMs: 2000,
            mode: RecordingCaptureMode.dictate,
          )
          .first;
      expect(dictateRows.map((r) => r.id), ['dictate-new']);
    });

    test('listByEchoRegion honours the mode too', () async {
      await seedMixed();
      final dictateRows = await db.recordingDao.listByEchoRegion(
        targetType: 'Video',
        targetId: 'media-1',
        language: 'en',
        echoStartMs: 0,
        echoEndMs: 2000,
        mode: RecordingCaptureMode.dictate,
      );
      expect(dictateRows.map((r) => r.id), ['dictate-new']);

      final allRows = await db.recordingDao.listByEchoRegion(
        targetType: 'Video',
        targetId: 'media-1',
        language: 'en',
        echoStartMs: 0,
        echoEndMs: 2000,
      );
      expect(allRows, hasLength(4));
    });

    test('filtering never rewrites localPath', () async {
      await seedMixed();
      final before = await db.recordingDao.getById('dictate-new');
      await db.recordingDao
          .watchByTarget('Video', 'media-1', mode: RecordingCaptureMode.echo)
          .first;
      final after = await db.recordingDao.getById('dictate-new');
      expect(after!.localPath, before!.localPath);
    });
  });
}
