// «Agentes del servidor» (plan D5 (a)): the server's agents and every agent
// thread of the user, newest first, paged with `before`. With a project
// folder ([ServerAgentsScreen.cwd]) the same screen lists that folder's
// threads; [AgentSessionsList] is the list alone, for the integrator to
// place next to a project's Hermes threads (lane P owns the projects center).
//
// Rename, close and delete (with confirmation: delete is for good on the
// server, PROTOCOL §8). `login`/`install` commands are shown to be run on
// the server, never run here.
library;

import 'package:flutter/material.dart';

import '../../design/hicons.dart';
import '../../design/modal.dart';
import '../../design/tokens.dart' show HermesSpace;
import '../../theme/app_theme.dart';
import '../../widgets/hermes_app_bar.dart';
import '../agent_sessions_controller.dart';
import '../agent_thread_controller.dart';
import '../console_agents_bridge.dart';
import '../console_agents_client.dart';
import '../console_agents_errors.dart';
import '../console_agents_hub.dart';
import '../console_agents_models.dart';
import 'agent_picker_sheet.dart';
import 'agent_rename_dialog.dart';
import 'agent_thread_screen.dart';
import 'agents_texts.dart';
import '../../widgets/console_loader.dart';
import '../../widgets/hermes_notice.dart';

class ServerAgentsScreen extends StatefulWidget {
  const ServerAgentsScreen({
    required this.client,
    required this.detect,
    this.explicitUrl = false,
    this.cwd,
    this.title,
    this.onOpenSettings,
    super.key,
  });

  /// Opens Settings › Agents (where the agents are switched on); the list is
  /// read again afterwards. Null: the screen only explains.
  final Future<void> Function()? onOpenSettings;

  /// The connection's shared client.
  final ConsoleAgentsClient client;

  /// Asked before every load ([ConsoleAgentsLease.detect]): the screen
  /// connects only when the Bearer may travel to the service and the
  /// service answers (a typed URL's `GET /v1/health`, or the Dashboard
  /// bridge's `ready`), as a project's agent threads do. `force` drops what
  /// the hub remembered («Check again», or a refresh while not available).
  final Future<ConsoleAgentsDetection> Function({bool force}) detect;

  /// Whether the person typed the Console Agents URL. A derived one the
  /// Bearer may not travel to is not their mistake: the screen then only
  /// says that no service answers. A typed one says that the agents are not
  /// available on this network (a Tailscale URL with the tunnel down), never
  /// that the URL is wrong: the editor already refused the ones that are.
  final bool explicitUrl;

  /// Project folder: lists only its threads and is the default folder of a
  /// new one.
  final String? cwd;

  /// Header; defaults to «Agentes del servidor».
  final String? title;

  @override
  State<ServerAgentsScreen> createState() => _ServerAgentsScreenState();
}

class _ServerAgentsScreenState extends State<ServerAgentsScreen> {
  late final AgentSessionsController _controller = AgentSessionsController(
    widget.client,
    cwd: widget.cwd,
  );

  /// Null while the first answer is awaited.
  ConsoleAgentsDetection? _detection;
  ConsoleAgentsAvailability? get _availability => _detection?.availability;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Asks again on entry, on the refresh button and on a pull: a client
  /// that stopped because the path was closed (Tailscale off) connects again
  /// through [AgentSessionsController.refresh] once it is open.
  ///
  /// An explicit refresh while the agents are not available asks the
  /// Dashboard again rather than repeating a remembered answer.
  Future<void> _load({bool force = false}) async {
    final detection = await widget.detect(force: force);
    if (!mounted) return;
    setState(() => _detection = detection);
    if (detection.available) {
      await _controller.refresh(states: true);
    }
  }

  Future<void> _refresh() => _load(
    force:
        _availability != null &&
        _availability != ConsoleAgentsAvailability.available,
  );

  Future<void> _openSettings() async {
    await widget.onOpenSettings?.call();
    if (mounted) await _load(force: true);
  }

