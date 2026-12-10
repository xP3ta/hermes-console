// «Terminal» of a thread inside its pane (mock f5): the app's own terminal,
// in the thread's folder, with the key row (Ctrl, Esc, Tab, arrows) and the
// quick commands under it. Where the shell comes from, in this order:
//   1. a thread on this server, with the app's SSH to it configured: that
//      SSH terminal (the one of the chat's workspace), `cd` into the folder;
//   2. a thread on an SSH computer, with the app's SSH to this server and
//      the plugin's `host_shell`: the same terminal runs the exact command
//      `work.shell.via_server` gives (`ssh -t` with the confirmed key);
//   3. otherwise, with the plugin's `work_terminal`: the shell at the
//      dashboard's address (`work_terminal_socket.dart`), no SSH needed.
// Without any of them the pane says why and offers to set SSH up.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../main.dart' show HermesAppState;
import '../../../browser/in_app_browser_policy.dart' show isLoopbackBrowserUrl;
import '../../../browser/ssh_terminal_link.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart' show HermesAction, HermesMenuButton;
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../screens/ssh_screen.dart';
import '../../../screens/ssh_terminal_screen.dart';
import '../../../services/ssh_manager.dart' show SshConfig;
import '../../../services/ssh_terminal_input.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/terminal_palette.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/ssh_terminal_controls.dart';
import '../../../widgets/ssh_terminal_surface.dart';
import '../../../widgets/workspace/chat_workspace_host.dart'
    show ChatWorkspacePaneScope, ChatWorkspaceToolbar;
import '../../console_agents_errors.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_terminal_socket.dart';
import '../agents_texts.dart';
import 'work_hosts_screen.dart' show openWorkHosts;
import 'work_panes.dart' show workQuickCommands, workTerminalLine;
import 'work_scope.dart';

/// Test seam: whether the app has SSH to [connectionId] configured.
@visibleForTesting
Future<bool> Function(String connectionId)? debugWorkSshConfigured;

/// Test seam: the app's SSH terminal shown in the pane, typing
/// [initialCommand] once.
@visibleForTesting
Widget Function(SavedConnection connection, String? initialCommand)?
debugWorkSshTerminal;

/// Test seam: what a quick command sends to the app's SSH terminal.
@visibleForTesting
void Function(String connectionId, String line)? debugWorkSshSend;

/// Test seam: the socket of the terminal at the dashboard's address.
@visibleForTesting
WorkTerminalChannelFactory? debugWorkTerminalChannel;

/// Where the pane's shell comes from.
enum WorkTerminalSource {
  /// The app's SSH to this server, in the thread's folder.
  ssh,

  /// The app's SSH to this server, running `work.shell.via_server`.
  viaServer,

  /// `work.terminal` at the dashboard's address.
  dashboard,

  /// Nothing available.
  none,
}

/// Picks the source in the order of the plugin's guide (§10.19 a).
WorkTerminalSource workTerminalSourceFor({
  required bool sshHost,
  required bool sshConfigured,
  required bool hostShell,
  required bool workTerminal,
  required bool readOnly,
}) {
  if (!sshHost && sshConfigured) return WorkTerminalSource.ssh;
  // The plugin's shell and ticket are owner-only writes.
  if (readOnly) return WorkTerminalSource.none;
  if (sshHost && sshConfigured && hostShell) {
    return WorkTerminalSource.viaServer;
  }
  if (workTerminal) return WorkTerminalSource.dashboard;
  return WorkTerminalSource.none;
}

class WorkTerminalPane extends StatefulWidget {
  const WorkTerminalPane({required this.scope, required this.work, super.key});

  final WorkScope scope;
  final Work work;

  @override
  State<WorkTerminalPane> createState() => _WorkTerminalPaneState();
}

class _WorkTerminalPaneState extends State<WorkTerminalPane> {
  WorkTerminalSource? _source;

  /// The command `work.shell` gave, for [WorkTerminalSource.viaServer].
  String? _viaCommand;
  Object? _shellError;
  bool _sshConfigured = false;
  SshConfig? _sshConfig;

  /// Bumped to open the embedded SSH terminal again after it closed.
  int _sshGeneration = 0;

  SavedConnection get _connection => widget.scope.connection;

