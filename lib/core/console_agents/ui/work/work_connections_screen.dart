// What «Conexiones» of Hilos was, now inside «Conectores»: Hilos ⋯ →
// Conexiones opens that page. GitHub and GitLab connect with a one-time code
// typed on their own page ([ForgeLoginPanel]): the app never sees a
// password, and the session stays on the server (§10.10). «Conectores» has
// no section of coding agents (owner, 29 nov): an agent's own sign-in and
// its SSH command live in the agents' sheet and settings
// ([WorkAgentSignIns] is kept for whoever shows it again).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../main.dart' show HermesAppState;
import '../../../capabilities/capabilities_screen.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agent_command_box.dart';
import '../agents_texts.dart';
import 'work_actions.dart';
import 'work_forge_view.dart' show workForgeName;
import 'work_widgets.dart';

/// Test seam: opening a web page.
@visibleForTesting
Future<bool> Function(Uri uri)? debugWorkOpenUrl;

/// How often a sign-in waiting for the browser is asked about (tests shorten
/// it).
Duration workLoginPoll = const Duration(seconds: 3);

/// Opens an `https` page outside the app; false for anything else.
Future<bool> openWorkWebPage(String address) async {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
  final open = debugWorkOpenUrl;
  if (open != null) return open(uri);
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object {
    return false;
  }
}

/// Hilos ⋯ → «Conexiones»: the one place where the server's connections
/// live, «Conectores» (owner, 28 nov), with the server's `gh`/`glab` and the
/// Nous apps. The MCP servers are Extensions' MCP tab, apart, as in the
/// official app.
Future<void> openWorkConnections(
  BuildContext context,
  SavedConnection connection, {
  ConsoleAgentsHub? hub,
}) {
  final profile =
      context
          .findAncestorStateOfType<HermesAppState>()
          ?.connManager
          .activeProfileFor(connection.id) ??
      '';
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => CapabilitiesHub(
        connection: connection,
        profile: profile,
        connectors: true,
        workHub: hub,
      ),
    ),
  );
}

/// The agents' own sign-ins (what the agents plugin reports), with the
/// command to run by SSH for one that is signed out. No longer on
/// «Conectores» (owner, 29 nov: no coding agents there).
class WorkAgentSignIns extends StatelessWidget {
  const WorkAgentSignIns({required this.feed, super.key});

  final WorkFeed feed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: feed,
    builder: (context, _) {
      final agents = feed.agents.toList();
      if (agents.isEmpty) return const SizedBox.shrink();
      return HermesListSection(
        key: const ValueKey('work-connection-agents'),
        title: Strings.of(context).hilAgentsSection,
        children: [for (final agent in agents) _agent(context, agent)],
      );
    },
  );

  Widget _agent(BuildContext context, ConsoleAgent agent) {
    final s = Strings.of(context);
    final texts = AgentsTexts.of(context);
    final connected = agent.usable && !agent.signedOut;
    return Column(
      key: ValueKey('work-connection-agent-${agent.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HermesListRow(
          leading: AgentMark(
            agent: agent.id,
            mark: agent.mark,
            label: agent.displayName,
            size: 32,
          ),
          title: agent.displayName,
          subtitle: connected ? s.hilConnected : texts.agentState(agent),
        ),
        if (agent.signedOut && agent.login.isNotEmpty)
          AgentCommandBox(
            title: s.hilLoginBySsh,
            command: agent.login,
            warning: true,
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x4,
              0,
              HermesSpace.x4,
              HermesSpace.x2,
            ),
          ),
      ],
    );
  }
}

/// The one-time code of a forge sign-in: shown, copied, typed on the
/// forge's own page, and waited for.
class ForgeLoginPanel extends StatefulWidget {
  const ForgeLoginPanel({
    required this.feed,
    required this.source,
    required this.login,
    super.key,
  });

  final WorkFeed feed;
  final String source;
  final ForgeLogin login;

  @override
  State<ForgeLoginPanel> createState() => _ForgeLoginPanelState();
}

class _ForgeLoginPanelState extends State<ForgeLoginPanel> {
  ForgeLoginState _state = ForgeLoginState.waiting;
  Timer? _timer;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _schedule() {
    _timer?.cancel();
    if (_state != ForgeLoginState.waiting) return;
    _timer = Timer(workLoginPoll, _ask);
  }

  Future<void> _ask() async {
    if (_asking || !mounted) return;
    _asking = true;
    try {
      final result = await widget.feed.run(
        (client) => client.forgeLoginStatus(widget.login.op),
      );
      if (!mounted) return;
      setState(() => _state = result.state);
      if (result.state == ForgeLoginState.done) {
        Navigator.of(context).pop();
        return;
      }
    } on Object {
      // Asked again below; the code's own expiry ends it.
      final expires = widget.login.expiresAt;
      if (mounted &&
          expires != null &&
          DateTime.now().millisecondsSinceEpoch / 1000 > expires) {
        setState(() => _state = ForgeLoginState.expired);
      }
    } finally {
      _asking = false;
    }
    if (mounted) _schedule();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final name = workForgeName(widget.source);
    final waiting = _state == ForgeLoginState.waiting;
    const tap = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(HermesSpace.tap)),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(HermesSpace.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.hilLoginCode(name),
              style: HermesType.title.copyWith(color: colors.textPrimary),
            ),
            const SizedBox(height: HermesSpace.x3),
            Container(
              padding: const EdgeInsets.all(HermesSpace.x4),
              decoration: BoxDecoration(
                color: colors.surfaceVariant,
                borderRadius: BorderRadius.circular(HermesRadius.card),
              ),
              child: SelectableText(
                widget.login.code,
                key: const ValueKey('work-login-code'),
                textAlign: TextAlign.center,
                style: HermesType.mono.copyWith(
                  fontSize: HermesType.codeSize,
                  letterSpacing: 3,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: HermesSpace.x3),
            OutlinedButton.icon(
              key: const ValueKey('work-login-copy'),
              style: tap,
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: widget.login.code));
                if (context.mounted) {
                  showWorkNotice(context, s.hilCodeCopied);
                }
              },
              icon: const Icon(HIcons.copy_rounded, size: 18),
              label: Text(s.hilCopyCode),
            ),
            const SizedBox(height: HermesSpace.x2),
            FilledButton.icon(
              key: const ValueKey('work-login-open'),
              style: tap,
              onPressed: waiting
                  ? () => openWorkWebPage(widget.login.url)
                  : null,
              icon: const Icon(HIcons.open_in_new_rounded, size: 18),
              label: Text(s.hilOpenSite(name)),
            ),
            const SizedBox(height: HermesSpace.x3),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (waiting) ...[
                  const ConsoleLoader.small(),
                  const SizedBox(width: HermesSpace.x2),
                ],
                Flexible(
                  child: Text(
                    switch (_state) {
                      ForgeLoginState.waiting => s.hilWaitingPermission,
                      ForgeLoginState.done => s.hilConnected,
                      ForgeLoginState.expired => s.hilLoginExpired,
                      ForgeLoginState.failed => s.hilLoginFailed,
                    },
                    key: const ValueKey('work-login-state'),
                    textAlign: TextAlign.center,
                    style: HermesType.text.copyWith(color: colors.textPrimary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: HermesSpace.x2),
            Text(
              s.hilLoginPrivacy,
              textAlign: TextAlign.center,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
            TextButton(
              key: const ValueKey('work-login-close'),
              style: tap,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(waiting ? s.commonCancel : s.commonClose),
            ),
          ],
        ),
      ),
    );
  }
}