  bool get _readOnly => widget.client.readOnly;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _newThread() async {
    final pick = await showAgentPickerSheet(
      context,
      client: widget.client,
      agents: _controller.agents,
      defaultFolder: widget.cwd,
      sharedServer: _detection?.bridge?.mode != ConsoleAgentsMode.personal,
    );
    if (pick == null || !mounted) return;
    final thread = await _controller.createThread(
      agent: pick.agent,
      folder: pick.folder,
      account: pick.account,
    );
    if (thread == null || !mounted) return;
    await openAgentThread(
      context,
      thread,
      agent: _controller.agentById(pick.agent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    return Scaffold(
      appBar: HermesAppBar(
        title: Text(widget.title ?? t.serverAgents),
        actions: [
          IconButton(
            tooltip: t.refresh,
            icon: const Icon(HIcons.refresh_rounded),
            onPressed: _refresh,
          ),
        ],
      ),
      // A read-only connection reads; it never starts an agent. Without a
      // service that answers there is nothing to start either.
      floatingActionButton:
          _readOnly || _availability != ConsoleAgentsAvailability.available
          ? null
          : ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => FloatingActionButton.extended(
                key: const ValueKey('agents-new-thread'),
                // The theme's FAB is a circle (the «+»); this one has a label.
                shape: const StadiumBorder(),
                onPressed: _controller.agents.any((a) => a.offered)
                    ? _newThread
                    : null,
                icon: const Icon(HIcons.add_rounded),
                label: Text(t.newSession),
              ),
            ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: switch (_availability) {
          null => const SizedBox.expand(),
          ConsoleAgentsAvailability.available => AgentSessionsList(
            controller: _controller,
            personal: _detection?.bridge?.mode == ConsoleAgentsMode.personal,
            showAgents: widget.cwd == null,
          ),
          // The Dashboard has no agents plugin: Settings › Agents switches
          // it on.
          ConsoleAgentsAvailability.pluginMissing => _Unavailable(
            key: const ValueKey('agents-plugin-missing'),
            text: t.pluginMissing,
            action: widget.onOpenSettings == null ? null : t.s.agtOpenSettings,
            actionKey: const ValueKey('agents-open-settings'),
            onAction: _openSettings,
          ),
          ConsoleAgentsAvailability.serviceUnavailable => _Unavailable(
            key: const ValueKey('agents-service-unavailable'),
            text: _detection?.bridge == null
                ? t.failure(ConsoleAgentsFailureKind.serviceUnavailable)
                : t.bridgeService(_detection!.bridge!),
            action: widget.onOpenSettings == null ? null : t.s.agtOpenSettings,
            actionKey: const ValueKey('agents-open-settings'),
            onAction: _openSettings,
          ),
          ConsoleAgentsAvailability.unsupported => _Unavailable(
            key: const ValueKey('agents-unsupported'),
            text: t.failure(ConsoleAgentsFailureKind.unsupportedVersion),
          ),
          ConsoleAgentsAvailability.noSignIn => _Unavailable(
            key: const ValueKey('agents-no-sign-in'),
            text: t.failure(ConsoleAgentsFailureKind.authUnsupported),
          ),
          ConsoleAgentsAvailability.signInRejected => _Unavailable(
            key: const ValueKey('agents-sign-in-rejected'),
            text: t.failure(ConsoleAgentsFailureKind.authRejected),
          ),
          // Nothing was dialled: say where things stand, not an error.
          ConsoleAgentsAvailability.insecurePath when widget.explicitUrl =>
            _Unavailable(
              key: const ValueKey('agents-insecure-path'),
              text: t.failure(ConsoleAgentsFailureKind.insecurePath),
            ),
          ConsoleAgentsAvailability.absent ||
          ConsoleAgentsAvailability.insecurePath => _Unavailable(
            key: const ValueKey('agents-service-absent'),
            text: t.failure(ConsoleAgentsFailureKind.unreachable),
          ),
        },
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({
    required this.text,
    this.action,
    this.actionKey,
    this.onAction,
    super.key,
  });

  final String text;
  final String? action;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => ListView(
    physics: const AlwaysScrollableScrollPhysics(),
    padding: const EdgeInsets.all(HermesSpace.x6),
    children: [
      Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).hermes.textSecondary),
      ),
      if (action != null && onAction != null) ...[
        const SizedBox(height: HermesSpace.x4),
        Center(
          child: FilledButton.tonal(
            key: actionKey,
            onPressed: onAction,
            child: Text(action!),
          ),
        ),
      ],
    ],
  );
}

/// Opens [thread] in its own screen; the screen disposes it on the way out.
/// The route holds its own lease on the shared client, so the list that
/// opened it may go first (a dock tab swap) without closing the socket under
/// the thread. The lease is taken here, before the push: the route's first
/// frame can come after the list released its own (review 1, finding 7).
///
/// The route lets the lease go, again, when it is disposed: a route removed
/// before its first frame (`Navigator.removeRoute` in the same frame) never
/// builds [_RetainedClient], so its `dispose` never runs (review 2, finding
/// E). Not on `popped`: that completes when a pop starts, with the thread
/// screen still on screen, and a route removed by `pushAndRemoveUntil` in
/// the same frame is still built afterwards. A route is disposed only after
/// its subtree has unmounted.
Future<void> openAgentThread(
  BuildContext context,
  AgentThreadController thread, {
  ConsoleAgent? agent,
  ConsoleAgentsHub? hub,
  String initialText = '',
  bool replace = false,
}) {
  final effective = hub ?? ConsoleAgentsHub.instance;
  final lease = effective.retain(thread.client);
  final holder = _LeaseHolder(lease);
  // The shared server's sign-in goes through its setup steps; on a personal
  // one the agent's own command is enough.
  final personal =
      effective.modeOf(thread.client) == ConsoleAgentsMode.personal;
  try {
    final route = _AgentThreadRoute(
      holder: holder,
      thread: thread,
      builder: (_) => _RetainedClient(
        holder: holder,
        child: AgentThreadScreen(
          controller: thread,
          agent: agent,
          sharedServer: !personal,
          initialText: initialText,
          hub: effective,
        ),
      ),
    );
    final navigator = Navigator.of(context);
    return replace ? navigator.pushReplacement(route) : navigator.push(route);
  } on Object {
    lease?.release();
    rethrow;
  }
}

/// The lease of one thread route, and whether its [_RetainedClient] was
/// ever mounted (then the thread screen owns and disposes the thread).
final class _LeaseHolder {
  _LeaseHolder(this.lease);
  final ConsoleAgentsLease? lease;
  bool mounted = false;
}

class _AgentThreadRoute extends MaterialPageRoute<void> {
  _AgentThreadRoute({
    required this.holder,
    required this.thread,
    required super.builder,
  });

