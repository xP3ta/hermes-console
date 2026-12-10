// Hilos inside a profile's chat (owner's design, 28–29 nov; T3 pill, v22):
// above the composer ONE pill (work_pill.dart): «● 👥 2/11» that opens
// «Agentes» in its place; nothing with no agent active (no «Guardar»:
// Hermes' agent decides and saves, owner 30 nov). What waits for the
// owner takes its place: a permission as a small pill with ✕/✓ that opens
// what it asks (work_permission_pill.dart). A computer's key, a sign-in
// or a failed thread are said in the thread itself (owner, 30 nov). A
// thread a bot proposes is never shown here as a proposal (owner, 29
// nov): the feed starts it. Where the profile delegated the transcript
// keeps one quiet line ([WorkChatAgentLine]); the chat's own live turn is
// never touched. It also creates the threads a bot could only propose
// (§10.12) when a turn ends. Nothing is shown, and nothing is called, on a
// server without Hilos.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/connection.dart';
import '../../../services/connection_manager.dart' show DashboardClient;
import '../../console_agents_models.dart';
import '../../../screens/git_hub_screen.dart' show GitHubScreen;
import '../../../work_hermes/work_git_copy.dart' show workGitCopies;
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../../work_proposals.dart';
import '../agent_permission_card.dart';
import 'work_actions.dart';
import 'work_agent_chat.dart' show WorkThreadLeases;
import 'work_agents_sheet.dart' show WorkAgentsHidden, showWorkAgentsSheet;
import 'work_changes_panel.dart';
import 'work_clock.dart';
import 'work_forge_view.dart' show WorkCambios;
import 'work_permission_pill.dart';
import 'work_pill.dart';
import 'work_texts.dart';
import '../../../widgets/chat/chat_live_work.dart';

/// The last turn of a chat's history, oldest first.
typedef WorkTurnReader =
    Future<List<Map<String, dynamic>>> Function(
      SavedConnection connection,
      String session,
      String profile,
    );

/// Test seam for the history read after a turn.
@visibleForTesting
WorkTurnReader? debugWorkTurnReader;

Future<List<Map<String, dynamic>>> _readTurn(
  SavedConnection connection,
  String session,
  String profile,
) async {
  final override = debugWorkTurnReader;
  if (override != null) return override(connection, session, profile);
  final dashboard = DashboardClient.lazy(connection);
  try {
    final page = await dashboard.getSessionMessagesPage(
      session,
      profile: profile,
      limit: 80,
      inlineImages: false,
    );
    return page.messages;
  } finally {
    dashboard.close();
  }
}

class WorkChatBand extends StatefulWidget {
  const WorkChatBand({
    required this.connection,
    required this.sessions,
    required this.session,
    required this.profile,
    required this.finishedTurns,
    this.hub,
    this.compact = false,
    this.hidden = false,
    this.onWorks,
    this.profileName,
    this.liveWork,
    super.key,
  });

  /// The profile's name as this chat shows it («xPeta»): a thread its bot
  /// proposes is said with it, never the plugin's label.
  final String? profileName;

  /// The chat's own live work (Hermes' subagents and background processes,
  /// owner 29 nov: «una sola píldora»): the one pill counts it with the
  /// threads and its sheet shows it. Without any thread the pill shows for
  /// it alone.
  final ChatLiveWork? liveWork;

  final SavedConnection connection;

  /// Every id this chat has had (a compressed chat changes its own).
  final Set<String> sessions;

  /// The id its history is read with now.
  final String session;
  final String profile;

  /// Counts the turns of this chat that ended while it was open.
  final ValueListenable<int> finishedTurns;
  final ConsoleAgentsHub? hub;

  /// The composer is in use. The band is one line whatever it is; kept for
  /// the chat that passes it.
  final bool compact;

  /// Something more urgent owns the space (the chat's own approval or
  /// question): the band steps aside. The chat's live turn is never touched.
  final bool hidden;

  /// The threads of this chat, told when the set changes (the chat puts a
  /// card of each delegated agent where its profile delegated).
  final ValueChanged<List<Work>>? onWorks;

  @override
  State<WorkChatBand> createState() => _WorkChatBandState();
}

