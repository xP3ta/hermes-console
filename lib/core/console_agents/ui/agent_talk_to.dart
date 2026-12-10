// «Talk to» on a new chat: Hermes, or one of the server's agents in a folder.
//
// Shown only once the server is known to have an agent switched on and
// available ([ConsoleAgentsDirectory]); without one a new chat is what it
// always was. Choosing an agent creates its thread on the server and puts it
// where the new chat was, with whatever had been typed: no message is sent
// to anyone until the person sends it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../design/hicons.dart';
import '../../models/connection.dart';
import '../../widgets/chat/chat_empty_greeting.dart' show ChatDraftChip;
import '../agent_thread_controller.dart';
import '../console_agents_bridge.dart';
import '../console_agents_directory.dart';
import '../console_agents_errors.dart';
import '../console_agents_hub.dart';
import 'agent_picker_sheet.dart';
import 'agents_texts.dart';
import 'console_agents_entry.dart' show openServerAgents;
import 'server_agents_screen.dart';

class AgentTalkToChip extends StatefulWidget {
  const AgentTalkToChip({
    required this.connection,
    required this.directory,
    required this.takeDraft,
    this.hasAttachments = _none,
    this.folder,
    this.face,
    this.name,
    this.fallback = const SizedBox.shrink(),
    super.key,
  });

  /// L2 (v60-B): the profile's sprite on the chip, before [name].
  final Widget? face;

  /// Who the new chat talks to now (the profile's name); null: Hermes.
  final String? name;

  /// Shown while the server offers no agent: the profile's chip, with
  /// nothing to choose.
  final Widget fallback;

  final SavedConnection connection;
  final ConsoleAgentsDirectory directory;

  /// The text typed in the new chat; the chat clears it, so it moves to the
  /// agent's composer instead of staying as the draft of a chat never used.
  final String Function() takeDraft;

  /// Files waiting in the composer cannot go to an agent.
  final bool Function() hasAttachments;
  static bool _none() => false;

  /// The folder chosen for this chat, if any; else the server's usual one.
  final String? folder;

  @override
  State<AgentTalkToChip> createState() => _AgentTalkToChipState();
}

class _AgentTalkToChipState extends State<AgentTalkToChip> {
  ConsoleAgentsOffer _offer = ConsoleAgentsOffer.none;
  bool _starting = false;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(AgentTalkToChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.directory, widget.directory) &&
        ConsoleAgentsHub.keyOf(oldWidget.connection) ==
            ConsoleAgentsHub.keyOf(widget.connection)) {
      return;
    }
    _offer = ConsoleAgentsOffer.none;
    _ask();
  }

  /// After the frame: opening a chat never waits on it.
  void _ask() {
    final ask = ++_asked;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || ask != _asked) return;
      final offer = await widget.directory.look(widget.connection);
      if (mounted && ask == _asked) setState(() => _offer = offer);
    });
  }

  Future<void> _choose() async {
    if (_starting) return;
    final hub = widget.directory.effectiveHub;
    final ConsoleAgentsLease lease;
    try {
      lease = hub.acquire(widget.connection);
    } on ConsoleAgentsException {
      return;
    }
    setState(() => _starting = true);
    try {
      lease.client.start();
      final folder = widget.folder?.trim();
      final pick = await showAgentPickerSheet(
        context,
        client: lease.client,
        agents: _offer.agents,
        defaultFolder: folder == null || folder.isEmpty
            ? _offer.defaultCwd
            : folder,
        offerHermes: true,
        sharedServer: hub.modeOf(lease.client) != ConsoleAgentsMode.personal,
        blocked: widget.hasAttachments()
            ? AgentsTexts.of(context).s.agtAttachmentsStay
            : null,
      );
      if (pick == null || !mounted) {
        // The sheet may have read newer states («Check again»).
        widget.directory.forget(widget.connection);
        if (mounted) _ask();
        return;
      }
      final AgentThreadController thread;
      try {
        thread = await AgentThreadController.create(
          lease.client,
          agent: pick.agent,
          cwd: pick.folder,
          account: pick.account,
        );
      } on Object catch (error) {
        if (!mounted) return;
        widget.directory.forget(widget.connection);
        // The chip may be gone when the notice's button is pressed.
        final navigator = Navigator.of(context);
        final connection = widget.connection;
        showAgentStartError(
          context,
          error,
          onSeeSessions: () {
            if (!navigator.mounted) return;
            unawaited(
              openServerAgents(navigator.context, connection, hub: hub),
            );
          },
        );
        return;
      }
      // A message sent meanwhile took this chat (the chip is gone), or
      // another screen covers it: the empty thread stays on the server and
      // nothing on the phone is replaced.
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) {
        thread.dispose();
        return;
      }
      final agent = _offer.agents.where((a) => a.id == pick.agent).firstOrNull;
      // The route takes its own lease before this one goes.
      unawaited(
        openAgentThread(
          context,
          thread,
          agent: agent,
          hub: hub,
          initialText: widget.takeDraft(),
          // Beside the list of a wide window the chat's route is the
          // pane's own: the thread goes on top of it.
          replace:
              ModalRoute.of(
                context,
              )?.settings.name?.startsWith('session-pane:') !=
              true,
        ),
      );
    } finally {
      lease.release();
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_offer.isEmpty) return widget.fallback;
    final s = AgentsTexts.of(context).s;
    final name = widget.name ?? s.agtHermes;
    // L2 (the owner, 04-dic, v60-B): the profile's chip with its sprite and a
    // chevron, no longer «Hablar con: Hermes»; it opens the same choice.
    return ChatDraftChip(
      key: const ValueKey('agents-talk-to'),
      leading: widget.face ?? const Icon(HIcons.smart_toy_outlined),
      label: name,
      chevron: true,
      semanticsLabel: s.agtTalkToCurrent(name),
      onTap: _starting ? null : _choose,
    );
  }
}