  final _LeaseHolder holder;
  final AgentThreadController thread;

  @override
  void dispose() {
    // Never built: nobody else will let the thread and the lease go.
    if (!holder.mounted) thread.dispose();
    holder.lease?.release();
    super.dispose();
  }
}

/// Holds the lease of [holder] (taken before the route was pushed) while
/// [child] lives. Children are unmounted before their parent, so the thread
/// detaches before the lease can close the client.
class _RetainedClient extends StatefulWidget {
  const _RetainedClient({required this.holder, required this.child});

  final _LeaseHolder holder;
  final Widget child;

  @override
  State<_RetainedClient> createState() => _RetainedClientState();
}

class _RetainedClientState extends State<_RetainedClient> {
  @override
  void initState() {
    super.initState();
    widget.holder.mounted = true;
  }

  @override
  void dispose() {
    widget.holder.lease?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// «Server agents» over an open thread, on the thread's own client. The route
/// holds its own lease until it is disposed (see [openAgentThread]).
Future<void> openThreadServerAgents(
  BuildContext context,
  ConsoleAgentsClient client, {
  ConsoleAgentsHub? hub,
}) {
  final lease = (hub ?? ConsoleAgentsHub.instance).retain(client);
  if (lease == null) return Future.value();
  return Navigator.of(context).push(
    _LeasedRoute(
      lease,
      builder: (_) => ServerAgentsScreen(
        client: client,
        detect: lease.detect,
        explicitUrl: lease.typedEndpoint != null,
      ),
    ),
  );
}

class _LeasedRoute extends MaterialPageRoute<void> {
  _LeasedRoute(this.lease, {required super.builder});

  final ConsoleAgentsLease lease;

  @override
  void dispose() {
    lease.release();
    super.dispose();
  }
}

/// Says why a thread could not be started. At the server's limit the notice
/// also leads to the sessions, where one is closed or deleted.
void showAgentStartError(
  BuildContext context,
  Object error, {
  required VoidCallback onSeeSessions,
}) {
  final t = AgentsTexts.of(context);
  if (isAgentLimit(error)) {
    HermesNotice.show(
      context,
      message: t.error(error),
      kind: HermesNoticeKind.warning,
      action: HermesNoticeAction(
        label: t.s.agtSeeSessions,
        onPressed: onSeeSessions,
      ),
    );
    return;
  }
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(t.error(error))));
}

/// The agents (optional) and the threads of [controller], as a scrollable
/// list. The caller owns the controller and calls `refresh()`.
///
/// [embedded] gives the rows as a plain column for a parent list (a
/// project's page): no scroll of its own, no room for a button below, and a
/// service that cannot be reached or used shows nothing instead of an error.
class AgentSessionsList extends StatelessWidget {
  const AgentSessionsList({
    required this.controller,
    this.showAgents = true,
    this.embedded = false,
    this.personal = false,
    super.key,
  });

