// The Hermes Dashboard bridge to Console Agents (plugin `console-agents`),
// as one isolated contract: every path, header, marker, state and setup
// command the app relies on lives here and nowhere else, so a change after
// the plugin's security review is a change to this file (and its tests).
//
// Source: console-agents `docs/PLUGIN.md` §2 (bridge 1, protocol 1),
// `docs/DESPLIEGUE.md` and `deploy/` at work/hermes-plugin 82a4763 (the
// plugin's review-1 and review-2 hardening: socket folder handed to root
// after the bind, `main.pid`, a self-checked socket, `hermes_user`, ticket in
// the header only, nothing run as the service account with its HOME; and a
// binary path only root can change, since the unit runs it as root; every
// file copied by root with `install -T`, and an update that starts by
// building). The
// answers were recorded from the plugin at 494b0f2 on an isolated Hermes
// 0.23.4 (gated and loopback;
// `test/console_agents/support/fake_console_agents_server.dart`); 8c01df0
// keeps every path, body, `via`, `service` value and close code. `untrusted`
// may now be momentary, while the service starts: it is asked again like
// `not_running`.
//
// Personal mode (plugin 1.1.0, `docs/PROTOCOL.md` §9 and `docs/PLUGIN.md`
// §6 at work/personal-mode 25ccc45): `/v1/status` adds `mode`,
// `installed_version` and `restart_required`; the ticket is bought with any
// Dashboard sign-in; agents carry `min_version`; `agents.list` takes
// `refresh`; a signed-out agent is listed unavailable and its
// `session.create` is not refused. §9.5: `request_id` is opaque; the agents
// the plugin cannot check support only `full` and start switched off;
// `session.error` may be `resume_failed`, `mode_unsupported`,
// `start_refused` or `too_long` and carry `code`; history pages may be short
// with `more`; switching the plugin off closes sockets with 4403
// `plugin disabled`.
//
// Nothing here is a secret: the ticket header *name* is, its value never is.
library;

/// What the app knows about the plugin bridge.
abstract final class ConsoleAgentsBridgeContract {
  /// Hermes mounts a plugin's routes under `/api/plugins/<name>`.
  static const String pluginName = 'console-agents';

  /// Base path on the Dashboard origin (PLUGIN.md §2).
  static const String basePath = '/api/plugins/$pluginName';

  /// `GET` with the Hermes Bearer: is the plugin there, and its service?
  static const String statusPath = '/v1/status';

  /// `POST` with the Hermes Bearer: a one-use, 30 s service ticket.
  static const String ticketPath = '/v1/ws-ticket';

  /// WebSocket upgrade. The ticket rides in [ticketHeader], never in the
  /// query (PLUGIN.md §2.3: header only; a `?ticket=` is ignored and the
  /// socket closed 4401). The upgrade never follows a redirect: dart:io
  /// would copy this header to the `Location`'s origin.
  static const String webSocketPath = '/v1/ws';

  static const String ticketHeader = 'X-Console-Agents-Ticket';

  /// Every answer of the plugin itself carries `"via": viaMarker`; Hermes'
  /// own answers (404 «plugin not found», 401) never do. Only a body with
  /// it is believed to come from the plugin.
  static const String viaKey = 'via';
  static const String viaMarker = 'console-agents-bridge';

  /// The bridge contract version this app speaks (`bridge` in the status).
  static const int bridgeVersion = 1;

  /// The service protocol this app speaks (`protocol` in the status; the
  /// same number `gateway.ready` announces, PROTOCOL.md).
  static const int protocolVersion = 1;

  /// Where the service's socket lives by default (PLUGIN.md §3.1). Shown in
  /// the setup steps only.
  static const String serviceSocket = '/run/console-agents/agents.sock';
}

/// `service` of `GET /v1/status` (PLUGIN.md §2.1). [unknown] for a value
/// this app does not know: shown with a generic text, never echoed.
enum ConsoleAgentsBridgeService {
  ready('ready'),
  notInstalled('not_installed'),
  notRunning('not_running'),
  untrusted('untrusted'),
  unhealthy('unhealthy'),
  timeout('timeout'),
  unsupported('unsupported'),
  unknown('');

  const ConsoleAgentsBridgeService(this.wire);
  final String wire;

  static ConsoleAgentsBridgeService of(Object? raw) {
    for (final s in values) {
      if (s != unknown && s.wire == raw) return s;
    }
    return unknown;
  }
}

/// A published install reference for the plugin: a git URL Hermes can
/// clone, the plugin's subdirectory and a full 40-hex commit
/// (`hermes plugins install "<url>#<subdir>" --ref <sha>`, PLUGIN.md §3.2).
final class ConsoleAgentsPluginRelease {
  const ConsoleAgentsPluginRelease({
    required this.gitUrl,
    required this.subdirectory,
    required this.commit,
  });

