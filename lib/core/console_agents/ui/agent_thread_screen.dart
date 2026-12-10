// An agent thread (plan §3.2 lane A, `agent_thread_screen.dart`).
//
// A screen of its own, not `ChatScreen` (the Hermes chat, frozen for
// 1.4.5). Laid out like the agent chat of ccode SESSIONS (`SessionView`):
// a header with the agent, folder, state and the model button over the
// timeline and the composer. It reuses the chat's pieces: the answer
// bubble ([ReplyBubble] + [ChatMarkdownBody]), the user's text
// ([UserMessageText]) and the step row of a turn ([ActivityStepRow], with
// the chat's tool titles).
//
// Approvals offer only «Allow once» and «Deny». A `signed_out` agent points
// to the sign-in step of the setup (DESPLIEGUE.md step 6: an empty HOME,
// `env -i` from `/`), with a button that opens the setup steps there, and
// quotes its `login` inside that text only, never as a command to paste on
// its own as the service account; the phone never runs it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../design/hicons.dart';
import '../../design/modal.dart';
import '../../theme/app_theme.dart';
import '../agent_thread_controller.dart';
import '../agent_timeline.dart';
import '../console_agents_client.dart';
import '../console_agents_errors.dart';
import '../console_agents_hub.dart';
import '../console_agents_models.dart';
import 'agent_permission_card.dart';
import 'agent_rename_dialog.dart';
import 'agent_thread_header.dart';
import 'agent_thread_title.dart';
import 'agent_timeline_views.dart';
import 'agents_texts.dart';
import 'server_agents_screen.dart';
import '../../design/tokens.dart' show HermesSpace, HermesType;
import '../../widgets/console_loader.dart';
import '../../widgets/floating_chat_header.dart' show FloatingHeaderButton;

class AgentThreadScreen extends StatefulWidget {
  const AgentThreadScreen({
    required this.controller,
    this.agent,
    this.ownsController = true,
    this.sharedServer = true,
    this.initialText = '',
    this.hub,
    super.key,
  });

  /// The hub the thread's client belongs to; null for the app's.
  final ConsoleAgentsHub? hub;

  /// A shared (service mode) server: a signed-out notice offers its setup
  /// steps.
  final bool sharedServer;

  /// Typed before the thread existed (a new chat handed over to an agent).
  final String initialText;

  final AgentThreadController controller;

  /// The agent's catalog row, for its name in the header.
  final ConsoleAgent? agent;

  /// Disposes [controller] (and detaches the thread) when the screen goes.
  final bool ownsController;

  @override
  State<AgentThreadScreen> createState() => _AgentThreadScreenState();
}

class _AgentThreadScreenState extends State<AgentThreadScreen> {
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();
  bool _stickToBottom = true;
  bool _scrollQueued = false;
  int _lastItemCount = 0;

  /// «Check again» on a signed-out notice, in flight.
  bool _checkingSignIn = false;

  /// «Start a new chat» after `resume_failed`, in flight.
  bool _startingNewChat = false;

  AgentThreadController get _c => widget.controller;

  /// A read-only connection reads the thread: no composer, stop, model,
  /// commands, rename, retry or approval buttons (the client refuses those
  /// methods anyway).
  bool get _readOnly => _c.client.readOnly;