  final AgentSessionsController controller;
  final bool showAgents;

  /// The server is one's own: its agents are switched on from the app.
  final bool personal;
  final bool embedded;

  /// Connection failures a project page keeps quiet about: the user may
  /// simply have no Console Agents.
  static bool quietFailure(Object? error) =>
      error is ConsoleAgentsException &&
      switch (error.kind) {
        ConsoleAgentsFailureKind.unreachable ||
        ConsoleAgentsFailureKind.identityUnavailable ||
        ConsoleAgentsFailureKind.serviceUnavailable ||
        ConsoleAgentsFailureKind.authUnsupported ||
        ConsoleAgentsFailureKind.badEndpoint ||
        ConsoleAgentsFailureKind.insecurePath => true,
        _ => false,
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, controller.client.status]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final status = controller.client.status.value;
    final error = controller.error;
    final actionError = controller.actionError;
    if (actionError != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (controller.actionError == null || !context.mounted) return;
        final text = t.error(controller.actionError!);
        controller.clearActionError();
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(text)));
      });
    }
    if (embedded && quietFailure(error)) return const SizedBox.shrink();
    final children = <Widget>[
      if (status.state == ConsoleAgentsConnectionState.backingOff)
        _Banner(text: t.reconnecting, color: colors.surfaceVariant),
      if (error != null)
        _Banner(
          key: const ValueKey('agents-error'),
          text: t.error(error),
          color: colors.error.withValues(alpha: 0.12),
          action: TextButton(
            onPressed: () {
              if (error is ConsoleAgentsException) {
                controller.client.reconnect();
              }
              controller.refresh();
            },
            child: Text(t.retry),
          ),
        ),
      if (controller.loading && controller.sessions.isEmpty)
        Padding(
          padding: EdgeInsets.all(embedded ? HermesSpace.x3 : HermesSpace.x8),
          child: const Center(child: ConsoleLoader.medium()),
        ),
      if (showAgents && controller.agents.isNotEmpty) ...[
        _SectionTitle(t.pickAgent),
        for (final agent in controller.agents)
          _AgentTile(agent: agent, personal: personal),
        const Divider(),
      ],
      if (!controller.loading && error == null && controller.sessions.isEmpty)
        Padding(
          padding: const EdgeInsets.all(HermesSpace.x6),
          child: Center(
            child: Text(
              controller.agents.isEmpty ? t.noAgents : t.noSessions,
              style: TextStyle(color: colors.textSecondary),
            ),
          ),
        ),
      for (final session in controller.sessions)
        _SessionTile(
          key: ValueKey('agent-session-${session.id}'),
          controller: controller,
          session: session,
        ),
      if (controller.hasMore)
        Padding(
          padding: const EdgeInsets.all(HermesSpace.x3),
          child: Center(
            child: controller.loadingMore
                ? const CircularProgressIndicator()
                : TextButton(
                    key: const ValueKey('agents-load-more'),
                    onPressed: controller.loadMore,
                    child: Text(t.loadMore),
                  ),
          ),
        ),
      if (!embedded) const SizedBox(height: 88),
    ];
    if (embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: children,
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      HermesSpace.x4,
      HermesSpace.x3,
      HermesSpace.x4,
      HermesSpace.x1,
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).hermes.textSecondary,
      ),
    ),
  );
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.text,
    required this.color,
    this.action,
    super.key,
  });
  final String text;
  final Color color;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Material(
    color: color,
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x4,
        vertical: HermesSpace.x2,
      ),
      child: Row(
        children: [
          Expanded(child: Text(text)),
          ?action,
        ],
      ),
    ),
  );
}

