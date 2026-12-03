import 'dart:convert';

import 'component_catalog.dart';

final class ComponentRuntimeRelease {
  const ComponentRuntimeRelease({
    required this.runtimeVersion,
    required this.archive,
    required this.size,
    required this.sha256,
    required this.executableSha256,
    required this.unpackedBytes,
  });

  factory ComponentRuntimeRelease.parse(String source) {
    if (utf8.encode(source).length > 32768) {
      throw const FormatException('Runtime manifest is too large');
    }
    final data = jsonDecode(source);
    if (data is! Map<String, dynamic> ||
        data['schema'] != 1 ||
        data['component'] != 'asrRuntime' ||
        data['platform'] != 'windows-x64' ||
        data['executable'] != executable) {
      throw const FormatException('Unsupported runtime manifest');
    }
    final version = data['runtime_version'];
    final archive = data['archive'];
    final hash = data['sha256'];
    final exeHash = data['executable_sha256'];
    final size = data['size'];
    final unpacked = data['unpacked_bytes'];
    final validHash = RegExp(r'^[a-f0-9]{64}$');
    if (version is! String ||
        !RegExp(r'^whisper-context-v[1-9][0-9]*$').hasMatch(version) ||
        archive != 'sp-asr-server-$version-windows-x64.zip' ||
        hash is! String ||
        !validHash.hasMatch(hash) ||
        exeHash is! String ||
        !validHash.hasMatch(exeHash) ||
        size is! int ||
        size <= 0 ||
        size >= 2147483648 ||
        unpacked is! int ||
        unpacked <= 0 ||
        unpacked > 4294967296) {
      throw const FormatException('Invalid runtime release metadata');
    }
    return ComponentRuntimeRelease(
      runtimeVersion: version,
      archive: archive as String,
      size: size,
      sha256: hash,
      executableSha256: exeHash,
      unpackedBytes: unpacked,
    );
  }

  final String runtimeVersion;
  final String archive;
  final int size;
  final String sha256;
  final String executableSha256;
  final int unpackedBytes;
  static const executable = 'sp-asr-server/sp-asr-server.exe';
  static const manifestName = 'whisper-runtime-release.json';
  String get url => '$kComponentsReleaseBase/$archive';

  ComponentSpec get spec => ComponentSpec(
    kind: ComponentKind.asrRuntime,
    displayName: 'Whisper runtime',
    installDirName: 'asr-server',
    host: kComponentsReleaseBase,
    extract: true,
    archiveEntry: 'sp-asr-server.exe',
    sizeHint: '${(size / 1000000000).toStringAsFixed(2)} GB',
    files: [
      ComponentFile(
        remotePath: archive,
        relativePath: archive,
        minBytes: size,
        expectedBytes: size,
        sha256: sha256,
      ),
    ],
  );
}

final class ComponentRuntimeVersion {
  const ComponentRuntimeVersion({
    required this.runtimeVersion,
    required this.engine,
  });

  factory ComponentRuntimeVersion.parse(String source, ComponentKind kind) {
    if (utf8.encode(source).length > 8192) {
      throw const FormatException('Runtime version output is too large');
    }
    final data = jsonDecode(source);
    final engine = kind == ComponentKind.asrRuntime
        ? 'faster-whisper'
        : 'qwen3-asr-wgpu';
    final pattern = kind == ComponentKind.asrRuntime
        ? r'^whisper-context-v[1-9][0-9]*$'
        : r'^qwen-runtime-v[1-9][0-9]*$';
    if (data is! Map<String, dynamic> ||
        data['engine'] != engine ||
        data['protocol'] != 1 ||
        data['runtime_version'] is! String ||
        !RegExp(pattern).hasMatch(data['runtime_version'] as String)) {
      throw const FormatException('Unsupported runtime version');
    }
    return ComponentRuntimeVersion(
      runtimeVersion: data['runtime_version'] as String,
      engine: engine,
    );
  }

  final String runtimeVersion;
  final String engine;
}

const kCurrentWhisperRuntimeRelease = ComponentRuntimeRelease(
  runtimeVersion: 'whisper-context-v2',
  archive: 'sp-asr-server-whisper-context-v2-windows-x64.zip',
  size: 1478803618,
  sha256: 'c60bea55baaaa791f1c38f284b05db3457a8bc7129f304b5723d6c4e840e3f28',
  // dart format off
  executableSha256: 'fac2499f93b535d4d4cb1adfda79497e6d73c5e908313ba3003727790e1da21f',
  // dart format on
  unpackedBytes: 2427930350,
);
