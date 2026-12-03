import 'dart:convert';

import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/local_components/domain/component_runtime_release.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, Object> manifest() => {
    'schema': 1,
    'component': 'asrRuntime',
    'platform': 'windows-x64',
    'runtime_version': kCurrentWhisperRuntimeRelease.runtimeVersion,
    'archive': kCurrentWhisperRuntimeRelease.archive,
    'size': kCurrentWhisperRuntimeRelease.size,
    'sha256': kCurrentWhisperRuntimeRelease.sha256,
    'executable': ComponentRuntimeRelease.executable,
    'executable_sha256': kCurrentWhisperRuntimeRelease.executableSha256,
    'unpacked_bytes': kCurrentWhisperRuntimeRelease.unpackedBytes,
  };

  test('current catalog matches actual packaged release size and SHA-256', () {
    final release = ComponentRuntimeRelease.parse(jsonEncode(manifest()));
    final spec = specOf(ComponentKind.asrRuntime);
    expect(release.runtimeVersion, 'whisper-context-v2');
    expect(spec.files.single.remotePath, release.archive);
    expect(spec.files.single.expectedBytes, release.size);
    expect(spec.files.single.sha256, release.sha256);
    expect(release.spec.sizeHint, spec.sizeHint.replaceFirst('约 ', ''));
    expect(release.url, '$kComponentsReleaseBase/${release.archive}');
  });

  final invalid = <(String, Object)>[
    ('schema', 2),
    ('schema', true),
    ('component', 'asrModel'),
    ('platform', 'linux-x64'),
    ('runtime_version', '../bad'),
    ('archive', '../runtime.zip'),
    ('archive', 'https://untrusted/runtime.zip'),
    ('executable', 'sp-asr-server/../bad.exe'),
    ('size', 0),
    ('size', 2147483648),
    ('size', '12'),
    ('sha256', 'invalid'),
    ('executable_sha256', '0' * 63),
    ('unpacked_bytes', 0),
    ('unpacked_bytes', 4294967297),
  ];
  for (final entry in invalid) {
    test('rejects malformed ${entry.$1} ${entry.$2}', () {
      expect(
        () => ComponentRuntimeRelease.parse(
          jsonEncode(manifest()..[entry.$1] = entry.$2),
        ),
        throwsFormatException,
      );
    });
  }

  test('rejects oversized or non-object manifest', () {
    expect(
      () => ComponentRuntimeRelease.parse(' ' * 32769),
      throwsFormatException,
    );
    expect(() => ComponentRuntimeRelease.parse('[]'), throwsFormatException);
  });

  test('runtime version is distinct from model readiness', () {
    final version = ComponentRuntimeVersion.parse(
      jsonEncode({
        'runtime_version': 'whisper-context-v2',
        'engine': 'faster-whisper',
        'protocol': 1,
        'features': ['standalone_version'],
      }),
      ComponentKind.asrRuntime,
    );
    expect(version.runtimeVersion, 'whisper-context-v2');
    expect(
      () => ComponentRuntimeVersion.parse(
        '{"loaded":true}',
        ComponentKind.asrRuntime,
      ),
      throwsFormatException,
    );
  });

  test('Qwen version parser requires Qwen protocol and engine', () {
    final version = ComponentRuntimeVersion.parse(
      jsonEncode({
        'runtime_version': 'qwen-runtime-v2',
        'engine': 'qwen3-asr-wgpu',
        'protocol': 1,
      }),
      ComponentKind.qwenAsrRuntime,
    );
    expect(version.runtimeVersion, 'qwen-runtime-v2');
    expect(
      () => ComponentRuntimeVersion.parse(
        jsonEncode({
          'runtime_version': 'qwen-runtime-v2',
          'engine': 'faster-whisper',
          'protocol': 1,
        }),
        ComponentKind.qwenAsrRuntime,
      ),
      throwsFormatException,
    );
  });
}