class _AgentTile extends StatelessWidget {
  const _AgentTile({required this.agent, required this.personal});
  final ConsoleAgent agent;
  final bool personal;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    // The sign-in command is in Settings › Agents, not in this row.
    final next = agent.signedOut
        ? t.s.agtNextSignInShared
        : agent.installed && !agent.usable
        ? t.nextStep(agent, personal: personal)
        : null;
    final lines = <String>[
      if (!agent.usable) t.agentState(agent),
      ?next,
      if (!agent.installed && agent.install.isNotEmpty)
        t.installOnServer(agent.install),
      if (agent.installed && !agent.asksChecked) t.askWarning(agent),
    ];
    return ListTile(
      key: ValueKey('agent-row-${agent.id}'),
      leading: Icon(
        HIcons.smart_toy_outlined,
        color: agent.usable ? colors.accent : colors.textSecondary,
      ),
      title: Text(agent.displayName),
      subtitle: lines.isEmpty
          ? null
          : SelectableText(
              lines.join('\n'),
              style: TextStyle(
                fontSize: 12,
                color: agent.installed && !agent.asksChecked
                    ? colors.warning
                    : colors.textSecondary,
              ),
            ),
    );
  }
}

enum _SessionAction { rename, close, delete }

class _SessionTile extends StatelessWidget {
  const _SessionTile({
    required this.controller,
    required this.session,
    super.key,
  });

  final AgentSessionsController controller;
  final AgentSession session;

  Future<void> _open(BuildContext context) async {
    final thread = AgentThreadController.open(controller.client, session);
    await openAgentThread(
      context,
      thread,
      agent: controller.agentById(session.agent),
    );
    // The list's own copy may be stale (title, state): read it again.
    if (context.mounted) await controller.refresh();
  }

  Future<void> _action(BuildContext context, _SessionAction action) async {
    final t = AgentsTexts.of(context);
    switch (action) {
      case _SessionAction.rename:
        final title = await showAgentRenameDialog(
          context,
          current: session.title,
        );
        if (title != null) await controller.rename(session, title);
      case _SessionAction.close:
        await controller.close(session);
      case _SessionAction.delete:
        final ok = await showHermesDialog<bool>(
          context: context,
          title: t.deleteTitle,
          message: t.deleteBody,
          useRootNavigator: true,
          actions: [
            HermesDialogAction(
              label: t.cancel,
              value: false,
              style: HermesDialogActionStyle.cancel,
            ),
            HermesDialogAction(
              key: const ValueKey('agent-delete-confirm'),
              label: t.delete,
              value: true,
              style: HermesDialogActionStyle.destructive,
            ),
          ],
        );
        if (ok == true) await controller.delete(session);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final agent = controller.agentById(session.agent);
    final agentName = agent?.displayName ?? session.agent;
    final title = session.title.isNotEmpty ? session.title : agentName;
    final state = t.stateLabel(session.state);
    return ListTile(
      onTap: () => _open(context),
      leading: Icon(
        HIcons.smart_toy_outlined,
        color: session.state == AgentSessionState.stopped
            ? colors.textSecondary
            : colors.accent,
      ),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (title != agentName) agentName,
          if (session.cwd.isNotEmpty) session.cwd,
          if (state.isNotEmpty) state,
        ].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, color: colors.textSecondary),
      ),
      // Rename, close and delete write on the server: not on a read-only
      // connection.
      trailing: controller.client.readOnly
          ? null
          : HermesMenuButton<_SessionAction>(
              key: ValueKey('agent-session-menu-${session.id}'),
              onSelected: (action) => _action(context, action),
              actions: (context) => [
                HermesAction(
                  value: _SessionAction.rename,
                  label: t.renameSession,
                ),
                if (session.state != AgentSessionState.stopped)
                  HermesAction(
                    value: _SessionAction.close,
                    label: t.closeSession,
                  ),
                HermesAction(
                  key: const ValueKey('agent-session-delete'),
                  value: _SessionAction.delete,
                  label: t.delete,
                  destructive: true,
                ),
              ],
            ),
    );
  }
}
