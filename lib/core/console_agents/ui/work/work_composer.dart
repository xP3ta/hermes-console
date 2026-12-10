// The one box of a thread and of an agent's chat (mock v2/01-compositor-steer,
// v8-1, v8-2): «+», the recipient's mark inside the box (a chevron when there
// is someone else to write to), the text and ↑. It writes to the agent that
// is working, else to the bot that leads the thread, else to its coder.
//
// While the agent works a message corrects its turn (steer, `when: now`) by
// default. With «Cola» chosen in Settings ([WorkBusyInputPrefs]), or for an
// agent that takes no steer (`steer` other than `native`, which the plugin
// queues anyway: hub.py `deliver`), it waits over the box as «En cola»: «→
// Steer» sends it now, ✕ drops it, and it goes on its own (`when: after`)
// when the turn ends. The plugin has no way to withdraw a queued message
// (`Hub.after` only grows and pops), so that wait is kept here; a box that
// closes first hands what it holds to the plugin's own queue.
//
// Once the owner starts writing (focus, text or a chip) the recipient stays
// the one shown until the message goes or the owner picks another: a turn
// that ends meanwhile never sends the text somewhere else (desktop review
// finding 3). Images and files go with the message when the server has
// `work_attachments` (§10.19, [WorkAttachmentsController]).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/attachment_source_sheet.dart';
import '../../../widgets/chat/console_composer.dart'
    show ConsoleComposer, ConsoleSendAction, kConsoleComposerSideInset;
import '../../console_agents_errors.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_actions.dart';
import 'work_attachments.dart';
import 'work_busy_input.dart';
import '../../../bots/ui/room/room_dictation.dart';
import 'work_composer_dictation.dart';
import 'work_composer_parts.dart';
import 'work_texts.dart';

/// Where a message goes: an agent's session, or the bot's chat.
sealed class WorkTarget {
  const WorkTarget();
}

final class WorkAgentTarget extends WorkTarget {
  const WorkAgentTarget(this.agent);
  final WorkAgent agent;

  @override
  bool operator ==(Object other) =>
      other is WorkAgentTarget && other.agent.session == agent.session;

  @override
  int get hashCode => agent.session.hashCode;
}

final class WorkBotTarget extends WorkTarget {
  const WorkBotTarget(this.profile, this.label);
  final String profile;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is WorkBotTarget && other.profile == profile;

  @override
  int get hashCode => profile.hashCode;
}

/// A helper the owner may write to: one asked for by an agent, with its own
/// session, that takes messages now (`accepting_steer`, §10.17).
bool workHelperWritable(Work work, WorkAgent agent) {
  if (!agent.isHelper) return true;
  final id = agent.subagentId;
  if (id == null || agent.session == null) return false;
  for (final sub in work.subagents) {
    if (sub.id == id) return sub.acceptingSteer && sub.status.live;
  }
  return false;
}

/// Everyone the box can write to: the bot first, then the agents that have a
/// session, then the helpers that take messages.
List<WorkTarget> workTargets(Work work) => [
  if (work.createdBy.isBot && work.createdBy.profile != null)
    WorkBotTarget(work.createdBy.profile!, WorkTexts.botName(work)),
  for (final agent in work.agents)
    if (agent.session != null && workHelperWritable(work, agent))
      WorkAgentTarget(agent),
];

/// What `work.send {to}` names: a helper by its `subagent_id` (the plugin
/// then says which one answered), anyone else by its session.
String workSendAddress(WorkAgent agent) =>
    agent.isHelper ? agent.subagentId ?? agent.session! : agent.session!;

/// The agent takes a correction in the middle of its turn: the plugin steers
/// only a `native` one (hub.py `deliver`); a helper that takes messages
/// (`accepting_steer`) always does.
bool workTakesSteer(WorkAgent agent) =>
    agent.isHelper || agent.steer == WorkSteer.native;

/// Whom the box writes to when the owner chose nobody: whoever of the team is
/// working, else the bot, else the coder.
WorkTarget? workDefaultTarget(Work work) {
  WorkAgent? busy;
  for (final agent in work.team) {
    if ((agent.running || agent.waiting) && agent.session != null) {
      busy = agent;
      break;
    }
  }
  if (busy != null) return WorkAgentTarget(busy);
  final targets = workTargets(work);
  if (targets.firstOrNull case final WorkBotTarget bot) return bot;
  final coder = work.coder;
  if (coder?.session != null) return WorkAgentTarget(coder!);
  return targets.firstOrNull;
}

