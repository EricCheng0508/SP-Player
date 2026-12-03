import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../domain/component_catalog.dart';
import '../domain/component_runtime_release.dart';

typedef RuntimeVersionReader =
    Future<ComponentRuntimeVersion?> Function(
      String executable,
      ComponentKind kind,
    );

Future<ComponentRuntimeVersion?> readComponentRuntimeVersion(
  String executable,
  ComponentKind kind, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  Process? child;
  Future<int>? exit;
  try {
    child = await Process.start(executable, [
      '--version-json',
    ], runInShell: false);
    exit = child.exitCode;
    Future<String> bounded(Stream<List<int>> stream, int limit) async {
      final bytes = <int>[];
      await for (final chunk in stream) {
        if (bytes.length + chunk.length > limit) {
          throw const FormatException('Runtime query output exceeds limit');
        }
        bytes.addAll(chunk);
      }
      return utf8.decode(bytes);
    }

    final results = await Future.wait<Object>([
      exit,
      bounded(child.stdout, 8192),
      bounded(child.stderr, 1024),
    ], eagerError: true).timeout(timeout);
    if (results[0] != 0) return null;
    return ComponentRuntimeVersion.parse(results[1] as String, kind);
  } on Object {
    return null;
  } finally {
    if (child != null) {
      child.kill();
      await exit
          ?.timeout(const Duration(seconds: 2))
          .catchError((Object _) => -1);
    }
  }
}