class _WorkChatBandState extends State<WorkChatBand> {
  late WorkFeed _feed;
  final Set<String> _made = {};

  /// Permission cards being answered from the pill.
  final Set<String> _answering = {};

  /// The ids last told to [WorkChatBand.onWorks].
  String _told = '';

  /// The permission pill as drawn, and the band as wide as the input:
  /// what it asks opens from the one, never wider than the other.
  final GlobalKey _askFace = GlobalKey(debugLabel: 'work-permission-face');
  final GlobalKey _askBounds = GlobalKey(debugLabel: 'work-permission-band');

  @override
  void initState() {
    super.initState();
    _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);
    widget.finishedTurns.addListener(_onTurn);
    widget.liveWork?.attachThreadsOpener(_openFromChip);
    unawaited(WorkAgentsHidden.load(widget.connection.id));
  }

  /// The threads this band counts now (for the chat's own chip).
  List<String> _workIds = const [];

  /// The permission pill that took the chat's pill's place, kept for the
  /// one frame the pill needs to hear that it left.
  Widget? _heldStrip;

  /// The chat's chip (it draws the one pill when the chat has its own work)
  /// opens the threads' sheet from its face, with the chat's part in it.
  bool _openFromChip(GlobalKey anchor) {
    if (!mounted || _workIds.isEmpty) return false;
    unawaited(
      showWorkAgentsSheet(
        context,
        connection: widget.connection,
        workIds: _workIds,
        hub: widget.hub,
        anchorKey: anchor,
        extra: widget.liveWork?.section,
        liveWork: widget.liveWork,
      ),
    );
    return true;
  }

  @override
  void didUpdateWidget(WorkChatBand old) {
    super.didUpdateWidget(old);
    if (old.finishedTurns != widget.finishedTurns) {
      old.finishedTurns.removeListener(_onTurn);
      widget.finishedTurns.addListener(_onTurn);
    }
    if (old.connection.id != widget.connection.id || old.hub != widget.hub) {
      _feed.release();
      _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);
    }
  }

  @override
  void dispose() {
    final live = widget.liveWork;
    live?.detachThreadsOpener(_openFromChip);
    if (live != null) {
      // Gone with a strip showing: the chip must not stay hidden. After the
      // frame (the tree is locked now), and only if no band took over.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (live.hasThreadsOpener) return;
        live.publishBandBusy(false);
        live.publishThreads(ChatThreadsCount.none);
      });
    }
    widget.finishedTurns.removeListener(_onTurn);
    _feed.release();
    super.dispose();
  }

  void _onTurn() => unawaited(_materialize());

  Future<void> _materialize() async {
    final feed = _feed;
    final session = widget.session;
    final profile = widget.profile;
    if (!feed.visible || feed.readOnly || session.isEmpty) return;
    final List<Map<String, dynamic>> rows;
    try {
      rows = await _readTurn(widget.connection, session, profile);
    } on Exception {
      // Another device, or the server itself, may still make the thread.
      return;
    }
    if (!mounted || !identical(feed, _feed)) return;
    final drafts = workProposalDrafts(
      rows,
      chatSession: session,
      profile: profile,
      now: debugWorkNow(),
    );
    for (final draft in drafts) {
      if (!_made.add(draft.clientRequestId)) continue;
      try {
        await feed.run((client) => client.createWork(draft));
      } on Exception catch (error) {
        // A bot thread already handled once (P1, 1.2.0-c20): never again,
        // and nothing to say.
        if (workProposalAlreadyHandled(error)) continue;
        _made.remove(draft.clientRequestId);
        if (mounted) showWorkError(context, error);
      }
    }
  }

  /// Tells the chat which threads are its own, once per change of the set
  /// or of a copy's count of files not saved (the Git tab's badge reads
  /// that copy again).
  void _tell(List<Work> works) {
    final onWorks = widget.onWorks;
    if (onWorks == null) return;
    final ids = [for (final w in works) '${w.id}:${w.changes?.dirty}']..sort();
    final key = ids.join(',');
    if (key == _told) return;
    _told = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) onWorks(works);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      _feed,
      ?widget.liveWork,
      WorkAgentsHidden.changes,
    ]),
    builder: (context, _) {
      final works = !_feed.visible
          ? const <Work>[]
          : [
              for (final work in _feed.works)
                if (widget.sessions.contains(work.origin.session)) work,
            ];
      _tell(works);
      final live = widget.liveWork;
      if (widget.hidden || works.isEmpty) {
        // The chat's own approval or question owns the space: the chip
        // steps aside too.
        if (live != null) {
          final busy = widget.hidden;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) live.publishBandBusy(busy);
          });
        }
        if (live != null && works.isEmpty) {
          _workIds = const [];
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) live.publishThreads(ChatThreadsCount.none);
          });
        }
        return const SizedBox.shrink();
      }
      var band = _band(context, works);
      if (live != null) {
        // A permission takes the place of the one pill: the chat's chip
        // steps aside for it.
        final busy = band != null && band is! WorkPill;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) live.publishBandBusy(busy);
        });
        // The chat's chip leaves first (it hears bandBusy after this frame):
        // the strip comes a frame later, never beside it.
        if (busy && !live.bandBusy && live.state.shown) {
          return const SizedBox.shrink();
        }
        // The strip leaves last: until the chat's pill hears it is free
        // (after this frame) the strip stays, so there is never a frame
        // with neither.
        if (busy) {
          _heldStrip = band;
        } else if (live.bandBusy && _heldStrip != null) {
          band = _heldStrip;
        } else {
          _heldStrip = null;
        }
      }
      if (band == null) return const SizedBox.shrink();
      return Padding(
        key: const ValueKey('work-chat-band'),
        padding: workPillMargin,
        child: band,
      );
    },
  );

  /// What waits for the owner wins the place of the pill: a permission.
  /// Otherwise the one pill:
  /// the active agents; null with none.
  Widget? _band(BuildContext context, List<Work> works) {
    // The threads' count and ids, told to the chat's chip before anything
    // else wins the place (it counts them and opens their sheet). With the
    // controllers «Agentes» holds open (peek: the band never opens one, so
    // no agent stream starts for it), the same count as the sheet.
    final state = workPillState(
      _feed,
      works,
      t: WorkTexts.of(context),
      hidden: WorkAgentsHidden.of(widget.connection.id),
      controllers: {
        for (final w in works) w.id: ?WorkThreadLeases.peek(_feed, w.id),
      },
    );
    _workIds = [
      for (final w in works)
        if (w.state != WorkState.proposed) w.id,
    ];
    final live = widget.liveWork;
    if (live != null) {
      final count = ChatThreadsCount(
        active: state.active,
        total: state.total,
        working: state.working,
        // Less those removed from «Terminados» (workAgentCount).
        ended: state.ended,
        agents: {
          for (final w in works)
            if (w.state.live)
              for (final agent in w.agents) agent.agent,
        }.toList(),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) live.publishThreads(count);
      });
    }
    final ids = {for (final w in works) w.id};
    final needs = [
      for (final need in _feed.needs.needs)
        if (ids.contains(need.work)) need,
    ];
    final approvals = [
      for (final need in needs)
        if (need.kind == WorkNeedKind.approval &&
            need.approval != null &&
            need.session != null)
          need,
    ];
    if (approvals.isNotEmpty) {
      return _permissionPill(context, approvals.first, approvals.length);
    }
    // In Hermes' chat the one work pill counts these threads (owner's
    // v30): this band draws no pill there. With only ended threads the
    // pill stays, to reopen them.
    if (live != null || (state.active == 0 && state.ended == 0)) return null;
    return WorkPill(
      connection: widget.connection,
      feed: _feed,
      hub: widget.hub,
      live: widget.liveWork,
      workIds: [for (final w in works) w.id],
    );
  }

  /// «Claude pide permiso · README.md» with ✕ and ✓, a small pill; a tap
  /// opens, in its place, what it asks whole (the card with its diff).
  Widget _permissionPill(BuildContext context, WorkNeed need, int count) {
    final s = Strings.of(context);
    final request = need.approval!;
    final work = _feed.work(need.work);
    final agent = work?.agentForSession(need.session);
    final name = agent == null
        ? _feed.agentLabel(need.agent)
        : WorkTexts.of(context).agentName(agent, _feed.agentLabel);
    return SizedBox(
      key: _askBounds,
      width: double.infinity,
      child: WorkPermissionPill(
        key: ValueKey('work-permission-${need.id}'),
        faceKey: _askFace,
        request: request,
        asker: agentPermissionAsker(s, request, name),
        agent: agent?.agent ?? need.agent,
        mark: agent?.mark ?? _feed.agentOf(need.agent)?.mark ?? '',
        count: count,
        answering: _answering.contains(need.id),
        readOnly: widget.connection.readOnly,
        onAnswer: (choice) => unawaited(_answer(need, choice)),
        onOpen: () => unawaited(_showPermission(need)),
      ),
    );
  }

  Future<void> _answer(WorkNeed need, AgentApprovalChoice choice) async {
    final session = need.session;
    final request = need.approval;
    if (session == null || request == null || !_answering.add(need.id)) {
      return;
    }
    setState(() {});
    try {
      await _feed.run(
        (client) => client.respondApproval(session, request.requestId, choice),
      );
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      _answering.remove(need.id);
      if (mounted) setState(() {});
    }
  }

  /// The whole card (command, files and their diffs), opened from the
  /// pill into its place.
  Future<void> _showPermission(WorkNeed need) => showWorkPillSheet<void>(
    context,
    anchorKey: _askFace,
    boundsKey: _askBounds,
    sheetKey: const ValueKey('work-permission-sheet'),
    // The chat's sheets' frame and grip (v30), as «Agentes».
    child: ListenableBuilder(
      listenable: _feed,
      builder: (sheet, _) {
        final open = _feed.needs.needs
            .where((n) => n.id == need.id)
            .firstOrNull;
        final request = open?.approval;
        if (open == null || request == null) {
          // Answered (here or elsewhere): nothing left to show.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (sheet.mounted) Navigator.of(sheet).maybePop();
          });
          return const SizedBox.shrink();
        }
        final work = _feed.work(open.work);
        final agent = work?.agentForSession(open.session);
        final name = agent == null
            ? _feed.agentLabel(open.agent)
            : WorkTexts.of(sheet).agentName(agent, _feed.agentLabel);
        return WorkPermissionSheetBody(
          card: AgentPermissionCard(
            key: ValueKey('work-permission-card-${open.id}'),
            margin: EdgeInsets.zero,
            request: request,
            agentName: name,
            cardsFull: _feed.supports(WorkFeature.cardsFull),
            cardsDiff: _feed.supports(WorkFeature.cardsDiff),
            answering: _answering.contains(open.id),
            onAnswer: widget.connection.readOnly
                ? null
                : (choice) => unawaited(_answer(open, choice)),
          ),
        );
      },
    ),
  );
}

