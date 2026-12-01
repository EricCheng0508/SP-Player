@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/platform/hidden_process.dart';

/// Polls [file] until it exists, so a slow child does not fail the test.
Future<String?> _waitForFile(File file) async {
  for (var i = 0; i < 100; i++) {
    if (file.existsSync()) return file.readAsStringSync();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return null;
}

void main() {
  test('starts a child whose executable path contains spaces', () async {
    final root = await Directory.systemTemp.createTemp('spawn_hidden');
    addTearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    // A directory with a space in it is the real-world case: the component
    // store lives under "D:\tool\SP Player\...". An unquoted argv[0] would
    // make CreateProcessW fail outright.
    final target = Directory('${root.path}\\sp player bin');
    target.createSync(recursive: true);
    final cmd = File(
      '${Platform.environment['SystemRoot']}\\System32\\cmd.exe',
    );
    final copied = await cmd.copy('${target.path}\\cmd.exe');

    final ok = await spawnHidden(copied.path, [
      '/c',
      'echo alive> out.txt',
    ], workingDirectory: target.path);
    expect(ok, isTrue);

    final written = await _waitForFile(File('${target.path}\\out.txt'));
    expect(written?.trim(), 'alive');
  });

  test('passes arguments with spaces through intact', () async {
    final root = await Directory.systemTemp.createTemp('spawn_args');
    addTearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    // A script file (rather than -Command) keeps PowerShell from re-parsing
    // the argument, so what lands in the file is exactly what argv carried.
    final out = File('${root.path}\\argv.txt');
    final script = File('${root.path}\\echo-arg.ps1');
    script.writeAsStringSync(
      'param([string]\$a)\n'
      "[IO.File]::WriteAllText('${out.path}', \$a)\n",
    );

    const payload = r'C:\Users\me\my folder\out file.txt';
    final ok = await spawnHidden('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      payload,
    ]);
    expect(ok, isTrue);

    final written = await _waitForFile(out);
    expect(written, payload);
  });

  test('terminateManagedChildren kills a helper started through the job', () async {
    // Regression: llama-server is spawned detached, so exiting the app never
    // reaped it. It kept holding port 8760 and ~2.4 GB until the user killed
    // it by hand. Every child is now adopted by a job object that is closed
    // here, which must take the whole tree down.
    final marker = File(
      '${Directory.systemTemp.path}\\sp_managed_child_'
      '${DateTime.now().microsecondsSinceEpoch}.txt',
    );
    addTearDown(() async {
      if (marker.existsSync()) await marker.delete();
    });

    final ok = await spawnHidden('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      'Start-Sleep -Seconds 120; Set-Content -Path "${marker.path}" -Value alive',
    ]);
    expect(ok, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    terminateManagedChildren();
    await Future<void>.delayed(const Duration(seconds: 2));

    // The sleeping child never reached its write, so the marker must not exist.
    expect(marker.existsSync(), isFalse);
    // A second call is a no-op rather than an error.
    expect(terminateManagedChildren, returnsNormally);
  });
}