  final String gitUrl;
  final String subdirectory;
  final String commit;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{40}$');

  /// Hermes refuses anything but a full SHA for `--ref`; an https URL is
  /// the only kind the app would ever show for a published release.
  bool get valid =>
      _sha.hasMatch(commit) &&
      gitUrl.startsWith('https://') &&
      !gitUrl.contains(' ') &&
      subdirectory.isNotEmpty;
}

/// The published reference, or null while there is none.
///
/// **Null on purpose (1.5.0):** no repository with the plugin is published,
/// so the app invents neither a URL nor a commit: the shared-server steps
/// show placeholders the server's owner fills in, and «Activate» in
/// Settings › Agents installs only from the source the person typed or the
/// build was given (`console_agents_install.dart`).
const ConsoleAgentsPluginRelease? consoleAgentsPluginRelease = null;

/// The exact setup commands (PLUGIN.md §3, DESPLIEGUE.md), not localized:
/// they are typed on the server. Placeholders in angle brackets.
///
/// One block per step, in the order of ccode's assistant
/// (`src/agents/bridgeContract.json` at 68e52a2) and DESPLIEGUE.md: ptrace
/// (0), service (1–5), sign-in (6), check and unit (7–8), checks (8), the
/// plugin (§3.2), its update (§3.2) and removal (§3.4). They are pasted in
/// that order from a checkout of the console-agents repository: the paths
/// `target/release/…`, `docs/…` and `deploy/…` are relative to it, so
/// everything that moves to `/` does it in a subshell.
///
/// Mandatory conditions of DESPLIEGUE kept here:
/// - condition 1: the unit runs the binary as root, so it is installed only
///   between two `deploy/check-root-path.sh` checks chained with `&&`
///   ([service], [updateService]); the unit's first `ExecStartPre` checks
///   the path again at each start ([check]);
/// - step 0: `ptrace_scope` ≥ 1 ([ptrace]);
/// - condition 7: nothing runs as the service account with the HOME the
///   agents write except the root-owned `check`, always with `env -i` from
///   `/` ([login], [unit], [project]);
/// - step 8: the unit as shipped (`Type=notify`, the socket folder handed to
///   root, `main.pid`), checked in [check].
abstract final class ConsoleAgentsSetupCommands {
  /// DESPLIEGUE.md step 0. The block is pasted whole, so it writes only when
  /// the server is below 1 and no sysctl file mentions it (the status of
  /// `grep -rs` alone is 2 when one of the folders is missing, hence the
  /// second `grep`), never lowers a stricter 2 or 3 and never reloads every
  /// file. After the `fi` it lists the files again and reads the value
  /// again: a file named after `60-ptrace-scope.conf` that sets 0 wins at
  /// the next boot (the note says so).
  static const String ptrace = r'''
if [ "$(cat /proc/sys/kernel/yama/ptrace_scope)" -lt 1 ]; then
  if grep -rs ptrace_scope /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d /usr/local/lib/sysctl.d /usr/lib/sysctl.d | grep .; then
    echo 'The files above mention ptrace_scope: set 1 there (docs/DESPLIEGUE.md, step 0).'
  else
    echo 'kernel.yama.ptrace_scope = 1' | sudo tee /etc/sysctl.d/60-ptrace-scope.conf
    sudo sysctl -p /etc/sysctl.d/60-ptrace-scope.conf
  fi
fi
grep -rs ptrace_scope /etc/sysctl.conf /etc/sysctl.d /run/sysctl.d /usr/local/lib/sysctl.d /usr/lib/sysctl.d
cat /proc/sys/kernel/yama/ptrace_scope''';

  /// Service, as a person with sudo, from a checkout of the console-agents
  /// repository (DESPLIEGUE.md steps 1–5).
  static const String service = r'''
cargo build --release
sudo useradd --system --user-group --home-dir /var/lib/console-agents --no-create-home --shell /usr/sbin/nologin console-agents
sudo install -d -o root -g console-agents -m 0750 /etc/console-agents
sudo install -d -o console-agents -g console-agents -m 0700 /var/lib/console-agents
sudo install -d -o root -g root -m 0755 /srv/console-agents
sudo install -d -o console-agents -g console-agents -m 0750 /srv/console-agents/projects
sh deploy/check-root-path.sh -d /usr/local/bin &&
  sudo install -T -o root -g root -m 0755 target/release/console-agents /usr/local/bin/console-agents &&
  sh deploy/check-root-path.sh -f /usr/local/bin/console-agents
sudo install -D -T -o root -g root -m 0644 docs/DESPLIEGUE.md /usr/local/share/doc/console-agents/DESPLIEGUE.md
sudo npm install -g --prefix /usr/local opencode-ai
sudo install -T -o root -g console-agents -m 0640 deploy/config.example.toml /etc/console-agents/config.toml
sudoedit /etc/console-agents/config.toml''';

