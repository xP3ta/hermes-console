// «Crear repositorio» (git mock s2, D2 a): the server has no
// `/api/git/init` (upstream limit), so a folder becomes a repository with
// a plain `git init` over the SSH channel Console already uses for the
// Terminal and the Files. No commit of Hermes, no worktree.
library;

import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/widgets.dart';

import '../../main.dart' show HermesAppState;
import '../services/herdr_status.dart' show SshRemoteResult;
import '../services/ssh_compose_uploads.dart' show sshShellQuote;
import '../services/ssh_session_service.dart';
import '../widgets/ssh_host_key_dialog.dart';

/// Makes the folder at a path a Git repository; throws when it could not.
typedef WorkGitInit = Future<void> Function(String path);

/// Runs [command] on an SSH `execute` channel with [script] on its stdin.
typedef WorkScriptRunner =
    Future<SshRemoteResult> Function(String command, String script);

/// The one line the SSH channel runs, whatever the path: a POSIX shell
/// reading its script from stdin. The user's login shell (fish, tcsh,
/// nushell, cmd, PowerShell…) only ever sees these two words; the path
/// goes to `sh` itself.
const String gitInitShell = 'sh -s';

/// Control characters (C0, DEL, C1), invisible marks (soft hyphen, zero
/// widths, word joiner, BOM), line and paragraph separators and direction
/// marks: the dialog would show a path other than the one that runs.
final RegExp _hiddenMarks = RegExp(
  '[\u0000-\u001F\u007F-\u009F\u00AD\u061C\u200B-\u200F'
  '\u2028-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]',
);

/// Exit code of the script when the server has no `git` (`sh` itself,
/// missing, gives 127; a missing `git` would give 127 too without it).
const int gitInitNoGitCode = 200;

/// The script written to `sh -s`: first a check that `git` is there
/// (else [gitInitNoGitCode]), then `git -C <path> init --quiet`, every
/// argument single-quoted ([sshShellQuote], POSIX `sh` reads it), so any
/// character of the path stays part of it. Null for a path that is not
/// absolute or carries a NUL, a line break, or an invisible or direction
/// mark.
String? gitInitCommand(String path) {
  if (!path.startsWith('/') ||
      path.contains('\u0000') ||
      path.contains('\n') ||
      path.contains('\r') ||
      path.contains(_hiddenMarks)) {
    return null;
  }
  final line = ['git', '-C', path, 'init', '--quiet'].map(sshShellQuote);
  return 'command -v git >/dev/null 2>&1 || exit $gitInitNoGitCode\n'
      '${line.join(' ')}\n';
}

/// The SSH server ran no `sh` (127 from a POSIX one, 9009 from cmd.exe).
final class WorkGitInitNoShell implements Exception {
  const WorkGitInitNoShell();
}

/// The SSH server has `sh` but no `git` in its PATH.
final class WorkGitInitNoGit implements Exception {
  const WorkGitInitNoGit();
}

/// `git init` of [path] through [run]: only [gitInitShell] on the
/// channel, the script on its stdin.
Future<void> runGitInit(String path, WorkScriptRunner run) async {
  final script = gitInitCommand(path);
  if (script == null) throw ArgumentError.value(path, 'path');
  final result = await run(gitInitShell, script);
  final code = result.exitCode;
  if (code == gitInitNoGitCode) throw const WorkGitInitNoGit();
  if (code == 127 || code == 9009) throw const WorkGitInitNoShell();
  if (code != 0) throw StateError('git init failed');
}

/// The SSH `git init` of [connectionId], or null without an SSH profile
/// (then «Crear repositorio» is not offered). It runs on the terminal's
/// client when that one is ready, else on a client of its own, opened for
/// it (host key asked like the terminal does) and closed after.
Future<WorkGitInit?> sshWorkGitInit(
  BuildContext context,
  String connectionId,
) async {
  final app = context.findAncestorStateOfType<HermesAppState>();
  if (app == null) return null;
  try {
    if (await app.sshManager.loadConfig(connectionId) == null) return null;
  } catch (_) {
    return null;
  }
  return (path) async {
    if (gitInitCommand(path) == null) throw ArgumentError.value(path, 'path');
    final session = app.sshSessions.of(connectionId);
    final shared =
        session != null && session.phase.value == SshSessionPhase.ready
        ? session.client
        : null;
    SSHClient? own;
    try {
      final client =
          shared ??
          (own = await app.sshManager.connect(
            connectionId,
            onHostKey: (prompt) async => context.mounted
                ? await showSshHostKeyDialog(context, prompt)
                : false,
          ));
      if (own != null) {
        await own.authenticated.timeout(const Duration(seconds: 15));
      }
      await runGitInit(
        path,
        (command, script) =>
            SshSessionService.runRemote(client, command, stdin: script),
      );
    } finally {
      own?.close();
    }
  };
}
