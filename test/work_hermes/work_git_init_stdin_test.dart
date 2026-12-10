// The SSH channel of «Crear repositorio» runs `sh -s` and nothing else,
// whatever the path: the path only travels on stdin, so the user's login
// shell never reads it. A server without `sh` is said apart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/herdr_status.dart'
    show SshRemoteResult;
import 'package:hermes_android/core/services/ssh_compose_uploads.dart'
    show sshShellQuote;
import 'package:hermes_android/core/work_hermes/work_git_init.dart';

/// [command] run as a real `/bin/sh -s` with [script] on stdin and only
/// [path] as its PATH: the SSH server's shell, here.
Future<SshRemoteResult> _realSh(
  String command,
  String script, {
  required String path,
}) async {
  expect(command, 'sh -s');
  final sh = await Process.start(
    '/bin/sh',
    ['-s'],
    environment: {'PATH': path},
    includeParentEnvironment: false,
  );
  sh.stdin.write(script);
  await sh.stdin.close();
  await sh.stdout.drain<void>();
  await sh.stderr.drain<void>();
  return SshRemoteResult(stdout: '', exitCode: await sh.exitCode);
}

void main() {
  test('sh without git in its PATH is «no git», not «no sh»', () async {
    final empty = await Directory.systemTemp.createTemp('no-git-');
    addTearDown(() => empty.delete(recursive: true));
    Object? error;
    try {
      await runGitInit(
        '/srv/repo',
        (command, script) => _realSh(command, script, path: empty.path),
      );
    } on Object catch (e) {
      error = e;
    }
    expect(error, isNotNull);
    expect(error, isNot(isA<WorkGitInitNoShell>()));
    expect(error.runtimeType.toString(), 'WorkGitInitNoGit');
  });

  test('with git in its PATH the same script runs it', () async {
    final bin = await Directory.systemTemp.createTemp('with-git-');
    addTearDown(() => bin.delete(recursive: true));
    // The fake git writes down what it was asked, one argument a line
    // (no PATH there: builtins only).
    final git = File('${bin.path}/git')
      ..writeAsStringSync(
        '#!/bin/sh\nprintf \'%s\\n\' "\$@" > "\${0%/*}/args"\n',
      );
    await Process.run('/bin/chmod', ['+x', git.path]);
    await runGitInit(
      '/srv/repo',
      (command, script) => _realSh(command, script, path: bin.path),
    );
    expect(File('${bin.path}/args').readAsLinesSync(), [
      '-C',
      '/srv/repo',
      'init',
      '--quiet',
    ]);
  });

  test('the channel runs exactly `sh -s`; the path is on stdin', () async {
    for (final path in const [
      '/srv/repo',
      "/x\\';touch p;#",
      '/srv/R&D | calc',
      '/home/u/100%',
      r'/srv/$(id)',
    ]) {
      final lines = <(String, String)>[];
      await runGitInit(path, (command, script) async {
        lines.add((command, script));
        return const SshRemoteResult(stdout: '', exitCode: 0);
      });
      // The channel's line is those two words; the path, quoted for
      // `sh`, travels in the script, after the check that git is there.
      expect(lines.single.$1, 'sh -s');
      final script = lines.single.$2;
      expect(script, startsWith('command -v git '));
      expect(
        script,
        endsWith("'git' '-C' ${sshShellQuote(path)} 'init' '--quiet'\n"),
      );
    }
  });

  test('no `sh` there (127, 9009) is said apart; other codes fail', () {
    for (final code in const [127, 9009]) {
      expect(
        runGitInit(
          '/srv/repo',
          (_, _) async => SshRemoteResult(stdout: '', exitCode: code),
        ),
        throwsA(isA<WorkGitInitNoShell>()),
      );
    }
    expect(
      runGitInit(
        '/srv/repo',
        (_, _) async => const SshRemoteResult(stdout: '', exitCode: 1),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('a refused path never reaches the channel', () async {
    var ran = false;
    await expectLater(
      runGitInit('srv/relative', (_, _) async {
        ran = true;
        return const SshRemoteResult(stdout: '', exitCode: 0);
      }),
      throwsArgumentError,
    );
    expect(ran, isFalse);
  });
}
