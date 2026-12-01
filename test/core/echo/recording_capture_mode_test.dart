import 'package:enjoy_player/core/echo/recording_capture_mode.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/features/shadow_reading/domain/recording_capture_row.dart';
import 'package:flutter_test/flutter_test.dart';

RecordingRow _row({required String id, String? localPath}) {
  final now = DateTime.utc(2026, 1, 1);
  return RecordingRow(
    id: id,
    targetType: 'Video',
    targetId: 'media-1',
    referenceStart: 0,
    referenceDuration: 1000,
    referenceText: 'hello',
    language: 'en',
    duration: 900,
    localPath: localPath,
    syncStatus: 'local',
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  group('recordingCaptureModeOfLocalPath', () {
    test('classifies new takes by their mode folder', () {
      expect(
        recordingCaptureModeOfLocalPath(r'C:\app\recordings\echo\a.wav'),
        RecordingCaptureMode.echo,
      );
      expect(
        recordingCaptureModeOfLocalPath(r'C:\app\recordings\dictate\b.wav'),
        RecordingCaptureMode.dictate,
      );
    });

    test('accepts POSIX separators too', () {
      expect(
        recordingCaptureModeOfLocalPath('/app/recordings/dictate/c.wav'),
        RecordingCaptureMode.dictate,
      );
    });

    test('legacy takes directly under recordings/ stay 跟读', () {
      expect(
        recordingCaptureModeOfLocalPath(r'C:\app\recordings\legacy.wav'),
        RecordingCaptureMode.echo,
      );
      expect(
        recordingCaptureModeOfLocalPath('recordings/legacy.wav'),
        RecordingCaptureMode.echo,
      );
    });

    test('a missing path or bare filename is 跟读', () {
      expect(recordingCaptureModeOfLocalPath(null), RecordingCaptureMode.echo);
      expect(recordingCaptureModeOfLocalPath(''), RecordingCaptureMode.echo);
      expect(
        recordingCaptureModeOfLocalPath('legacy.wav'),
        RecordingCaptureMode.echo,
      );
    });

    test('the folder name is matched case-insensitively', () {
      expect(
        recordingCaptureModeOfLocalPath(r'C:\app\recordings\Dictate\a.wav'),
        RecordingCaptureMode.dictate,
      );
    });
  });

  group('filterRecordingsByCaptureMode', () {
    test('keeps only the requested mode and preserves order', () {
      final rows = [
        _row(id: 'e2', localPath: r'C:\r\echo\e2.wav'),
        _row(id: 'd1', localPath: r'C:\r\dictate\d1.wav'),
        _row(id: 'legacy', localPath: r'C:\r\legacy.wav'),
        _row(id: 'e1', localPath: r'C:\r\echo\e1.wav'),
      ];

      expect(
        filterRecordingsByCaptureMode(
          rows,
          RecordingCaptureMode.echo,
        ).map((r) => r.id),
        ['e2', 'legacy', 'e1'],
      );
      expect(
        filterRecordingsByCaptureMode(
          rows,
          RecordingCaptureMode.dictate,
        ).map((r) => r.id),
        ['d1'],
      );
    });

    test('an empty input stays empty', () {
      expect(
        filterRecordingsByCaptureMode(const [], RecordingCaptureMode.dictate),
        isEmpty,
      );
    });
  });

  group('takeFeedsDictationAutocheck', () {
    test('only 听写 takes feed the dictation attempt', () {
      expect(
        takeFeedsDictationAutocheck(
          _row(id: 'd', localPath: r'C:\r\dictate\d.wav'),
        ),
        isTrue,
      );
      expect(
        takeFeedsDictationAutocheck(
          _row(id: 'e', localPath: r'C:\r\echo\e.wav'),
        ),
        isFalse,
      );
      expect(takeFeedsDictationAutocheck(_row(id: 'legacy')), isFalse);
    });
  });

  group('captureModeForLens', () {
    test('maps the dictate lens to 听写 and everything else to 跟读', () {
      expect(
        captureModeForLens(dictationLens: true),
        RecordingCaptureMode.dictate,
      );
      expect(
        captureModeForLens(dictationLens: false),
        RecordingCaptureMode.echo,
      );
    });
  });
}