  @override
  void initState() {
    super.initState();
    // After mounting: the app's SSH settings are looked up from the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_decide());
    });
  }

  Future<bool> _configured() async {
    final seam = debugWorkSshConfigured;
    if (seam != null) return seam(_connection.id);
    final app = context.findAncestorStateOfType<HermesAppState>();
    final config = await app?.sshManager.loadConfig(_connection.id);
    _sshConfig = config;
    return config != null;
  }

  Future<void> _decide() async {
    final configured = await _configured();
    if (!mounted) return;
    final feed = widget.scope.feed;
    var source = workTerminalSourceFor(
      sshHost: widget.work.host.isSsh,
      sshConfigured: configured,
      hostShell: feed.supports(WorkFeature.hostShell),
      workTerminal: feed.supports(WorkFeature.workTerminal),
      readOnly: widget.scope.readOnly,
    );
    String? command;
    Object? error;
    if (source == WorkTerminalSource.viaServer) {
      try {
        final shell = await feed.run(
          (client) => client.workShell(widget.work.id),
        );
        command = shell.viaServerCommand;
        if (command == null ||
            command.isEmpty ||
            RegExp(r'[\x00-\x1f\x7f]').hasMatch(command)) {
          command = null;
        }
      } on Object catch (e) {
        error = e;
      }
      if (command == null) {
        // The URL terminal still reaches that computer through the server.
        source =
            feed.supports(WorkFeature.workTerminal) && !widget.scope.readOnly
            ? WorkTerminalSource.dashboard
            : WorkTerminalSource.none;
      }
    }
    if (!mounted) return;
    setState(() {
      _sshConfigured = configured;
      _source = source;
      _viaCommand = command;
      _shellError = source == WorkTerminalSource.none ? error : null;
    });
  }

  String? get _initialLine => switch (_source) {
    WorkTerminalSource.ssh => workTerminalLine(widget.work.gitPath),
    WorkTerminalSource.viaServer => _viaCommand,
    _ => null,
  };

  void _sendSsh(String line) {
    final seam = debugWorkSshSend;
    if (seam != null) return seam(_connection.id, line);
    final app = context.findAncestorStateOfType<HermesAppState>();
    app?.sshSessions.send(_connection.id, '$line\n');
  }

  void _quickSsh(String command) {
    // On this server the line goes back into the folder first; on another
    // computer the shell already is there (via `ssh -t … cd`).
    final line = _source == WorkTerminalSource.ssh
        ? workTerminalLine(widget.work.gitPath, command)
        : command;
    if (line != null) _sendSsh(line);
  }

  Future<void> _fullScreen() async {
    final profile = _sshConfig;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        builder: (terminal) => SshTerminalScreen(
          connection: _connection,
          onOpenLink: (uri) => openSshTerminalLink(
            terminal,
            connectionId: _connection.id,
            uri: uri,
            config: () => profile,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    if (source == null) return const Center(child: ConsoleLoader.medium());
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        HermesSpace.x1,
        HermesSpace.x2,
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.work.gitPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.mono.copyWith(
                    color: colors.textSecondary,
                    fontSize: HermesType.supportSize,
                  ),
                ),
                if (source != WorkTerminalSource.none)
                  Text(
                    switch (source) {
                      WorkTerminalSource.ssh => s.hilPTermViaSsh,
                      WorkTerminalSource.viaServer => s.hilPTermViaServer(
                        widget.work.host.label.isNotEmpty
                            ? widget.work.host.label
                            : widget.work.host.id,
                      ),
                      _ => s.hilPTermViaUrl,
                    },
                    key: ValueKey('work-terminal-source-${source.name}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: HermesType.caption.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return Column(
      key: const ValueKey('work-terminal'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Expanded(
          child: switch (source) {
            WorkTerminalSource.ssh ||
            WorkTerminalSource.viaServer => _EmbeddedSshTerminal(
              key: ValueKey('work-terminal-ssh-$_sshGeneration'),
              connection: _connection,
              initialCommand: _initialLine,
              config: () => _sshConfig,
              onQuick: _quickSsh,
              onFullScreen: _fullScreen,
              onReopen: () => setState(() => _sshGeneration++),
            ),
            WorkTerminalSource.dashboard => WorkDashboardTerminal(
              scope: widget.scope,
              work: widget.work,
              sshConfigured: _sshConfigured,
              sshConfig: () => _sshConfig,
            ),
            WorkTerminalSource.none => _NoTerminal(
              scope: widget.scope,
              work: widget.work,
              error: _shellError,
              sshConfigured: _sshConfigured,
            ),
          },
        ),
      ],
    );
  }
}

/// The quick commands (mock f5: `git status`, `npm test`, `git log`), as
/// chips at 48 dp.
class WorkQuickCommands extends StatelessWidget {
  const WorkQuickCommands({
    required this.onCommand,
    this.trailing = const [],
    super.key,
  });

  final ValueChanged<String> onCommand;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
    child: Row(
      children: [
        for (final command in workQuickCommands)
          Padding(
            padding: const EdgeInsets.only(right: HermesSpace.x2),
            child: ActionChip(
              key: ValueKey('work-quick-$command'),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              label: Text(command, style: HermesType.mono),
              onPressed: () => onCommand(command),
            ),
          ),
        ...trailing,
      ],
    ),
  );
}