class WorkComposer extends StatefulWidget {
  const WorkComposer({
    required this.work,
    required this.feed,
    required this.onSend,
    required this.onBot,
    this.fixedTarget,
    this.onStop,
    this.dictation,
    super.key,
  });

  final Work work;
  final WorkFeed feed;

  /// Sends to an agent ([session] is its session or a helper's id); [now]
  /// corrects the turn in progress; [attachments] are uploaded ids.
  final Future<WorkDelivery> Function(
    String text, {
    required String session,
    required bool now,
    List<String>? attachments,
  })
  onSend;

  /// Writes to the bot (its own chat).
  final Future<void> Function(WorkBotTarget bot, String text) onBot;

  /// An agent's own conversation: the box writes only to it.
  final String? fixedTarget;

  /// Stops the agent: the box's stop while it works and nothing is written.
  /// Null: no stop.
  final VoidCallback? onStop;

  /// The microphone's dictation (auditoría C6). Null: the box makes its
  /// own when this build has voice and the connection can write.
  final RoomDictation? dictation;

  @override
  State<WorkComposer> createState() => _WorkComposerState();
}

/// A message waiting over the box for its agent's turn to end.
final class _Held {
  _Held({required this.text, required this.session, required this.address});

  final String text;

  /// The agent's session (to find it in the thread) and what `work.send`
  /// names ([workSendAddress]).
  final String session;
  final String address;

  /// It failed to go on its own: it waits for the owner.
  bool stuck = false;
}

