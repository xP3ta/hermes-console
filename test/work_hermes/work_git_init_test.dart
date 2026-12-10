// «Crear repositorio» writes `git -C <path> init --quiet` to the stdin of
// `sh -s`. Checked with a real POSIX shell reading that stdin: each
// hostile path comes back as the one argument after `-C`, and nothing in
// it runs (no file `p` is made in the shell's folder).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/work_hermes/work_git_init.dart';

/// What `sh -s` does with [script] in a fresh folder, `git` replaced by a
/// function that prints its arguments one a line: those arguments, and
/// whether anything made a file `p` there.
Future<(List<String>, bool)> _shOf(String script) async {
  final dir = await Directory.systemTemp.createTemp('git-init-');
  addTearDown(() => dir.delete(recursive: true));
  final sh = await Process.start('sh', ['-s'], workingDirectory: dir.path);
  sh.stdin.write("git() { printf '%s\\n' \"\$@\"; }\n$script");
  await sh.stdin.close();
  final out = await sh.stdout.transform(const SystemEncoding().decoder).join();
  expect(await sh.exitCode, 0);
  final args = out.substring(0, out.length - 1).split('\n');
  return (args, File('${dir.path}/p').existsSync());
}

void main() {
  const hostile = [
    '/srv/mi repo',
    "/srv/it's 'two'",
    '/srv/a;touch p',
    r'/srv/$(touch p)',
    '/srv/`touch p`',
    '/srv/R&D & touch p',
    '/home/u/100% | touch p',
    r'/x\y',
    r"/x\';touch p;#",
    r'/x\\" > p',
    '/srv/canción ñandú',
  ];

  for (final path in hostile) {
    test('sh -s: one argument, nothing run: $path', () async {
      final (args, made) = await _shOf(gitInitCommand(path)!);
      expect(args, ['-C', path, 'init', '--quiet']);
      expect(made, isFalse);
    });
  }

  test('& and % (cmd.exe never sees the path) are folders too', () {
    expect(gitInitCommand('/srv/R&D'), isNotNull);
    expect(gitInitCommand('/home/u/100%'), isNotNull);
    expect(gitInitCommand(r'/srv/a\b'), isNotNull);
  });

  test('a relative path, a line break or a NUL is refused', () {
    expect(gitInitCommand('srv/repo'), isNull);
    expect(gitInitCommand('/srv/a\nrm -rf /'), isNull);
    expect(gitInitCommand('/srv/a\rb'), isNull);
    expect(gitInitCommand('/srv/a\u0000b'), isNull);
  });

  // The dialog shows the path it runs: no invisible or direction marks.
  for (final mark in const [
    '\u202A',
    '\u202E',
    '\u2066',
    '\u2069',
    '\u200B',
    '\u200F',
    '\u061C',
    '\uFEFF',
    '\u2028',
    '\u2029',
    '\u2060',
    '\u2064',
    '\u00AD',
    '\u0009',
    '\u001B',
    '\u007F',
    '\u0085',
    '\u009F',
  ]) {
    test(
      'an invisible mark is refused: ${mark.codeUnitAt(0).toRadixString(16)}',
      () {
        expect(gitInitCommand('/srv/a${mark}b'), isNull);
      },
    );
  }
}