/// A chat's own «Cambios»: [changes] with the pull requests and issues of
/// [folder] where the server offers them.
class WorkChatCambios extends StatefulWidget {
  const WorkChatCambios({
    required this.connection,
    required this.folder,
    required this.changes,
    this.hub,
    super.key,
  });

  final SavedConnection connection;
  final String folder;
  final Widget changes;
  final ConsoleAgentsHub? hub;

  @override
  State<WorkChatCambios> createState() => _WorkChatCambiosState();
}

class _WorkChatCambiosState extends State<WorkChatCambios> {
  late final WorkFeed _feed;

  @override
  void initState() {
    super.initState();
    _feed = WorkFeed.acquire(widget.connection, hub: widget.hub);
  }

  @override
  void dispose() {
    _feed.release();
    super.dispose();
  }

  // v31: the chat's one «Cambios»: its repository (with its pull requests
  // and issues) and the copies of the threads made in its folder.
  @override
  Widget build(BuildContext context) => WorkChangesPanel(
    connection: widget.connection,
    feed: _feed,
    chatFolder: widget.folder,
    // The chat's own Git client (the one of its panel), shared.
    copy: workGitCopies(
      widget.connection,
      gateway: switch (widget.changes) {
        GitHubScreen(:final gateway) => gateway,
        _ => null,
      },
    ),
    chatChanges: WorkCambios(
      connection: widget.connection,
      feed: _feed,
      folder: widget.folder,
      hub: widget.hub,
      changes: widget.changes,
    ),
  );
}