/// The app's SSH terminal inside the pane: the workspace's terminal screen
/// in its pane mode, with a navigator of its own (it pushes its sessions
/// sheet, Files and Compose) and its controls on this pane's bar.
class _EmbeddedSshTerminal extends StatefulWidget {
  const _EmbeddedSshTerminal({
    required this.connection,
    required this.initialCommand,
    required this.config,
    required this.onQuick,
    required this.onFullScreen,
    required this.onReopen,
    super.key,
  });

  final SavedConnection connection;
  final String? initialCommand;
  final SshConfig? Function() config;
  final ValueChanged<String> onQuick;
  final VoidCallback onFullScreen;
  final VoidCallback onReopen;

  @override
  State<_EmbeddedSshTerminal> createState() => _EmbeddedSshTerminalState();
}

class _EmbeddedSshTerminalState extends State<_EmbeddedSshTerminal> {
  final GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>(
    debugLabel: 'work-terminal',
  );
  final ValueNotifier<ChatWorkspaceToolbar> _toolbar = ValueNotifier(
    ChatWorkspaceToolbar.none,
  );
  final ValueNotifier<int> _unsaved = ValueNotifier(0);
  late final _RootObserver _observer = _RootObserver(
    onRootGone: () => WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _closed = true);
    }),
  );
  bool _closed = false;

  @override
  void dispose() {
    _toolbar.dispose();
    _unsaved.dispose();
    super.dispose();
  }

  Widget _screen(BuildContext context) {
    final seam = debugWorkSshTerminal;
    if (seam != null) return seam(widget.connection, widget.initialCommand);
    return SshTerminalScreen(
      connection: widget.connection,
      initialCommand: widget.initialCommand,
      // A `localhost` link is the server's, as in every terminal of the app.
      onOpenLink: (uri) => openSshTerminalLink(
        context,
        connectionId: widget.connection.id,
        uri: uri,
        config: widget.config,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    if (_closed) {
      return _TerminalMessage(
        key: const ValueKey('work-terminal-closed'),
        text: s.hilPTermClosed,
        action: s.hilPTermOpenAnother,
        onAction: widget.onReopen,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ChatWorkspacePaneScope(
            toolbar: _toolbar,
            unsaved: _unsaved,
            child: Navigator(
              key: _navigator,
              observers: [_observer],
              onGenerateRoute: (settings) =>
                  MaterialPageRoute<void>(settings: settings, builder: _screen),
            ),
          ),
        ),
        ValueListenableBuilder<ChatWorkspaceToolbar>(
          valueListenable: _toolbar,
          builder: (context, toolbar, _) => Padding(
            padding: const EdgeInsets.only(bottom: HermesSpace.x1),
            child: WorkQuickCommands(
              onCommand: widget.onQuick,
              trailing: [
                if (toolbar.onToggleKeys != null)
                  IconButton(
                    key: const ValueKey('work-terminal-keys'),
                    tooltip: s.hilPTermKeys,
                    isSelected: toolbar.keysShown ?? false,
                    onPressed: toolbar.onToggleKeys,
                    icon: const Icon(HIcons.keyboard_outlined),
                  ),
                HermesMenuButton<int>(
                  key: const ValueKey('work-terminal-menu'),
                  tooltip: s.hilMore,
                  icon: const Icon(HIcons.more_horiz_rounded),
                  actions: (_) => [
                    for (final (index, entry) in toolbar.menu.indexed)
                      HermesAction(
                        key: entry.key,
                        value: index,
                        label: entry.label,
                        icon: entry.icon,
                        destructive: entry.destructive,
                      ),
                    HermesAction(
                      key: const ValueKey('work-terminal-full'),
                      value: -1,
                      label: s.hilPTermFullScreen,
                      icon: HIcons.open_in_full_rounded,
                    ),
                  ],
                  onSelected: (value) {
                    if (value == -1) {
                      widget.onFullScreen();
                    } else if (value >= 0 && value < toolbar.menu.length) {
                      toolbar.menu[value].onSelected();
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _RootObserver extends NavigatorObserver {
  _RootObserver({required this.onRootGone});

  final VoidCallback onRootGone;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) onRootGone();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) onRootGone();
  }
}

/// The terminal at the dashboard's address (`work.terminal`), drawn with
/// the app's terminal surface and key row.
class WorkDashboardTerminal extends StatefulWidget {
  const WorkDashboardTerminal({
    required this.scope,
    required this.work,
    this.sshConfigured = false,
    this.sshConfig,
    super.key,
  });

  final WorkScope scope;
  final Work work;
  final bool sshConfigured;
  final SshConfig? Function()? sshConfig;

  @override
  State<WorkDashboardTerminal> createState() => _WorkDashboardTerminalState();
}

class _WorkDashboardTerminalState extends State<WorkDashboardTerminal>
    with WidgetsBindingObserver {
  late final Terminal _terminal = Terminal(maxLines: 5000);
  final ValueNotifier<bool> _ctrl = ValueNotifier(false);
  late final SshKeyModifiers _modifiers = SshKeyModifiers(ctrlArmed: _ctrl);
  late final WorkTerminalSocket _socket = WorkTerminalSocket(
    origin: ConsoleAgentsHub.dashboardOriginOf(widget.scope.connection),
    ticket: () =>
        widget.scope.feed.run((client) => client.workTerminal(widget.work.id)),
    onOutput: _terminal.write,
    onReattached: (truncated) {
      // Rebuild from the server's replay, never append a second copy.
      _terminal.write('\u001bc');
      if (truncated && mounted) {
        _terminal.write('${Strings.of(context).hilPTermTrimmed}\r\n');
      }
    },
    channel: debugWorkTerminalChannel,
  );
  double _fontSize = SshTerminalScreen.fontSize;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _terminal.onOutput = (data) {
      final safe = sshSanitizeTerminalOutput(data);
      if (safe.isEmpty) return;
      _socket.send(_modifiers.apply(safe));
    };
    _terminal.onResize = (cols, rows, _, _) => _socket.resize(cols, rows);
    _socket.addListener(_onSocket);
    // After the first layout, so the shell starts at the pane's size.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _started) return;
      _started = true;
      _socket.resize(_terminal.viewWidth, _terminal.viewHeight);
      unawaited(_socket.open());
    });
  }

  void _onSocket() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.detached:
        _socket.pause();
      case AppLifecycleState.resumed:
        unawaited(_socket.resume());
      default:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _socket.removeListener(_onSocket);
    // The shell keeps running on the server (15 min unseen); «Cerrar el
    // terminal» ends it.
    _socket.dispose();
    _modifiers.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _openLink(Uri uri) {
    final config = widget.sshConfig?.call();
    // A `localhost` link is the server's: without the app's SSH it cannot be
    // reached from the phone, and must not open the phone's own.
    if (config == null && isLoopbackBrowserUrl(uri.toString())) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(Strings.of(context).hilPTermServerLink)),
      );
      return;
    }
    openSshTerminalLink(
      context,
      connectionId: widget.scope.connection.id,
      uri: uri,
      config: () => config,
    );
  }

  String? _endText(Strings s, WorkTerminalEnd end) => switch (end) {
    WorkTerminalEnd.exited => s.hilPTermExited,
    WorkTerminalEnd.gone => s.hilPTermGone,
    WorkTerminalEnd.denied => s.hilPTermDenied,
    WorkTerminalEnd.off => s.hilPTermOff,
    WorkTerminalEnd.capacity => s.hilPTermCapacity,
    WorkTerminalEnd.startFailed => s.hilPTermStartFailed,
    WorkTerminalEnd.tooMany => s.hilPTermTooMany,
    WorkTerminalEnd.refused => s.hilPTermRefused,
    WorkTerminalEnd.lost => s.hilPTermLost,
    WorkTerminalEnd.notFound => s.hilNotFound,
    WorkTerminalEnd.hostUntrusted => s.hilErrHostUntrusted,
    WorkTerminalEnd.forbiddenCwd => s.hilPTermNoFolder,
    WorkTerminalEnd.unsupported => s.hilPTermNoPty,
    WorkTerminalEnd.closed => s.hilPTermClosed,
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final phase = _socket.phase;
    final end = _socket.end;
    final open = phase == WorkTerminalPhase.open;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: SshTerminalSurface(
                  key: const ValueKey('work-terminal-surface'),
                  terminal: _terminal,
                  theme: hermesTerminalTheme(Theme.of(context)),
                  fontSize: _fontSize,
                  modifiers: _modifiers,
                  onFontSize: (size) => setState(() => _fontSize = size),
                  onOpenLink: _openLink,
                  readOnly: !open,
                ),
              ),
              if (phase == WorkTerminalPhase.connecting ||
                  phase == WorkTerminalPhase.idle)
                Positioned(
                  top: HermesSpace.x2,
                  right: HermesSpace.x3,
                  child: Semantics(
                    label: s.hilPTermConnecting,
                    child: const ConsoleLoader.small(),
                  ),
                ),
              if (phase == WorkTerminalPhase.ended && end != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: colors.surface.withValues(alpha: 0.86),
                    child: _TerminalMessage(
                      key: ValueKey('work-terminal-end-${end.name}'),
                      text: _endText(s, end) ?? '',
                      action: switch (end) {
                        WorkTerminalEnd.hostUntrusted => s.hilReview,
                        WorkTerminalEnd.notFound ||
                        WorkTerminalEnd.denied ||
                        WorkTerminalEnd.off ||
                        WorkTerminalEnd.unsupported ||
                        WorkTerminalEnd.forbiddenCwd => null,
                        WorkTerminalEnd.lost ||
                        WorkTerminalEnd.refused ||
                        WorkTerminalEnd.tooMany ||
                        WorkTerminalEnd.capacity => s.commonRetry,
                        _ => s.hilPTermOpenAnother,
                      },
                      onAction: () {
                        if (end == WorkTerminalEnd.hostUntrusted) {
                          unawaited(
                            openWorkHosts(
                              context,
                              widget.scope.connection,
                              hub: widget.scope.hub,
                            ),
                          );
                          return;
                        }
                        _terminal.write('\u001bc');
                        unawaited(_socket.open());
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (open)
          SshTerminalDock(
            terminal: _terminal,
            ctrlArmed: _ctrl,
            modifiers: _modifiers,
            dense: true,
            // Hilos' screens keep the 48 dp touch rule.
            pillHeight: HermesSpace.tap,
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: HermesSpace.x1),
          child: WorkQuickCommands(
            onCommand: (command) {
              if (open) _socket.send('$command\r');
            },
            trailing: [
              HermesMenuButton<String>(
                key: const ValueKey('work-terminal-menu'),
                tooltip: s.hilMore,
                icon: const Icon(HIcons.more_horiz_rounded),
                actions: (_) => [
                  if (_socket.terminalId != null)
                    HermesAction(
                      key: const ValueKey('work-terminal-close'),
                      value: 'close',
                      label: s.hilPTermClose,
                      icon: HIcons.close_rounded,
                      destructive: true,
                    ),
                  HermesAction(
                    key: const ValueKey('work-terminal-new'),
                    value: 'new',
                    label: s.hilPTermOpenAnother,
                    icon: HIcons.terminal_rounded,
                  ),
                ],
                onSelected: (value) async {
                  if (value == 'close') {
                    await _socket.closeShell();
                  } else {
                    _terminal.write('\u001bc');
                    await _socket.open();
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TerminalMessage extends StatelessWidget {
  const _TerminalMessage({
    required this.text,
    this.action,
    this.onAction,
    super.key,
  });

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(HermesSpace.x6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: HermesType.text.copyWith(
              color: Theme.of(context).hermes.textSecondary,
            ),
          ),
          if (action != null && onAction != null) ...[
            const SizedBox(height: HermesSpace.x3),
            OutlinedButton(
              key: const ValueKey('work-terminal-action'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap, HermesSpace.tap),
                ),
              ),
              onPressed: onAction,
              child: Text(action!),
            ),
          ],
        ],
      ),
    ),
  );
}

/// No shell to offer: says why, and offers SSH to this server.
class _NoTerminal extends StatelessWidget {
  const _NoTerminal({
    required this.scope,
    required this.work,
    required this.error,
    required this.sshConfigured,
  });

  final WorkScope scope;
  final Work work;
  final Object? error;
  final bool sshConfigured;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final failure = error;
    final String text;
    if (scope.readOnly) {
      text = s.readOnlyNotice;
    } else if (failure != null) {
      text =
          failure is ConsoleAgentsRpcException &&
              failure.reason == ConsoleAgentsRpcReason.hostUntrusted
          ? s.hilErrHostUntrusted
          : AgentsTexts.of(context).error(failure);
    } else {
      text = work.host.isSsh ? s.hilPTermNoneSsh : s.hilPTermNone;
    }
    return _TerminalMessage(
      key: const ValueKey('work-terminal-none'),
      text: text,
      action: sshConfigured || scope.readOnly ? null : s.hilPTermSetUpSsh,
      onAction: () => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => SshScreen(connection: scope.connection),
        ),
      ),
    );
  }
}
