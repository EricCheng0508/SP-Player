import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/transcript/domain/transcript_generation_info.dart';

void main() {
  test('completion provenance preserves the original job time', () {
    final info = TranscriptGenerationInfo(
      kind: 'recognition',
      origin: 'local',
      engine: 'Whisper large-v3-turbo',
      completedAt: DateTime.utc(2026, 12, 2, 15, 17),
    );
    final stored = TranscriptGenerationInfo.parse(info.encode())!;
    expect(stored.kind, 'recognition');
    expect(stored.origin, 'local');
    expect(stored.engine, 'Whisper large-v3-turbo');
    expect(stored.completedAt, info.completedAt);
    expect(TranscriptGenerationInfo.parse(null), isNull);
    expect(TranscriptGenerationInfo.parse('{}'), isNull);
    expect(TranscriptGenerationInfo.parse('not json'), isNull);
  });

  test(
    'completion metadata updates independently of track creation time',
    () async {
      final db = AppDatabase(executor: NativeDatabase.memory());
      addTearDown(db.close);
      final key = SettingsKeys.transcriptGenerationInfo.keyFor('track');
      expect(await db.settingsDao.watchSetting(key).first, isNull);
      final first = TranscriptGenerationInfo(
        kind: 'translation',
        origin: 'local',
        completedAt: DateTime.utc(2026, 12, 2, 15),
      );
      await db.settingsDao.writeSetting(key, first.encode());
      expect(
        TranscriptGenerationInfo.parse(
          await db.settingsDao.watchSetting(key).first,
        )!.origin,
        'local',
      );
      final second = TranscriptGenerationInfo(
        kind: 'translation',
        origin: 'cloud',
        completedAt: DateTime.utc(2026, 12, 2, 16),
      );
      await db.settingsDao.writeSetting(key, second.encode());
      final stored = TranscriptGenerationInfo.parse(
        await db.settingsDao.readSetting(key),
      )!;
      expect(stored.origin, 'cloud');
      expect(stored.completedAt, second.completedAt);
    },
  );
}
