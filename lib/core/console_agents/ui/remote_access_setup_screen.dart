// «Acceso remoto a los agentes»: what the Hermes Dashboard plugin
// `console-agents` is, what it involves, and the exact steps to set it up on
// the server (console-agents `docs/PLUGIN.md` §3, `docs/DESPLIEGUE.md`),
// including the ones that need sudo.
//
// These are the steps of a shared server (service mode): a separate system
// service installed with sudo. A server of one's own needs none of them:
// «Activate» in Settings › Agents installs the plugin, which runs the agents
// itself (`agents_settings_screen.dart`). Nothing here runs anything: the
// only actions are copying a command and «Check again», which asks the
// Dashboard `GET /v1/status` once more.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../theme/app_theme.dart';
import '../../widgets/hermes_app_bar.dart';
import '../console_agents_bridge.dart';
import '../console_agents_bridge_contract.dart';
import 'agents_texts.dart';

/// Opens the setup steps. Completes with true when the person asked to
/// check again.
///
/// [signedOut] opens them for an agent that is not signed in: at the sign-in
/// step, saying so, and without «Check again» (that asks about the plugin,
/// and a thread waits on no answer to it).
Future<bool> openRemoteAccessSetup(
  BuildContext context, {
  ConsoleAgentsBridgeStatus? bridge,
  bool signedOut = false,
}) async =>
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) =>
            RemoteAccessSetupScreen(bridge: bridge, signedOut: signedOut),
      ),
    ) ??
    false;

class RemoteAccessSetupScreen extends StatefulWidget {
  const RemoteAccessSetupScreen({
    this.bridge,
    this.signedOut = false,
    super.key,
  });

  /// The bridge's last answer: a plugin without its service says which
  /// state it is in; otherwise the plugin itself is what is missing.
  final ConsoleAgentsBridgeStatus? bridge;

  /// Opened for a signed-out agent (see [openRemoteAccessSetup]): the agent
  /// answered, so neither the plugin nor the service is what is missing.
  final bool signedOut;

  @override
  State<RemoteAccessSetupScreen> createState() =>
      _RemoteAccessSetupScreenState();
}

