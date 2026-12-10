// Where Console Agents appears in the app (1.5.0 plan D5 (a)): a
// «Agentes del servidor» row at the end of the projects center, and each
// project's agent threads after its Hermes threads (the lane P slots
// `serverAgentsSection` / `projectAgentThreads`). Every piece holds a lease
// on the connection's shared client ([ConsoleAgentsHub]).
library;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../widgets/hermes_app_bar.dart';
import '../../widgets/ssh_gateway_unavailable_page.dart';
import '../../design/tokens.dart' show HermesSpace;
import '../../models/connection.dart';
import '../../theme/app_theme.dart';
import '../agent_sessions_controller.dart';
import '../console_agents_errors.dart';
import '../console_agents_bridge.dart';
import '../console_agents_hub.dart';
import 'agent_picker_sheet.dart';
import 'agents_settings_screen.dart';
import 'agents_texts.dart';
import 'server_agents_screen.dart';

/// Holds a lease on [connection]'s client while it lives. A connection
/// without a usable Console Agents URL gets [builder] with a null lease.
///
/// An edited connection (another agents URL, another Dashboard) takes a
/// lease on its own client; the old lease goes after the frame that
/// replaced it, once whatever [builder] keyed by the lease has unmounted.
class ConsoleAgentsLeaseHost extends StatefulWidget {
  const ConsoleAgentsLeaseHost({
    required this.connection,
    required this.builder,
    this.hub,
    super.key,
  });

  final SavedConnection connection;
  final Widget Function(BuildContext context, ConsoleAgentsLease? lease)
  builder;

  /// Defaults to [ConsoleAgentsHub.instance].
  final ConsoleAgentsHub? hub;

  @override
  State<ConsoleAgentsLeaseHost> createState() => _ConsoleAgentsLeaseHostState();
}

class _ConsoleAgentsLeaseHostState extends State<ConsoleAgentsLeaseHost> {
  ConsoleAgentsLease? _lease;

  ConsoleAgentsHub get _hub => widget.hub ?? ConsoleAgentsHub.instance;

  ConsoleAgentsLease? _acquire() {
    try {
      return _hub.acquire(widget.connection);
    } on ConsoleAgentsException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _lease = _acquire();
  }

  @override
  void didUpdateWidget(ConsoleAgentsLeaseHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.hub, widget.hub) &&
        ConsoleAgentsHub.keyOf(oldWidget.connection) ==
            ConsoleAgentsHub.keyOf(widget.connection)) {
      return;
    }
    final old = _lease;
    _lease = _acquire();
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.release());
    }
  }

  @override
  void dispose() {
    _lease?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _lease);
}

/// Opens «Agentes del servidor» for [connection].
Future<void> openServerAgents(
  BuildContext context,
  SavedConnection connection, {
  ConsoleAgentsHub? hub,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (context) => connection.sshGateway
        ? SshGatewayUnavailablePage(title: AgentsTexts.of(context).serverAgents)
        : ConsoleAgentsLeaseHost(
            connection: connection,
            hub: hub,
            builder: (context, lease) => lease == null
                ? _NoEndpointScreen(explicitUrl: _typedAgentsUrl(connection))
                : ServerAgentsScreen(
                    key: ObjectKey(lease),
                    client: lease.client,
                    detect: lease.detect,
                    explicitUrl: _typedAgentsUrl(connection),
                    onOpenSettings: () =>
                        openAgentsSettings(context, connection, hub: hub),
                  ),
          ),
  ),
);

/// Whether the person typed a Console Agents URL (as opposed to the one
/// derived from the Dashboard host, or none at all).
bool _typedAgentsUrl(SavedConnection connection) =>
    connection.agentsUrl?.trim().isNotEmpty ?? false;

/// No usable URL. A typed one is explained; without one (an https Dashboard
/// derives none) the person may simply have no Console Agents, so the screen
/// only says that no service answers, as when `/v1/health` does not.
class _NoEndpointScreen extends StatelessWidget {
  const _NoEndpointScreen({required this.explicitUrl});

  final bool explicitUrl;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    return Scaffold(
      appBar: HermesAppBar(title: Text(t.serverAgents)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x6),
          child: explicitUrl
              ? Text(
                  t.failure(ConsoleAgentsFailureKind.badEndpoint),
                  key: const ValueKey('agents-no-endpoint'),
                  textAlign: TextAlign.center,
                )
              : Text(
                  t.failure(ConsoleAgentsFailureKind.unreachable),
                  key: const ValueKey('agents-service-absent'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).hermes.textSecondary,
                  ),
                ),
        ),
      ),
    );
  }
}

/// The row at the end of the projects center that opens «Agentes del
/// servidor». Always shown: the screen explains a service it cannot reach.
///
/// With the projects center open on a connection, the row detects on its
/// own whether the Dashboard has the agents plugin, and says so under the
/// title: «Through the Dashboard», «Set up remote access», or why its
/// service is not usable. The detection sends the Bearer only where the hub
/// allows ([ConsoleAgentsLease.detect]) and the hub remembers the answer
/// for the screen this row opens ([ConsoleAgentsHub.healthRetry]). The row
/// holds its lease only while it asks: it never keeps a socket open.
class ServerAgentsEntryTile extends StatefulWidget {
  const ServerAgentsEntryTile({required this.connection, this.hub, super.key});

  final SavedConnection connection;
  final ConsoleAgentsHub? hub;

  @override
  State<ServerAgentsEntryTile> createState() => _ServerAgentsEntryTileState();
}

