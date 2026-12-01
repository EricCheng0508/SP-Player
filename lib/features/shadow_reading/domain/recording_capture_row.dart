/// Row-level 跟读 / 听写 helpers over a persisted take.
///
/// Kept apart from `core/echo/recording_capture_mode.dart` on purpose: this file
/// imports the Drift row type, and `data/db/app_database.dart` imports the mode
/// enum back (its DAO filters by mode), so putting the row helpers next to the
/// enum would close an import cycle across the `data/db` ↔ `core/echo` seam.
library;

import 'package:enjoy_player/core/echo/recording_capture_mode.dart';
import 'package:enjoy_player/data/db/app_database.dart';

/// The mode recorded by [row] (see [recordingCaptureModeOfLocalPath]).
RecordingCaptureMode recordingCaptureModeOf(RecordingRow row) =>
    recordingCaptureModeOfLocalPath(row.localPath);

/// [rows] restricted to [mode], preserving the incoming (newest-first) order.
List<RecordingRow> filterRecordingsByCaptureMode(
  Iterable<RecordingRow> rows,
  RecordingCaptureMode mode,
) => [
  for (final row in rows)
    if (recordingCaptureModeOf(row) == mode) row,
];

/// Whether a just-persisted take should feed the dictation ASR autocheck.
///
/// Only 听写 takes do; a 跟读 take recorded while the dictate lens is on screen
/// (e.g. a stale callback after a lens switch) must not overwrite the dictation
/// attempt.
bool takeFeedsDictationAutocheck(RecordingRow row) =>
    recordingCaptureModeOf(row).isDictation;