  @override
  void initState() {
    super.initState();
    _composer.text = widget.initialText;
    _c.addListener(_onChange);
    _c.streamingListenable.addListener(_onStreamingDelta);
    _c.client.status.addListener(_onChange);
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      _stickToBottom = pos.maxScrollExtent - pos.pixels < 48;
    });
  }

  @override
  void dispose() {
    _c.removeListener(_onChange);
    _c.streamingListenable.removeListener(_onStreamingDelta);
    _c.client.status.removeListener(_onChange);
    if (widget.ownsController) _c.dispose();
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    final error = _c.lastError;
    if (error != null) {
      final text = AgentsTexts.of(context).error(error);
      _c.clearError();
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(text)));
    }
    setState(() {});
    final count = _c.items.length;
    if (_stickToBottom || count != _lastItemCount) {
      _lastItemCount = count;
      if (_stickToBottom) _scheduleScrollToBottom();
    }
  }

  void _onStreamingDelta() {
    if (!mounted || !_stickToBottom) return;
    _scheduleScrollToBottom();
  }

  void _scheduleScrollToBottom() {
    if (_scrollQueued) return;
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (!mounted || !_stickToBottom || !_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      if ((end - _scroll.position.pixels).abs() < 1) return;
      _scroll.jumpTo(end);
    });
  }

  /// Asks the server for the agent's state now and says it. The thread
  /// stays: the next message continues it.
  Future<void> _checkSignIn() async {
    if (_checkingSignIn) return;
    setState(() => _checkingSignIn = true);
    final text = await agentSignInState(context, _c.client, _c.session.agent);
    if (!mounted) return;
    setState(() => _checkingSignIn = false);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// A new thread with the same agent and folder, in this one's place. The
  /// old thread stays on the server.
  Future<void> _startNewChat() async {
    if (_startingNewChat) return;
    setState(() => _startingNewChat = true);
    try {
      final thread = await AgentThreadController.create(
        _c.client,
        agent: _c.session.agent,
        cwd: _c.session.cwd,
        // The same Console Code account (§10.20), if this one had one.
        account: _c.session.account,
      );
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) {
        thread.dispose();
        return;
      }
      unawaited(
        openAgentThread(
          context,
          thread,
          agent: widget.agent,
          hub: widget.hub,
          // Unsent text goes along to the new thread.
          initialText: _composer.text,
          replace: true,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      showAgentStartError(
        context,
        error,
        onSeeSessions: () {
          if (mounted) unawaited(_seeSessions());
        },
      );
    } finally {
      if (mounted) setState(() => _startingNewChat = false);
    }
  }

  /// To the server's sessions, where one is closed or deleted; the thread is
  /// resumed again on the way back.
  Future<void> _seeSessions() async {
    await openThreadServerAgents(context, _c.client, hub: widget.hub);
    if (mounted) await _c.reload();
  }

  /// The notice that offers a new chat: the last «could not open the earlier
  /// conversation» that no answer followed.
  AgentNoticeItem? _newChatNotice() {
    if (_readOnly) return null;
    for (final item in _c.items.reversed) {
      if (item is AgentAssistantItem) return null;
      if (item is AgentNoticeItem &&
          item.kind == AgentNoticeKind.resumeFailed) {
        return item;
      }
    }
    return null;
  }

  Future<void> _send() async {
    final text = _composer.text;
    if (text.trim().isEmpty) return;
    try {
      await _c.send(text);
      _composer.clear();
      _stickToBottom = true;
    } on ConsoleAgentsTextTooLarge {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(AgentsTexts.of(context).textTooLong)),
      );
    }
  }

  Future<void> _rename() async {
    final title = await showAgentRenameDialog(
      context,
      current: _c.session.title,
    );
    if (title != null) await _c.rename(title);
  }

  Future<void> _pickCommand() async {
    final command = await showHermesOptions<AgentSlashCommand>(
      context: context,
      title: AgentsTexts.of(context).commands,
      options: [
        for (final c in _c.commands)
          HermesOption(
            value: c,
            label: '/${c.name}',
            subtitle: c.description.isEmpty ? null : c.description,
          ),
      ],
    );
    if (command != null && mounted) _insertCommand(command);
  }

  void _insertCommand(AgentSlashCommand command) {
    final text = '/${command.name} ';
    _composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    final session = _c.session;
    final agentName = widget.agent?.displayName ?? session.agent;
    final title = agentThreadTitle(
      title: session.title,
      agentName: agentName,
      cwd: session.cwd,
      firstMessage: _c.items.whereType<AgentUserItem>().firstOrNull?.text,
    );
    final state = t.stateLabel(
      _c.running ? AgentSessionState.running : session.state,
    );
    final subtitle = [
      if (title != agentName) agentName,
      if (session.cwd.isNotEmpty) session.cwd,
      if (state.isNotEmpty) state,
    ].join(' · ');
    // R10: the header language of Hermes' chat, no AppBar.
    final header = AgentThreadHeader(
      key: const ValueKey('agent-thread-header'),
      title: title,
      subtitle: subtitle,
      actions: [
        if (_c.models.isNotEmpty && !_readOnly)
          HermesMenuButton<String>(
            key: const ValueKey('agent-model-menu'),
            tooltip: t.model,
            icon: const Icon(HIcons.tune_rounded),
            onSelected: _c.setModel,
            actions: (context) => [
              for (final m in _c.models)
                HermesAction(
                  value: m.id,
                  label: m.label.isNotEmpty ? m.label : m.id,
                  selected: m.label == session.model || m.id == session.model,
                ),
            ],
          ),
        if (_c.commands.isNotEmpty && !_readOnly)
          FloatingHeaderButton(
            key: const ValueKey('agent-commands-menu'),
            tooltip: t.commands,
            icon: HIcons.terminal_rounded,
            onPressed: _pickCommand,
          ),
        if (!_readOnly)
          FloatingHeaderButton(
            tooltip: t.renameSession,
            icon: HIcons.edit_outlined,
            onPressed: _rename,
          ),
      ],
    );
    final body = _body(context, t, agentName);
    // The header stays out of the measure: the cards keep the share of the
    // body they had under the AppBar (agent_screens_test, the notice).
    return Scaffold(
      body: Column(
        children: [
          header,
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, AgentsTexts t, String agentName) =>
      LayoutBuilder(
        builder: (context, constraints) => Column(
          children: [
            _ConnectionBanner(client: _c.client),
            if (_c.limitReached && !_readOnly)
              _LimitBanner(onSeeSessions: _seeSessions),
            if (_c.preapprovedRules) const _PreapprovedLine(),
            Expanded(child: _timeline(context, t)),
            // Several cards, or a long command, scroll among themselves.
            if (_c.openApprovals.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * 0.55,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final request in _c.openApprovals)
                        AgentPermissionCard(
                          key: ValueKey('agent-approval-${request.requestId}'),
                          request: request,
                          agentName: agentName,
                          // §10.25: a cut command says so.
                          cardsFull: _c.client.features.contains('cards_full'),
                          // §10.26: a change card lists its files and diffs.
                          cardsDiff: _c.client.features.contains('cards_diff'),
                          answering: _c.isAnswering(request.requestId),
                          onAnswer: _readOnly
                              ? null
                              : (choice) =>
                                    _c.respond(request.requestId, choice),
                        ),
                    ],
                  ),
                ),
              ),
            if (_readOnly) _readOnlyBar(context) else _composerBar(context, t),
          ],
        ),
      );

  Widget _timeline(BuildContext context, AgentsTexts t) {
    if (_c.loading && _c.items.isEmpty) {
      return const Center(child: ConsoleLoader.large());
    }
    final loadError = _c.loadError;
    if (loadError != null && _c.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(t.error(loadError), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _c.reload, child: Text(t.retry)),
            ],
          ),
        ),
      );
    }
    final items = _c.items;
    final streaming = _c.streamingText;
    final waiting =
        _c.running &&
        streaming.isEmpty &&
        (items.isEmpty ||
            items.last is! AgentStepItem ||
            !(items.last as AgentStepItem).step.isRunning);
    final extra = (streaming.isNotEmpty ? 1 : 0) + (waiting ? 1 : 0);
    final newChatNotice = _newChatNotice();
    return ListView.builder(
      key: const ValueKey('agent-timeline'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x3,
        HermesSpace.x3,
        HermesSpace.x3,
        HermesSpace.x4,
      ),
      itemCount: items.length + extra,
      itemBuilder: (context, index) {
        if (index < items.length) {
          final item = items[index];
          return KeyedSubtree(
            key: ValueKey('agent-item-${item.key}'),
            child: AgentItemView(
              agentLabel: widget.agent?.displayName ?? _c.session.agent,
              sharedServer: widget.sharedServer,
              onCheckSignIn: _checkingSignIn ? null : _checkSignIn,
              offersNewChat: identical(item, newChatNotice),
              onNewChat: _startingNewChat ? null : _startNewChat,
              item: item,
              onRetry: item is AgentUserItem && !_readOnly
                  ? () => _c.retry(item)
                  : null,
            ),
          );
        }
        if (streaming.isNotEmpty && index == items.length) {
          return ValueListenableBuilder<String>(
            key: const ValueKey('agent-streaming-host'),
            valueListenable: _c.streamingListenable,
            builder: (context, text, _) => AgentAssistantBubble(
              key: const ValueKey('agent-streaming'),
              text: text,
              live: true,
            ),
          );
        }
        return Padding(
          key: const ValueKey('agent-thinking'),
          padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
          child: Text(
            t.thinking,
            style: TextStyle(color: Theme.of(context).hermes.textSecondary),
          ),
        );
      },
    );
  }

  Widget _readOnlyBar(BuildContext context) => SafeArea(
    top: false,
    child: Container(
      key: const ValueKey('agent-read-only'),
      width: double.infinity,
      padding: const EdgeInsets.all(HermesSpace.x3),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Theme.of(context).hermes.divider),
        ),
      ),
      child: Text(
        AgentsTexts.of(context).s.readOnlyNotice,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).hermes.textSecondary),
      ),
    ),
  );

  Widget _composerBar(BuildContext context, AgentsTexts t) {
    final colors = Theme.of(context).hermes;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x3,
          HermesSpace.x2,
          HermesSpace.x2,
          HermesSpace.x2,
        ),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.divider)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('agent-composer'),
                controller: _composer,
                minLines: 1,
                maxLines: 6,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: t.composerHint,
                  border: InputBorder.none,
                ),
              ),
            ),
            if (_c.running)
              IconButton(
                key: const ValueKey('agent-stop'),
                tooltip: t.stop,
                icon: Icon(HIcons.stop_rounded, color: colors.error),
                onPressed: _c.stop,
              ),
            IconButton(
              key: const ValueKey('agent-send'),
              tooltip: t.send,
              icon: Icon(HIcons.send_rounded, color: colors.accent),
              onPressed: _send,
            ),
          ],
        ),
      ),
    );
  }
}