class _ServerAgentsEntryTileState extends State<ServerAgentsEntryTile> {
  ConsoleAgentsDetection? _detection;
  int _asked = 0;

  ConsoleAgentsHub get _hub => widget.hub ?? ConsoleAgentsHub.instance;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(ServerAgentsEntryTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.hub, widget.hub) &&
        ConsoleAgentsHub.keyOf(oldWidget.connection) ==
            ConsoleAgentsHub.keyOf(widget.connection)) {
      return;
    }
    _detection = null;
    _ask();
  }

  /// After the frame: building the projects center never waits on it.
  void _ask() {
    final ask = ++_asked;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || ask != _asked) return;
      final ConsoleAgentsLease lease;
      try {
        lease = _hub.acquire(widget.connection);
      } on ConsoleAgentsException {
        return;
      }
      try {
        final detection = await lease.detect();
        if (mounted && ask == _asked) {
          setState(() => _detection = detection);
        }
      } finally {
        lease.release();
      }
    });
  }

  String? _subtitle(AgentsTexts t) {
    final detection = _detection;
    if (detection == null) return null;
    return switch (detection.availability) {
      ConsoleAgentsAvailability.available =>
        detection.route == ConsoleAgentsRoute.bridge ? t.viaDashboard : null,
      ConsoleAgentsAvailability.pluginMissing => t.s.agtActivateHint,
      ConsoleAgentsAvailability.serviceUnavailable =>
        detection.bridge == null
            ? t.failure(ConsoleAgentsFailureKind.serviceUnavailable)
            : t.bridgeService(detection.bridge!),
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final subtitle = widget.connection.sshGateway
        ? Strings.of(context).sshGatewayFeatureUnavailable
        : _subtitle(t);
    return Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x2),
      child: ListTile(
        key: const ValueKey('projects-server-agents'),
        leading: Icon(HIcons.smart_toy_outlined, color: colors.accent),
        title: Text(t.serverAgents),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                key: const ValueKey('projects-server-agents-state'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: Icon(
          HIcons.chevron_right_rounded,
          color: colors.textSecondary,
        ),
        onTap: () =>
            openServerAgents(context, widget.connection, hub: widget.hub),
      ),
    );
  }
}

/// A project's agent threads (`session.list {cwd: project folder}`), for
/// its page after the Hermes threads. Nothing is shown, and nothing dials
/// the WebSocket, until the Bearer may travel to the service and it answers
/// `GET /v1/health` ([ConsoleAgentsLease.availability]).
class ProjectAgentThreadsSection extends StatelessWidget {
  const ProjectAgentThreadsSection({
    required this.connection,
    required this.folder,
    this.hub,
    super.key,
  });

  final SavedConnection connection;

  /// The project's folder on the server.
  final String folder;
  final ConsoleAgentsHub? hub;

  @override
  Widget build(BuildContext context) => ConsoleAgentsLeaseHost(
    connection: connection,
    hub: hub,
    builder: (context, lease) => lease == null
        ? const SizedBox.shrink()
        : _ProjectAgentThreads(
            // Another client or another folder is another list.
            key: ValueKey((lease, folder)),
            lease: lease,
            hub: hub ?? ConsoleAgentsHub.instance,
            folder: folder,
          ),
  );
}

class _ProjectAgentThreads extends StatefulWidget {
  const _ProjectAgentThreads({
    required this.lease,
    required this.hub,
    required this.folder,
    super.key,
  });

  final ConsoleAgentsLease lease;
  final ConsoleAgentsHub hub;
  final String folder;

  @override
  State<_ProjectAgentThreads> createState() => _ProjectAgentThreadsState();
}

class _ProjectAgentThreadsState extends State<_ProjectAgentThreads> {
  AgentSessionsController? _controller;

  @override
  void initState() {
    super.initState();
    widget.lease.reachable().then((ok) {
      if (!ok || !mounted) return;
      final controller = AgentSessionsController(
        widget.lease.client,
        cwd: widget.folder,
      );
      setState(() => _controller = controller);
      controller.refresh();
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _newThread(AgentSessionsController controller) async {
    final pick = await showAgentPickerSheet(
      context,
      client: controller.client,
      agents: controller.agents,
      defaultFolder: widget.folder,
      sharedServer:
          widget.hub.modeOf(controller.client) != ConsoleAgentsMode.personal,
    );
    if (pick == null || !mounted) return;
    final thread = await controller.createThread(
      agent: pick.agent,
      folder: pick.folder,
      account: pick.account,
    );
    if (thread == null || !mounted) return;
    await openAgentThread(
      context,
      thread,
      agent: controller.agentById(pick.agent),
      hub: widget.hub,
    );
    if (mounted) await controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([controller, controller.client.status]),
      builder: (context, _) => AgentSessionsList.quietFailure(controller.error)
          ? const SizedBox.shrink()
          : _section(context, controller),
    );
  }

  Widget _section(BuildContext context, AgentSessionsController controller) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    return Column(
      key: const ValueKey('project-agent-threads'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.x4,
            HermesSpace.x4,
            HermesSpace.x1,
            0,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  t.serverAgents,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              // A read-only connection reads; it never starts an agent.
              if (!controller.client.readOnly)
                IconButton(
                  key: const ValueKey('project-agent-new-thread'),
                  tooltip: t.newSession,
                  icon: const Icon(HIcons.add_rounded),
                  onPressed: controller.agents.any((a) => a.offered)
                      ? () => _newThread(controller)
                      : null,
                ),
            ],
          ),
        ),
        AgentSessionsList(
          controller: controller,
          showAgents: false,
          embedded: true,
        ),
      ],
    );
  }
}