  /// What `/etc/console-agents/config.toml` needs for the bridge
  /// (DESPLIEGUE.md step 5): the socket, `listen = []` when only the bridge
  /// is wanted and, under `[auth]`, the account that runs Hermes. The example
  /// ships these keys (the account as a placeholder, and the service does not
  /// start with an account that does not exist) with its own `[auth]`, so the
  /// block says to edit them: appended, a second `[auth]` would not parse and
  /// the top-level keys would be read as part of it. No URL here: the
  /// example's `hermes_url` (a literal loopback IP) is the right one for a
  /// Hermes on the same server.
  static const String serviceConfig =
      '# Already in the example: check or set these values, do not append.\n'
      'listen_unix = "${ConsoleAgentsBridgeContract.serviceSocket}"\n'
      '# Only the Dashboard bridge (DESPLIEGUE.md step 5). Direct clients\n'
      '# too? Keep "127.0.0.1:9131" in it (plus the server\'s tailnet IP\n'
      '# for Tailscale clients).\n'
      'listen = []\n'
      '\n'
      '[auth]\n'
      '# the account that runs Hermes, never "console-agents":\n'
      "#   ps -o user= -p \$(pgrep -f 'hermes dashboard' | head -1)\n"
      'hermes_user = "<hermes-account>"\n'
      '# Hermes not on port 9119? Set its port in SocketBindDeny= of the unit too.';

  /// DESPLIEGUE.md step 6: the agent signs in with an empty HOME the agents
  /// cannot write, made anew, from `/` in a subshell, and only the
  /// credential file is copied, as the service account. The same to sign in
  /// again later. The `login` an agent row or a «signed out» notice carries
  /// (PROTOCOL §3) is the agent's own command: it runs inside this block,
  /// never on its own as the service account.
  static const String login = r'''
(
  cd /
  sudo rm -rf /var/lib/console-agents-login
  sudo install -d -o console-agents -g console-agents -m 0700 /var/lib/console-agents-login
  sudo -u console-agents env -i PATH=/usr/local/bin:/usr/bin:/bin TERM="$TERM" \
    HOME=/var/lib/console-agents-login opencode auth login
  sudo -u console-agents env -i PATH=/usr/bin:/bin HOME=/nonexistent sh -c '
    umask 077
    mkdir -p /var/lib/console-agents/.local/share/opencode
    cp /var/lib/console-agents-login/.local/share/opencode/auth.json /var/lib/console-agents/.local/share/opencode/auth.json'
  sudo rm -r /var/lib/console-agents-login
)''';

  /// DESPLIEGUE.md steps 7–8: `check` from `/` with `env -i` (the root-owned
  /// binary, the only exception to condition 7), then the unit as shipped.
  /// `/run/console-agents` is never made or removed by hand: systemd makes
  /// it when the unit starts, and `check` only warns that it is missing
  /// (the note says so). The service makes its own `state` folder (step 2
  /// no longer names it).
  static const String unit = r'''
(cd / && sudo -u console-agents env -i PATH=/usr/bin:/bin HOME=/var/lib/console-agents /usr/local/bin/console-agents check --config /etc/console-agents/config.toml)
sudo install -T -o root -g root -m 0644 deploy/console-agents.service /etc/systemd/system/console-agents.service
sudo systemctl daemon-reload
sudo systemd-analyze security --no-pager console-agents
sudo systemctl enable --now console-agents''';

  /// `GET /v1/health` of the service through the bridge's own socket
  /// (DESPLIEGUE.md step 8, the `listen = []` case), with the person's own
  /// account, never sudo, and only after the ownership checks: an answer
  /// does not authenticate the service (the plugin does, comparing the
  /// socket's pid with `main.pid`). Its host part is only the `Host` header
  /// curl sends over the socket, never a network address: the one URL the
  /// setup steps show (a test admits exactly this one).
  static const String healthCheck =
      'curl -s --unix-socket ${ConsoleAgentsBridgeContract.serviceSocket} '
      'http://console-agents/v1/health';

  /// What [healthCheck] answers when the service is fine.
  static const String healthAnswer = '{"ok":true,"service":"console-agents"}';

  /// Checks on the server (PLUGIN.md §3.3, DESPLIEGUE.md steps 0 and 8),
  /// each with its expected answer after `#`. The folder must be root's and
  /// `main.pid` the unit's main process, else the plugin answers
  /// `untrusted` and sends nothing. The last command proves that this host
  /// enforces `SocketBindDeny`.
  static const String check =
      'cat /proc/sys/kernel/yama/ptrace_scope   # 1 or higher\n'
      '$_checkOwnership\n'
      '$healthCheck   # $healthAnswer\n'
      '$_checkRest';