class _RemoteAccessSetupScreenState extends State<RemoteAccessSetupScreen> {
  final GlobalKey _signInStep = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (!widget.signedOut) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final heading = _signInStep.currentContext;
      if (heading != null) Scrollable.ensureVisible(heading);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final status = widget.bridge;
    final String where;
    if (widget.signedOut) {
      where = t.setupSignedOutState;
    } else if (status != null &&
        status.state == ConsoleAgentsBridgeState.ready) {
      // Opened from a working shared server: nothing is missing.
      where = t.s.agtSharedNote;
    } else if (status != null &&
        status.state == ConsoleAgentsBridgeState.noService) {
      where = t.bridgeService(status);
    } else {
      where = t.pluginMissing;
    }
    const release = consoleAgentsPluginRelease;
    final published = release != null && release.valid;
    TextStyle secondary() => TextStyle(color: colors.textSecondary);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(
        top: HermesSpace.x6,
        bottom: HermesSpace.x2,
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: HermesType.readingSize,
        ),
      ),
    );
    Widget bullet(String text) => Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 5,
            height: 5,
            margin: const EdgeInsets.only(top: 8, right: HermesSpace.x2),
            decoration: BoxDecoration(
              color: colors.textSecondary,
              shape: BoxShape.circle,
            ),
          ),
          Expanded(child: Text(text)),
        ],
      ),
    );
    return Scaffold(
      appBar: HermesAppBar(title: Text(t.setupTitle)),
      // One static page: everything is built, so nothing on it depends on
      // scrolling.
      body: SingleChildScrollView(
        key: const ValueKey('agents-setup'),
        padding: EdgeInsets.fromLTRB(
          HermesSpace.x6,
          HermesSpace.x4,
          HermesSpace.x6,
          // Without the bottom button, the page clears the system bar itself.
          HermesSpace.x8 +
              (widget.signedOut ? MediaQuery.paddingOf(context).bottom : 0),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              where,
              key: const ValueKey('agents-setup-state'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: HermesSpace.x4),
            Text(t.setupWhat),
            heading(t.setupRisksTitle),
            bullet(t.setupRiskCode),
            bullet(t.setupRiskOutsideUnit),
            bullet(t.setupRiskIdentity),
            bullet(t.setupRiskSudo),
            bullet(t.setupRiskNoAuto),
            // One block per step, as ccode's assistant and DESPLIEGUE.md
            // (console_agents_bridge_contract.dart): pasted in this order
            // from a checkout of the console-agents repository.
            heading(t.setupStepPtrace),
            const _CommandBlock(
              key: ValueKey('agents-setup-ptrace'),
              command: ConsoleAgentsSetupCommands.ptrace,
            ),
            Text(t.setupStepPtraceNote, style: secondary()),
            heading(t.setupStepService),
            Text(t.setupStepServiceNote, style: secondary()),
            const _CommandBlock(
              key: ValueKey('agents-setup-service'),
              command: ConsoleAgentsSetupCommands.service,
            ),
            Text(t.setupStepServiceConfig, style: secondary()),
            const _CommandBlock(
              key: ValueKey('agents-setup-service-config'),
              command: ConsoleAgentsSetupCommands.serviceConfig,
            ),
            Text(t.setupStepServiceConfigNote, style: secondary()),
            KeyedSubtree(key: _signInStep, child: heading(t.setupStepLogin)),
            Text(t.setupStepLoginNote, style: secondary()),
            const _CommandBlock(
              key: ValueKey('agents-setup-login'),
              command: ConsoleAgentsSetupCommands.login,
            ),
            heading(t.setupStepUnit),
            const _CommandBlock(
              key: ValueKey('agents-setup-unit'),
              command: ConsoleAgentsSetupCommands.unit,
            ),
            Text(t.setupStepUnitNote, style: secondary()),
            heading(t.setupStepCheck),
            const _CommandBlock(
              key: ValueKey('agents-setup-check'),
              command: ConsoleAgentsSetupCommands.check,
            ),
            Text(t.setupStepCheckNote, style: secondary()),
            heading(t.setupStepPlugin),
            if (!published) Text(t.setupStepPluginNote, style: secondary()),
            _CommandBlock(
              key: const ValueKey('agents-setup-plugin'),
              command: ConsoleAgentsSetupCommands.plugin(release),
            ),
            if (!published)
              Padding(
                padding: const EdgeInsets.only(top: HermesSpace.x2),
                child: Text(
                  t.setupNoInstall,
                  key: const ValueKey('agents-setup-no-install'),
                  style: secondary(),
                ),
              ),
            heading(t.setupStepUpdate),
            Text(t.setupStepUpdateNote, style: secondary()),
            const _CommandBlock(
              key: ValueKey('agents-setup-update-service'),
              command: ConsoleAgentsSetupCommands.updateService,
            ),
            Text(t.setupStepUpdatePlugin, style: secondary()),
            _CommandBlock(
              key: const ValueKey('agents-setup-update'),
              command: ConsoleAgentsSetupCommands.update(release),
            ),
            Text(t.setupStepUpdateAfter, style: secondary()),
            heading(t.setupStepProjects),
            Text(t.setupStepProjectsNote, style: secondary()),
            const _CommandBlock(
              key: ValueKey('agents-setup-projects'),
              command: ConsoleAgentsSetupCommands.project,
            ),
            heading(t.setupRemove),
            const _CommandBlock(
              key: ValueKey('agents-setup-remove'),
              command: ConsoleAgentsSetupCommands.remove,
            ),
          ],
        ),
      ),
      bottomNavigationBar: widget.signedOut
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(HermesSpace.x4),
                child: FilledButton.icon(
                  key: const ValueKey('agents-setup-check-again'),
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: const Icon(HIcons.refresh_rounded),
                  label: Text(t.setupCheckAgain),
                ),
              ),
            ),
    );
  }
}

/// A command to type on the server, selectable, with a copy button (the
/// only thing the button does).
class _CommandBlock extends StatelessWidget {
  const _CommandBlock({required this.command, super.key});

  final String command;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      decoration: BoxDecoration(
        border: Border.all(color: colors.divider),
        borderRadius: BorderRadius.circular(HermesRadius.control),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(HermesSpace.x3),
              child: SelectableText(
                command,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: HermesType.sectionSize,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: t.copy,
            icon: const Icon(HIcons.copy_rounded, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: command));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(content: Text(t.copied)));
            },
          ),
        ],
      ),
    );
  }
}