/// Reconnecting or failed: one line over the timeline.
class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner({required this.client});
  final ConsoleAgentsClient client;

  @override
  Widget build(BuildContext context) {
    final status = client.status.value;
    if (status.ready || status.state == ConsoleAgentsConnectionState.idle) {
      return const SizedBox.shrink();
    }
    final t = AgentsTexts.of(context);
    final colors = Theme.of(context).hermes;
    final failed = status.state == ConsoleAgentsConnectionState.failed;
    final text = failed
        ? t.failure(status.failure ?? ConsoleAgentsFailureKind.unreachable)
        : t.reconnecting;
    return Material(
      key: const ValueKey('agent-connection-banner'),
      color: failed
          ? colors.error.withValues(alpha: 0.12)
          : colors.surfaceVariant,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.x3,
          vertical: HermesSpace.x2,
        ),
        child: Row(
          children: [
            Icon(
              failed ? HIcons.cloud_off_outlined : HIcons.refresh_rounded,
              size: 16,
              color: failed ? colors.error : colors.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5))),
            if (failed)
              TextButton(onPressed: client.reconnect, child: Text(t.retry)),
          ],
        ),
      ),
    );
  }
}

/// No room for this agent on the server: what to do, and the way there.
class _LimitBanner extends StatelessWidget {
  const _LimitBanner({required this.onSeeSessions});
  final VoidCallback onSeeSessions;

  @override
  Widget build(BuildContext context) {
    final t = AgentsTexts.of(context);
    return Material(
      key: const ValueKey('agent-limit-banner'),
      color: Theme.of(context).hermes.warning.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.x3,
          vertical: HermesSpace.x2,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t.s.acpLimit,
              style: const TextStyle(fontSize: HermesType.valueSize),
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('agent-see-sessions'),
                onPressed: onSeeSessions,
                child: Text(t.s.agtSeeSessions),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The agent's own rules let some commands run without a card.
class _PreapprovedLine extends StatelessWidget {
  const _PreapprovedLine();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      key: const ValueKey('agent-preapproved-rules'),
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x3,
        vertical: HermesSpace.x2,
      ),
      child: Row(
        children: [
          Icon(HIcons.info_outline_rounded, size: 16, color: colors.warning),
          const SizedBox(width: HermesSpace.x2),
          Expanded(
            child: Text(
              AgentsTexts.of(context).s.agtPreapprovedRules,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