  static const String _checkOwnership = r'''
stat -c '%U %G %a' /run/console-agents   # root root 755
stat -c '%U %a' /run/console-agents/agents.sock   # console-agents 666
stat -c '%U %a' /run/console-agents/main.pid   # root 644
cat /run/console-agents/main.pid; systemctl show -p MainPID --value console-agents   # the same number
sudo ss -xlp | grep agents.sock   # console-agents, with that pid
systemctl show -p Type,NotifyAccess console-agents   # Type=notify NotifyAccess=main
systemctl show -p ExecStartPost,ExecReload,ExecStop,ExecStopPost console-agents   # only publish-main-pid
systemctl show -p ExecStartPre console-agents   # /bin/sh first, then check
sh deploy/check-root-path.sh -f /usr/local/bin/console-agents && echo 'root-only path'   # root-only path''';

  static const String _checkRest = r'''
systemctl status --no-pager console-agents
sudo journalctl -u console-agents -n 50 --no-pager   # "the unix socket is this process' own"
P=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
sudo systemd-run --quiet --wait --pipe -p User=console-agents -p SocketBindDeny=tcp:$P /usr/bin/python3 -I -c "
import socket, sys
try:
    socket.socket().bind(('127.0.0.1', $P)); print('NO SE APLICA: el bind funcionó'); sys.exit(1)
except PermissionError:
    print('se aplica: bind denegado')"''';

  /// `"<url>#<subdir>"` and the commit, from a valid [release] or the
  /// placeholders the person fills in.
  static (String, String) _source(ConsoleAgentsPluginRelease? release) =>
      release != null && release.valid
      ? ('${release.gitUrl}#${release.subdirectory}', release.commit)
      : ('<repo-git-url>#plugin/console-agents', '<40-hex-commit>');

  /// Plugin, as the account that runs the Hermes Dashboard (no sudo).
  static String plugin([ConsoleAgentsPluginRelease? release]) {
    final (source, ref) = _source(release);
    return 'hermes plugins install "$source" --ref $ref --no-enable\n'
        'hermes plugins enable ${ConsoleAgentsBridgeContract.pluginName}';
  }

  /// Updating the service, as a person with sudo, from the same checkout at
  /// the new reviewed commit (DESPLIEGUE.md, «Actualizar una instalación»).
  /// Its own block: repeating step 1 would overwrite the edited
  /// `config.toml` with the example, and the `enable --now` of step 3
  /// restarts nothing. One `&&` chain builds, stops the service, checks the
  /// binary's path, installs the binary and the unit and starts it: a failed
  /// build stops and installs nothing, and after a later failure the service
  /// stays stopped. Then `cmp` confirms that the running process is the new
  /// binary. The unit is replaced too, so a `SocketBindDeny=` port other than
  /// 9119 is set in `deploy/` first (the note says so).
  static const String updateService = r'''
cargo build --release &&
  sudo systemctl stop console-agents &&
  sh deploy/check-root-path.sh -d /usr/local/bin &&
  sudo install -T -o root -g root -m 0755 target/release/console-agents /usr/local/bin/console-agents &&
  sh deploy/check-root-path.sh -f /usr/local/bin/console-agents &&
  sudo install -T -o root -g root -m 0644 deploy/console-agents.service /etc/systemd/system/console-agents.service &&
  sudo systemctl daemon-reload &&
  sudo systemctl start console-agents
pid=$(systemctl show -p MainPID --value console-agents)
sudo cmp "/proc/$pid/exe" target/release/console-agents && echo "process $pid runs the new binary"''';

  /// Moving the pinned plugin to another commit (PLUGIN.md §3.2:
  /// `hermes plugins update` does not move a pinned plugin), as the account
  /// that runs the Dashboard, after [updateService]. The Dashboard
  /// is restarted afterwards (the note says so): the module it already
  /// imported stays mounted until then.
  static String update([ConsoleAgentsPluginRelease? release]) {
    final (source, ref) = _source(release);
    return 'hermes plugins install "$source" --ref $ref --force';
  }

  /// A new project folder (DESPLIEGUE.md, «Proyectos»): cloned as the
  /// service account with neither its HOME nor its git configuration, so no
  /// hook or template an agent left behind runs outside the unit. The person
  /// fills in the address of a repository they trust.
  static const String project = r'''
(
  cd /
  sudo -u console-agents env -i PATH=/usr/bin:/bin HOME=/nonexistent GIT_CONFIG_GLOBAL=/dev/null \
    GIT_TERMINAL_PROMPT=0 git -c core.hooksPath=/dev/null clone --template= \
    <repo-url> /srv/console-agents/projects/app
)''';

  /// Undo (PLUGIN.md §3.4).
  static const String remove =
      'hermes plugins disable ${ConsoleAgentsBridgeContract.pluginName}\n'
      'hermes plugins remove ${ConsoleAgentsBridgeContract.pluginName}';
}
