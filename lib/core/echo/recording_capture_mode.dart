/// Which practice surface captured a take: 跟读 (echo / shadow reading) or
/// 听写 (dictation / voice retelling).
///
/// The split is decided when a capture **starts** and is carried by the take's
/// own WAV path, so no extra schema column and no codegen are needed: new takes
/// are written to `{appSupport}/recordings/<mode>/`, and the mode is read back
/// out of the persisted `RecordingRow.localPath` (see
/// `recording_capture_row.dart` for the row-level helpers).
///
/// Recordings captured before the split live directly in
/// `{appSupport}/recordings/` (their parent folder is neither mode folder), so
/// they classify as [RecordingCaptureMode.echo] — the 跟读 list — and nothing
/// on disk or in the database is rewritten, moved, or deleted.
library;

/// Capture surface of one take (跟读 vs 听写).
enum RecordingCaptureMode {
  /// 跟读 — echo lens shadow reading (also the legacy/default mode).
  echo('echo'),

  /// 听写 — dictate lens voice retelling.
  dictate('dictate');

  const RecordingCaptureMode(this.storageFolder);

  /// Sub-directory of the recordings root that tags takes of this mode.
  final String storageFolder;

  /// True for [RecordingCaptureMode.dictate] (听写).
  bool get isDictation => this == RecordingCaptureMode.dictate;

  /// Mode whose [storageFolder] matches [folder] (case-insensitive), if any.
  static RecordingCaptureMode? fromStorageFolder(String? folder) {
    if (folder == null || folder.isEmpty) return null;
    final needle = folder.toLowerCase();
    for (final mode in RecordingCaptureMode.values) {
      if (mode.storageFolder == needle) return mode;
    }
    return null;
  }
}

/// The mode recorded by [localPath], i.e. the name of the WAV's parent folder.
///
/// Anything else — a null/empty path, or a path that still sits directly in the
/// legacy `recordings/` root — is [RecordingCaptureMode.echo] (跟读).
RecordingCaptureMode recordingCaptureModeOfLocalPath(String? localPath) {
  if (localPath == null || localPath.isEmpty) return RecordingCaptureMode.echo;
  // Split on both separators so a Windows path and a POSIX-style path in a
  // test both resolve the same way.
  final segments = localPath.split(RegExp(r'[\\/]'));
  if (segments.length < 2) return RecordingCaptureMode.echo;
  final parent = segments[segments.length - 2];
  return RecordingCaptureMode.fromStorageFolder(parent) ??
      RecordingCaptureMode.echo;
}

/// Capture surface of a practice surface: 听写 when the dictate (blur) lens owns
/// the screen, 跟读 otherwise.
///
/// Resolved once, when a capture starts, from the lens that is visible at that
/// moment — a lens switch while recording never re-files the take.
RecordingCaptureMode captureModeForLens({required bool dictationLens}) =>
    dictationLens ? RecordingCaptureMode.dictate : RecordingCaptureMode.echo;
