// The server's Git forges on «Conectores»: whether its `gh` (and `glab`) is
// signed in, read by the agents plugin (`forges.status`, PROTOCOL §10.10),
// or, on a server without the plugin, GitHub from Hermes' own
// `/api/git/gh-auth`. Signing in is the one-time code the forge's own page
// takes (`forges.login`, [ForgeLoginPanel]); the app never sees a password.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/console_agents_errors.dart';
import '../console_agents/console_agents_hub.dart';
import '../console_agents/console_agents_work_client.dart';
import '../console_agents/console_agents_work_models.dart';
import '../console_agents/ui/agent_command_box.dart';
import '../console_agents/ui/work/work_actions.dart';
import '../console_agents/ui/work/work_connections_screen.dart'
    show ForgeLoginPanel;
import '../console_agents/ui/work/work_forge_view.dart' show workForgeName;
import '../console_agents/work_feed.dart';
import '../design/modal.dart';
import '../design/tokens.dart' show HermesSpace;
import '../models/connection.dart';
import '../models/git_hub.dart';
import '../widgets/hermes_premium_ui.dart';
import 'capabilities_repository.dart';
import 'connectors_model.dart';

class ConnectorForges extends ChangeNotifier {
  ConnectorForges({
    required this.connection,
    required this.repository,
    this.hub,
  }) {
    _feed.addListener(_onFeed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onFeed());
  }

  final SavedConnection connection;
  final CapabilitiesRepository repository;
  final ConsoleAgentsHub? hub;

  late final WorkFeed _feed = WorkFeed.acquire(connection, hub: hub);

  /// The agents plugin of this server (its Hilos feed).
  WorkFeed get feed => _feed;

  final Map<String, ForgeInput> _states = {};
  bool _askedPlugin = false;
  bool _askedHermes = false;
  bool _disposed = false;
  bool _busy = false;

  bool get busy => _busy;

  /// The plugin reads and signs in forges (`forges`).
  bool get viaPlugin =>
      _feed.client != null && _feed.supports(WorkFeature.forges);

  /// The plugin lists the owner's repositories (`repos.list`).
  bool get reposSupported => viaPlugin && _feed.supports(WorkFeature.repos);

  bool get canWrite => !connection.readOnly && viaPlugin;

  /// What the page shows: GitHub always once read; GitLab when its CLI is
  /// there.
  List<ForgeInput> get forges => [
    ?_states['github'],
    if (_states['gitlab'] case final gitlab? when gitlab.installed) gitlab,
  ];

  ForgeInput? of(String source) => _states[source];

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onFeed() {
    if (_disposed) return;
    if (viaPlugin) {
      if (!_askedPlugin) {
        _askedPlugin = true;
        unawaited(refresh());
      }
    } else if (!_askedHermes && _feed.state != WorkFeedState.loading) {
      _askedHermes = true;
      unawaited(_readHermesGithub());
    }
    _notify();
  }

  /// Reads both forges again.
  Future<void> refresh() async {
    if (!viaPlugin) return _readHermesGithub();
    await Future.wait([_read('github'), _read('gitlab')]);
  }

  Future<void> _read(String source) async {
    try {
      final status = await _feed.run((client) => client.forgeStatus(source));
      _states[source] = ForgeInput(
        source: source,
        installed: status.installed,
        signedIn: status.signedIn,
        user: status.user,
        canSignIn: !connection.readOnly,
      );
    } on Object {
      // A forge the plugin could not read stays as it was (or absent).
    }
    _notify();
  }

  /// A server without the plugin: Hermes says whether its `gh` is signed in;
  /// signing in needs the plugin.
  Future<void> _readHermesGithub() async {
    try {
      final auth = GitGhAuth.fromJson(await repository.rest.get('git/gh-auth'));
      if (viaPlugin) return;
      _states['github'] = ForgeInput(
        source: 'github',
        installed: auth.available,
        signedIn: auth.authenticated,
        canSignIn: false,
      );
    } on Object {
      // Nothing to show.
    }
    _notify();
  }

  Future<void> connect(BuildContext context, String source) async {
    if (_busy || !canWrite) return;
    _busy = true;
    _notify();
    try {
      final login = await _feed.run((client) => client.forgeLogin(source));
      if (!context.mounted) return;
      await showHermesSurface<void>(
        context: context,
        surfaceKey: const ValueKey('work-forge-login'),
        barrierDismissible: false,
        builder: (_) =>
            ForgeLoginPanel(feed: _feed, source: source, login: login),
      );
      await _read(source);
    } on ConsoleAgentsRpcException catch (error) {
      if (!context.mounted) return;
      // Some servers can only sign in from their own terminal.
      final command = error.login;
      if (command != null && command.isNotEmpty) {
        await _showCommand(context, source, command);
      } else {
        showWorkError(context, error);
      }
    } on Object catch (error) {
      if (context.mounted) showWorkError(context, error);
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> _showCommand(
    BuildContext context,
    String source,
    String command,
  ) {
    final s = Strings.of(context);
    return showHermesSurface<void>(
      context: context,
      surfaceKey: const ValueKey('work-forge-command'),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HermesSurfaceHeader(title: workForgeName(source), showClose: true),
            AgentCommandBox(
              title: s.hilLoginBySsh,
              command: command,
              padding: const EdgeInsets.fromLTRB(
                HermesSpace.x5,
                0,
                HermesSpace.x5,
                HermesSpace.x5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> disconnect(BuildContext context, String source) async {
    if (!canWrite) return;
    final s = Strings.of(context);
    final name = workForgeName(source);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilDisconnect,
      message: s.hilDisconnectBody(name),
      confirmLabel: s.hilDisconnect,
      cancelLabel: s.commonCancel,
      destructive: true,
    );
    if (!sure || !context.mounted) return;
    try {
      await _feed.run((client) => client.forgeLogout(source));
      await _read(source);
    } on Object catch (error) {
      if (context.mounted) showWorkError(context, error);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _feed.removeListener(_onFeed);
    _feed.release();
    super.dispose();
  }
}