class _WorkComposerState extends State<WorkComposer>
    with WidgetsBindingObserver {
  final TextEditingController _text = TextEditingController();
  final FocusNode _focus = FocusNode();
  late final WorkAttachmentsController _files = WorkAttachmentsController(
    feed: widget.feed,
  );
  final GlobalKey _chipKey = GlobalKey();
  final WorkBusyInputPrefs _prefs = WorkBusyInputPrefs.shared;
  final List<_Held> _held = [];
  WorkTarget? _chosen;

  /// The recipient shown when the owner started writing; kept until the
  /// message goes or the owner picks one.
  WorkTarget? _frozen;
  bool _sending = false;
  bool _picking = false;

  /// The dictation this box made itself (none was given).
  RoomDictation? _ownDictation;
  bool _dictationResolved = false;

  RoomDictation? get _dictation => widget.dictation ?? _ownDictation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dictationResolved || widget.dictation != null) return;
    _dictationResolved = true;
    _ownDictation = workOwnDictation(context, widget.feed.connection);
  }

  @override
  void initState() {
    super.initState();
    _text.addListener(_onText);
    _focus.addListener(_freeze);
    _files.addListener(_onFiles);
    _prefs.addListener(_onPrefs);
    WidgetsBinding.instance.addObserver(this);
  }

  /// The app goes to the background (and may be killed there): what waits
  /// on the phone goes to the plugin's own queue now, so nothing is lost.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The phone's own picker (for «+») also sends the app to the
    // background: that is not leaving, nothing is handed over then.
    if (_picking) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _flush();
      if (mounted) setState(() {});
    }
  }

  /// Hands every waiting message to the plugin's queue (now:false), in
  /// order, one after the other. One that fails while the box is still on
  /// screen comes back over it, with the ones after it, marked to be sent
  /// again: nothing is dropped in silence (review v2).
  void _flush() {
    final pending = List<_Held>.of(_held);
    if (pending.isEmpty) return;
    _held.clear();
    final send = widget.onSend;
    unawaited(() async {
      for (var i = 0; i < pending.length; i++) {
        final held = pending[i];
        try {
          await send(held.text, session: held.address, now: false);
        } on Object {
          if (mounted) {
            setState(() {
              for (final back in pending.skip(i)) {
                back.stuck = true;
                _held.add(back);
              }
            });
          }
          // A closed box has no one left to tell.
          return;
        }
      }
    }());
  }

  bool _hadText = false;

  void _onText() {
    final has = _text.text.trim().isNotEmpty;
    _freeze();
    if (has != _hadText) setState(() => _hadText = has);
  }

  void _onFiles() {
    _freeze();
    if (mounted) setState(() {});
  }

  void _onPrefs() {
    if (mounted) setState(() {});
  }

  /// The owner is writing: focus, text or a chip.
  bool get _engaged =>
      _focus.hasFocus || _text.text.isNotEmpty || !_files.isEmpty;

  void _freeze() {
    if (widget.fixedTarget != null || _chosen != null) return;
    if (_engaged) {
      _frozen ??= workDefaultTarget(widget.work);
    } else {
      _frozen = null;
    }
  }

  @override
  void didUpdateWidget(WorkComposer old) {
    super.didUpdateWidget(old);
    // A turn that ended sends what waited for it (after this frame: sending
    // tells the thread, which is being built now).
    final due = [
      for (final held in _held)
        if (!held.stuck && !_inTurn(held.session)) held,
    ];
    if (due.isEmpty) return;
    _held.removeWhere(due.contains);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // In the order they were written.
      unawaited(() async {
        for (final held in due) {
          await _release(held);
        }
      }());
    });
  }

  /// The agent of [session] is still in its turn (working or waiting for
  /// the owner).
  bool _inTurn(String session) {
    final agent = widget.work.agentForSession(session);
    return agent != null && (agent.running || agent.waiting);
  }

  @override
  void dispose() {
    // What still waits goes to the plugin's own queue: nothing is lost.
    _flush();
    WidgetsBinding.instance.removeObserver(this);
    _prefs.removeListener(_onPrefs);
    _text.dispose();
    _focus.dispose();
    _files.removeListener(_onFiles);
    _files.dispose();
    final own = _ownDictation;
    if (own != null) {
      if (own.recording) unawaited(own.cancel());
      own.dispose();
    }
    super.dispose();
  }

  /// [target] as the thread now lists it (its row may have changed).
  WorkTarget? _current(WorkTarget? target) {
    if (target == null) return null;
    for (final candidate in workTargets(widget.work)) {
      if (candidate == target) return candidate;
    }
    return null;
  }

  WorkTarget? _target() {
    final fixed = widget.fixedTarget;
    if (fixed != null) {
      final agent = widget.work.agentForSession(fixed);
      return agent == null ? null : WorkAgentTarget(agent);
    }
    return _current(_chosen) ??
        _current(_frozen) ??
        workDefaultTarget(widget.work);
  }

  String _name(WorkTarget target) => switch (target) {
    WorkBotTarget(:final label) => label,
    WorkAgentTarget(:final agent) => WorkTexts.of(
      context,
    ).agentName(agent, widget.feed.agentLabel),
  };

  String _subtitle(WorkTarget target) {
    final s = Strings.of(context);
    final t = WorkTexts.of(context);
    return switch (target) {
      WorkBotTarget() => s.hilCmpLeadsThread,
      WorkAgentTarget(:final agent) when agent.running => s.hilCmpWorkingNow,
      WorkAgentTarget(:final agent) when agent.isHelper => s.hilCHelperOf(
        t.agentName(
          widget.work.agentForSession(agent.parent),
          widget.feed.agentLabel,
        ),
      ),
      WorkAgentTarget(:final agent) => t.role(agent.role),
    };
  }

  Widget _mark(WorkTarget target, {double size = 18}) => WorkRecipientMark(
    agent: target is WorkAgentTarget ? target.agent : null,
    botProfile: target is WorkBotTarget ? target.profile : null,
    label: _name(target),
    connectionId: widget.feed.connection.id,
    size: size,
  );

  Future<void> _pick(WorkTarget? current) async {
    final chosen = await showWorkTargetList<WorkTarget>(
      context: context,
      anchorKey: _chipKey,
      selected: current,
      rows: [
        for (final target in workTargets(widget.work))
          WorkTargetRow(
            key: ValueKey(switch (target) {
              WorkBotTarget() => 'work-target-bot',
              WorkAgentTarget(:final agent) => 'work-target-${agent.session}',
            }),
            value: target,
            mark: _mark(target, size: 20),
            name: _name(target),
            subtitle: _subtitle(target),
          ),
      ],
    );
    if (chosen != null && mounted) setState(() => _chosen = chosen);
  }

  Future<void> _attach(AttachmentSourceChoice source) async {
    if (_picking) return;
    _picking = true;
    try {
      final picked = await pickWorkAttachments(source);
      if (picked == null || picked.isEmpty || !mounted) return;
      final left = await _files.add(picked);
      if (left != null && mounted) {
        showWorkNotice(context, workAttachmentProblemText(context, left));
      }
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      _picking = false;
    }
  }

  void _retry(String localId) => unawaited(_files.retry(localId));

  /// What a delivery means for the owner; null says nothing.
  String? _deliveryNotice(WorkDelivery delivered) {
    final s = Strings.of(context);
    return switch (delivered) {
      WorkDelivery.queued => s.hilSentQueued,
      WorkDelivery.restart => s.hilSentRestart,
      WorkDelivery.now || WorkDelivery.unknown => null,
    };
  }

  Future<void> _send() async {
    // A «Cola» saved on the phone applies from the first message.
    await _prefs.ready;
    if (!mounted) return;
    final text = _text.text.trim();
    final target = _target();
    final ids = _files.ready ? _files.ids : const <String>[];
    if ((text.isEmpty && ids.isEmpty) || target == null || _sending) return;
    if (!_files.isEmpty && !_files.ready) return;
    final s = Strings.of(context);
    // «Cola» on the phone only for an agent that takes a steer (so «→
    // Steer» and ✕ mean something); one that does not goes straight to the
    // plugin's own queue below, where nothing can be lost.
    if (target case WorkAgentTarget(:final agent)
        when (agent.running || agent.waiting) &&
            ids.isEmpty &&
            _prefs.mode == WorkBusyInput.queue &&
            workTakesSteer(agent)) {
      // It waits over the box for the turn to end.
      setState(
        () => _held.add(
          _Held(
            text: text,
            session: agent.session!,
            address: workSendAddress(agent),
          ),
        ),
      );
      _text.clear();
      _frozen = null;
      _freeze();
      return;
    }
    setState(() => _sending = true);
    try {
      switch (target) {
        case WorkBotTarget():
          // The bot's chat takes no thread attachments: the button is off.
          if (ids.isNotEmpty) return;
          _text.clear();
          await widget.onBot(target, text);
        case WorkAgentTarget(:final agent):
          // Steer while it works (when it takes one and the owner did not
          // choose the queue); files while it works wait in the plugin.
          final now =
              !agent.running ||
              (workTakesSteer(agent) && _prefs.mode == WorkBusyInput.steer);
          final delivered = await widget.onSend(
            text,
            session: workSendAddress(agent),
            now: now,
            attachments: ids.isEmpty ? null : ids,
          );
          if (!mounted) return;
          _text.clear();
          if (ids.isNotEmpty) _files.sent();
          final notice =
              agent.running &&
                  !workTakesSteer(agent) &&
                  _prefs.mode == WorkBusyInput.steer
              ? s.hilCmpNoSteer(_name(target))
              : _deliveryNotice(delivered);
          if (notice != null) showWorkNotice(context, notice);
      }
      // Sent: the next message follows whoever works then.
      _frozen = null;
      _freeze();
    } on ConsoleAgentsRpcException catch (error) {
      if (!mounted) return;
      // The text and the chips stay: a refused message spends no id.
      if (ids.isNotEmpty && error.reason == ConsoleAgentsRpcReason.notFound) {
        _files.expire();
        showWorkNotice(
          context,
          workAttachmentProblemText(context, WorkAttachmentProblem.expired),
        );
      } else if (ids.isNotEmpty &&
          error.reason == ConsoleAgentsRpcReason.hostUnreachable) {
        showWorkNotice(
          context,
          workAttachmentProblemText(
            context,
            WorkAttachmentProblem.hostUnreachable,
          ),
        );
      } else {
        showWorkError(context, error);
      }
    } on Object catch (error) {
      // The text stays: nothing is lost.
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Sends [held]: now as a correction ([now]), or because its turn ended.
  /// A failure puts it back over the box, for the owner to decide.
  Future<void> _release(_Held held, {bool now = false}) async {
    if (mounted) setState(() => _held.remove(held));
    try {
      final delivered = await widget.onSend(
        held.text,
        session: held.address,
        now: now,
      );
      if (!mounted) return;
      final notice = _deliveryNotice(delivered);
      if (notice != null) showWorkNotice(context, notice);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        held.stuck = true;
        _held.add(held);
      });
      showWorkError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final target = _target();
    if (target == null) return const SizedBox.shrink();
    final agent = target is WorkAgentTarget ? target.agent : null;
    final working = agent?.running ?? false;
    final name = _name(target);
    final hint = !working
        ? s.hilCmpWriteHint(name)
        : workTakesSteer(agent!) && _prefs.mode == WorkBusyInput.steer
        ? s.hilCmpSteerHint(name)
        : s.hilCmpQueueHint(name);
    final toBot = target is WorkBotTarget;
    final canAttach = _files.available && !toBot;
    final filesOk = _files.isEmpty || (_files.ready && !toBot);
    final canSend = (_hadText || _files.ready) && filesOk && !_sending;
    WorkAttachmentProblem? problem;
    for (final chip in _files.chips) {
      problem ??= _files.problemOf(chip.localId);
    }
    final String? note = toBot && !_files.isEmpty
        ? s.hilCAttachNotToBot
        : problem != null
        ? workAttachmentProblemText(context, problem)
        : !_files.isEmpty
        ? s.hilCAttachLimits
        : null;
    final choices = widget.fixedTarget == null
        ? workTargets(widget.work)
        : const <WorkTarget>[];
    final stop = widget.onStop;
    final chip = WorkRecipientChip(
      key: const ValueKey('work-recipient'),
      anchorKey: _chipKey,
      mark: _mark(target),
      name: name,
      onPick: choices.length > 1 ? () => unawaited(_pick(target)) : null,
    );
    final dictation = _dictation;
    Widget box(BuildContext context) => ConsoleComposer(
      key: const ValueKey('work-composer-box'),
      controller: _text,
      focusNode: _focus,
      hintText: hint,
      onSend: (_, _) => unawaited(_send()),
      // With the agent working, send names what it does in its tooltip;
      // the box shows the plain circle (1462: no «Cola» button).
      sendAction: !working
          ? null
          : workTakesSteer(agent!) && _prefs.mode == WorkBusyInput.steer
          ? ConsoleSendAction.steer
          : ConsoleSendAction.queue,
      sendEnabled: canSend,
      busy: _sending,
      onAttach: canAttach ? (source) => unawaited(_attach(source)) : null,
      attachEnabled:
          !_sending &&
          _files.chips.length < WorkAttachmentsController.maxPerMessage,
      attachments: _files.chips,
      onRemoveAttachment: _files.remove,
      onRetryAttachment: _retry,
      showStop: working && stop != null && !_hadText && _files.isEmpty,
      onStop: stop,
      // The thin line at rest (v29, T3): no mascot inside the box. In a
      // thread the recipient opens in the row under the text while
      // writing; an agent's own chat has nobody else to pick, so no logo
      // at all: the hint names the agent (the owner).
      footer: widget.fixedTarget != null
          ? null
          : Align(alignment: AlignmentDirectional.centerStart, child: chip),
      footerInside: true,
      dictation: dictation == null
          ? null
          : workComposerDictation(context, dictation, _text),
    );
    final composer = dictation == null
        ? box(context)
        : ListenableBuilder(
            listenable: dictation,
            builder: (context, _) => box(context),
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final held in _held)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: kConsoleComposerSideInset,
            ),
            child: WorkQueuedStrip(
              key: ObjectKey(held),
              text: held.text,
              // A message that failed to go can always be sent again: as a
              // steer when the owner taps «→ Steer» on a working agent;
              // otherwise to the plugin's own queue.
              onSteer: _canSteer(held) || held.stuck
                  ? () => unawaited(_release(held, now: _canSteer(held)))
                  : null,
              onRemove: () => setState(() => _held.remove(held)),
            ),
          ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              kConsoleComposerSideInset + HermesSpace.x2,
              HermesSpace.x1,
              kConsoleComposerSideInset,
              0,
            ),
            child: Text(
              note,
              key: const ValueKey('work-attachments-note'),
              style: HermesType.support.copyWith(
                color: problem != null ? colors.warning : colors.textSecondary,
              ),
            ),
          ),
        composer,
      ],
    );
  }

  /// «→ Steer» on a waiting message: its agent is still at work and takes a
  /// correction.
  bool _canSteer(_Held held) {
    final agent = widget.work.agentForSession(held.session);
    return agent != null && workTakesSteer(agent);
  }
}

/// What [problem] means, in the app's language.
String workAttachmentProblemText(
  BuildContext context,
  WorkAttachmentProblem problem,
) {
  final s = Strings.of(context);
  return switch (problem) {
    WorkAttachmentProblem.tooLarge => s.hilCAttachTooLarge,
    WorkAttachmentProblem.tooMany => s.hilCAttachTooMany,
    WorkAttachmentProblem.serverFull => s.hilCAttachServerFull,
    WorkAttachmentProblem.expired => s.hilCAttachExpired,
    WorkAttachmentProblem.refused => s.hilCAttachRefused,
    WorkAttachmentProblem.hostUnreachable => s.hilCAttachHostUnreachable,
    WorkAttachmentProblem.unreadable => s.hilCAttachUnreadable,
    WorkAttachmentProblem.failed => s.hilCAttachFailed,
  };
}
