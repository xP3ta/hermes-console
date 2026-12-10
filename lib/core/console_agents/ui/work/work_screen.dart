// One Hilo (mock f2, f14, f17–f19): header, the agents'
// turns, the cards that wait for the owner and one box to write in. Wide
// windows (an open Fold, a tablet) show the changes or the use beside it;
// narrow ones open them over it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/content.dart' show HermesInlineNotice;
import '../../../design/ambient_backdrop.dart' show HermesReadingZone;
import '../../../design/hicons.dart';
import '../../../design/tokens.dart'
    show HermesChrome, HermesRadius, HermesSpace, HermesStatusTone, HermesType;
import '../../../models/connection.dart';
import '../../../services/notifications/notification_service.dart'
    show NotificationService;
import '../../../theme/app_theme.dart';
import '../../../utils/responsive.dart';
import '../../../widgets/chat/console_capsule.dart'
    show ConsoleLoneScrollToEnd, ConsoleScrollToEndScope, ScrollAwayFromEnd;
import '../../../widgets/console_loader.dart';
import '../../../widgets/floating_chat_header.dart'
    show FloatingChatHeader, FloatingHeaderButton;
import '../../../widgets/island.dart'
    show
        ChatIsland,
        IslandAction,
        IslandEvent,
        IslandEventTile,
        IslandShell,
        IslandStatus,
        IslandTone;
import '../../agent_timeline.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_models.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agent_permission_card.dart';
import '../agent_timeline_views.dart';
import '../agents_texts.dart';
import 'work_actions.dart';
import 'work_composer.dart';
import 'work_helpers_view.dart';
import 'work_hosts_screen.dart';
import 'work_list_view.dart' show WorkOfflineBanner;
import 'work_measure.dart';
import 'work_model_session.dart';
import 'work_navigation.dart';
import 'work_open_parent.dart';
import 'work_panes.dart';
import 'work_permission_pill.dart';
import 'work_pill.dart';
import 'work_plan_card.dart' show WorkSummaryCard;
import 'work_scope.dart';
import 'work_test_tally.dart';
import 'work_texts.dart';
import 'work_thread_menu.dart' show showWorkThreadMenu;
import 'work_thread_controller.dart';
import 'work_timeline.dart';
import 'work_widgets.dart';

class WorkScreen extends StatefulWidget {
  const WorkScreen({
    required this.connection,
    required this.workId,
    this.hub,
    this.initialPane,
    this.reading = false,
    this.openSession,
    super.key,
  });

  final SavedConnection connection;
  final String workId;
  final ConsoleAgentsHub? hub;

  /// Reopened from the history: read-only until «Seguir aquí».
  final bool reading;

  /// Reopened on this agent's (or helper's) chat, over the thread.
  final String? openSession;

  /// Opened on this pane (e.g. «Ver y guardar» → changes).
  final WorkPane? initialPane;

  /// From this width (the app's expanded window: an open Fold on its side,
  /// a tablet) the pane sits beside the thread.
  static const double wideAt = Responsive.expandedBreakpoint;

  @override
  State<WorkScreen> createState() => _WorkScreenState();
}

class _WorkScreenState extends State<WorkScreen> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.connection,
    hub: widget.hub,
  );
  late final WorkThreadController _c = WorkThreadController(
    feed: _feed,
    workId: widget.workId,
  );
  late final ValueNotifier<bool> _reading = ValueNotifier(widget.reading);
  late final WorkScope _scope = WorkScope(
    connection: widget.connection,
    controller: _c,
    hub: widget.hub,
    reading: _reading,
    openPane: _openPane,
    openAgent: _openAgent,
  );

  /// The way to the end (↓) of the thread's turns: their list's controller.
  final WorkScrub _scrub = WorkScrub();
  bool _wide = false;
  late WorkPane? _side = widget.initialPane;
  bool _openedInitial = false;
  bool _openedSession = false;

  /// The route of this view and those around it: in a pane the view has its
  /// own navigator, and a screen pushed over the whole window covers it too.
  final List<ModalRoute<dynamic>> _routes = [];

  /// While this thread is on screen its needs are not announced.
  bool _shows(String connection, String work) =>
      connection == widget.connection.id &&
      work == widget.workId &&
      _routes.every((route) => route.isCurrent);

  @override
  void initState() {
    super.initState();
    NotificationService.addThreadView(this, _shows);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routes.clear();
    var route = ModalRoute.of(context);
    while (route != null) {
      _routes.add(route);
      final navigator = route.navigator;
      route = navigator == null ? null : ModalRoute.of(navigator.context);
    }
  }

  @override
  void dispose() {
    NotificationService.removeThreadView(this);
    _c.dispose();
    _reading.dispose();
    _scrub.dispose();
    _feed.release();
    super.dispose();
  }

  void _openPane(BuildContext context, WorkPane pane) {
    // Asked from this screen itself (its ⋯ included), not from an agent's
    // chat pushed over it.
    final own =
        identical(context, this.context) ||
        context.findAncestorStateOfType<_WorkScreenState>() == this;
    if (_wide && own) {
      // The side panel has its own ✕ and, for the tabbed panes, its own
      // tabs: asking for a pane shows it, never closes it.
      setState(() => _side = pane);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WorkPaneScreen(scope: _scope, pane: pane),
      ),
    );
  }

  void _openAgent(BuildContext context, String session) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WorkAgentScreen(scope: _scope, session: session),
      ),
    );
  }

  /// A pane opened from the thread itself: beside it when there is room.
  void _pane(WorkPane pane) => _openPane(context, pane);

  Future<void> _openBot(Work work, {String? prompt}) async {
    final profile = work.createdBy.profile;
    if (profile == null) return;
    await openWorkBotChat(
      context,
      widget.connection,
      profile: profile,
      session: work.createdBy.session,
      prompt: prompt,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _wide = constraints.maxWidth >= WorkScreen.wideAt;
      return ListenableBuilder(
        listenable: Listenable.merge([_c, _feed, _reading]),
        builder: (context, _) {
          final work = _c.work;
          if (work != null && !_openedSession && widget.openSession != null) {
            _openedSession = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _openAgent(this.context, widget.openSession!);
            });
          }
          if (work != null && !_openedInitial && widget.initialPane != null) {
            _openedInitial = true;
            if (!_wide) {
              _side = null;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _openPane(this.context, widget.initialPane!);
              });
            }
          }
          return HermesReadingZone(
            child: Scaffold(
              body: work == null
                  ? WorkChatBody(
                      header: _header(null),
                      body: (_) => _missing(context),
                    )
                  : _wide && _side != null
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _threadKeyed(context, work)),
                        // v30: the pane beside the thread is a panel of
                        // the chat's (its chrome, its line, its corner),
                        // not a rule.
                        SizedBox(
                          width: Responsive.activitySidePanelWidth,
                          child: SafeArea(
                            left: false,
                            child: _sidePanel(
                              context,
                              WorkPaneBody(
                                key: ValueKey(
                                  'work-side-${workTabbedPanes.contains(_side) ? 'tabs' : _side!.name}',
                                ),
                                scope: _scope,
                                pane: _side!,
                                onClose: () => setState(() => _side = null),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : _threadKeyed(context, work),
            ),
          );
        },
      );
    },
  );

  /// The pane beside the thread on a wide window: a panel of the chat
  /// (its chrome, its line, the pane's corner), apart from the edges.
  Widget _sidePanel(BuildContext context, Widget child) {
    final chrome = HermesChrome.of(Theme.of(context).hermes);
    return Container(
      key: const ValueKey('work-side-panel'),
      margin: const EdgeInsets.all(HermesSpace.x2),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: chrome.opaque,
        borderRadius: BorderRadius.circular(HermesRadius.pane),
        border: Border.all(color: chrome.line),
      ),
      child: child,
    );
  }

  /// The header says the thread's name (no faces of who worked since the
  /// owner's 30 nov). The changes and the rest are in ⋯ and the pill above
  /// the box. It floats with the glass of the chat of Hermes (v30).
  Widget _header(Work? work) {
    final title = work == null
        ? ''
        : work.title.isEmpty
        ? work.projectName
        : work.title;
    final navigator = Navigator.of(context);
    return FloatingChatHeader(
      key: const ValueKey('work-header'),
      glass: true,
      // barra-1463 tramo 12 (the owner): the chat's header of tramo 11, a plain
      // title between two capsules; no pill. The island only says events.
      title: title,
      faces: const SizedBox.shrink(),
      // Nothing loaded yet (or gone): no empty island.
      pill: work == null
          ? const SizedBox.shrink()
          : ChatIsland(
              key: const ValueKey('work-title'),
              name: title,
              status: work.state.live
                  ? IslandStatus.working
                  : IslandStatus.idle,
              restHidden: true,
            ),
      leading: navigator.canPop()
          ? FloatingHeaderButton(
              key: const ValueKey('work-back'),
              icon: HIcons.arrow_back_rounded,
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => navigator.maybePop(),
            )
          : null,
      trailing: work == null
          ? null
          : WorkMoreButton(
              work: work,
              onPressed: (anchor) => showWorkThreadMenu(
                anchor,
                _scope,
                work,
                onArchived: () {
                  if (mounted) unawaited(Navigator.of(context).maybePop());
                },
              ),
            ),
    );
  }

  Widget _missing(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final error = _c.error ?? _feed.error;
    final String? text = _c.gone
        ? s.hilNotFound
        : _feed.state == WorkFeedState.hidden
        ? s.hilLoadFailed
        : error != null
        ? AgentsTexts.of(context).error(error)
        : _feed.state == WorkFeedState.offline
        ? s.hilOffline
        : null;
    if (text == null) return const Center(child: ConsoleLoader.large());
    return Center(
      key: const ValueKey('work-missing'),
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
            if (!_c.gone) ...[
              const SizedBox(height: HermesSpace.x3),
              OutlinedButton(
                onPressed: () async {
                  if (_feed.state != WorkFeedState.ready) {
                    await _feed.refresh();
                  }
                  await _c.load();
                },
                child: Text(s.commonRetry),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The thread keeps its state (the box's draft and what waits in it)
  /// when the side panel opens or closes beside it.
  final GlobalKey _threadKey = GlobalKey();

  Widget _threadKeyed(BuildContext context, Work work) =>
      KeyedSubtree(key: _threadKey, child: _thread(context, work));

  Widget _thread(BuildContext context, Work work) {
    final proposed = work.state == WorkState.proposed;
    final alerts = [
      if (_feed.state == WorkFeedState.offline)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
          child: WorkOfflineBanner(feed: _feed),
        ),
      if (!proposed) ..._alerts(context, work),
    ];
    return WorkChatBody(
      header: _header(work),
      // The notices float under the header, islands like the chat's; the
      // turns run under both, and under the foot.
      notices: alerts,
      scrub: proposed ? null : _scrub,
      body: (padding) => _turns(context, work, proposed, padding),
      foot: [
        if (!proposed) ...[
          // One pill above the input: a permission, else the agents.
          WorkApprovals(
            scope: _scope,
            orElse: Padding(
              padding: workPillMargin,
              child: WorkPill(
                key: const ValueKey('work-thread-pill'),
                reading: _reading.value,
                connection: widget.connection,
                feed: _feed,
                hub: widget.hub,
                workIds: [work.id],
                controllers: {work.id: _c},
              ),
            ),
          ),
          if (widget.connection.readOnly)
            const WorkReadOnlyBar()
          else if (_reading.value)
            WorkReadOnlyBar(onContinue: () => _reading.value = false)
          else
            WorkComposer(
              work: work,
              feed: _feed,
              onSend: _c.send,
              onBot: (bot, text) => _openBot(work, prompt: text),
              // ■ in the box while it works (mock 01): the thread's own
              // stop, with its usual confirmation.
              onStop: () => unawaited(stopWork(context, _feed, work)),
            ),
        ],
      ],
    );
  }

  Widget _turns(
    BuildContext context,
    Work work,
    bool proposed,
    EdgeInsets padding,
  ) {
    return proposed
        ? _starting(context, work)
        : _c.historyLoading
        ? const Center(child: ConsoleLoader.medium())
        : WorkTimeline(
            scope: _scope,
            padding: padding,
            scrub: _scrub,
            trailing: [
              if (work.state == WorkState.done)
                Padding(
                  padding: const EdgeInsets.only(top: HermesSpace.x3),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          WorkSummaryCard(
                            work: work,
                            nameOf: _feed.agentLabel,
                            onSee: () => _pane(WorkPane.changes),
                          ),
                          WorkFinishedExtras(
                            work: work,
                            tests: _tally(work),
                            onAskSummary: _askSummary(work),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else if (_ended(work) && _askSummary(work) != null)
                WorkFinishedExtras(work: work, onAskSummary: _askSummary(work)),
            ],
          );
  }

  /// A proposed thread is never asked about (owner, 29 nov): the feed starts
  /// it, and here it only says so; a start that failed says why, with one
  /// «Reintentar». Read-only never starts it: it says so, without a loader
  /// that would turn for ever.
  Widget _starting(BuildContext context, Work work) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    // Reopened from the history: a proposed thread is not started either.
    final readOnly = _scope.readOnly;
    final error = _feed.startError(work.id);
    if (error == null && !readOnly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _feed.startProposed(work.id);
      });
    }
    return Center(
      key: const ValueKey('work-starting'),
      child: Padding(
        padding: const EdgeInsets.all(HermesSpace.x4),
        child: readOnly
            ? Text(
                s.hilPilNotStartedReadOnly,
                key: const ValueKey('work-starting-read-only'),
                textAlign: TextAlign.center,
                style: HermesType.support.copyWith(color: colors.textSecondary),
              )
            : error == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ConsoleLoader.medium(),
                  const SizedBox(height: HermesSpace.x3),
                  Text(
                    s.hilNowProposed,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              )
            : HermesInlineNotice(
                icon: HIcons.error_outline_rounded,
                tone: HermesStatusTone.error,
                message: AgentsTexts.of(context).error(error),
                actionLabel: s.commonRetry,
                onAction: () {
                  // Sent once (the feed ignores a second tap while it
                  // starts); the loader shows at once.
                  _feed.startProposed(work.id, retry: true);
                  setState(() {});
                },
              ),
      ),
    );
  }

  static bool _ended(Work work) =>
      work.state == WorkState.failed || work.state == WorkState.stopped;

  /// «3 de 3 pruebas»: the server's count of the thread (`Work.tests`) or of
  /// its steps; on a server that does not count, a test run this screen saw.
  /// Kept for the bot's chat.
  WorkTestTally? _tally(Work work) {
    final tally = workTestTally(_c.threads.map((e) => e.value), work: work);
    if (tally != null) {
      WorkTestTallies.instance.put(widget.connection.id, work.id, tally);
      return tally;
    }
    return WorkTestTallies.instance.of(widget.connection.id, work.id);
  }

  /// «Pedir resumen» (§10.12): an ordinary message to the chat of the bot
  /// that leads the thread, for when it cannot wake up by itself.
  VoidCallback? _askSummary(Work work) {
    if (!work.createdBy.isBot ||
        work.createdBy.profile == null ||
        _scope.readOnly) {
      return null;
    }
    return () => _openBot(
      work,
      prompt: Strings.of(context).hilAskSummaryPrompt(work.title, work.id),
    );
  }

  /// A thread that failed before its main agent got the brief (66f676b:
  /// `work.create` leaves it `failed`): the banner says so.
  WorkAgent? _briefNotDelivered(Work work) {
    if (work.state != WorkState.failed || widget.connection.readOnly) {
      return null;
    }
    final coder = work.coder;
    final brief = work.brief?.trim() ?? '';
    final thread = _c.threadFor(coder?.session);
    if (coder == null || brief.isEmpty || thread == null || thread.loading) {
      return null;
    }
    final told = thread.items.any((item) => item is AgentUserItem);
    return told ? null : coder;
  }

  bool _retrying = false;

  /// «Reintentar» of a failed thread: `work.retry` (§10.23), which sends the
  /// brief again by its own path (external content still marked as such,
  /// each coder's part, the brief's attachments). Never the brief as a
  /// message of the owner: without `work_retry` there is no «Reintentar».
  bool get _canRetry =>
      !_scope.readOnly && _feed.supports(WorkFeature.workRetry);

  Future<void> _retryWork(Work work) async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await _feed.run((client) => client.retryWork(work.id));
      await _c.load();
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  /// What stops the thread and is not a permission card.
  List<Widget> _alerts(BuildContext context, Work work) {
    final s = Strings.of(context);
    // A notice of the thread is an island of the chat's (v30, table B).
    Widget banner(
      String text,
      IslandTone tone, {
      IslandAction? action,
      required String id,
    }) {
      final island = IslandShell(
        contentKey: ValueKey('$id-island'),
        tone: tone,
        raised: true,
        child: IslandEventTile(
          event: IslandEvent(
            id: id,
            line: text,
            tone: tone,
            sticky: true,
            action: action,
          ),
        ),
      );
      return Padding(
        key: ValueKey(id),
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x3,
          HermesSpace.x1,
          HermesSpace.x3,
          0,
        ),
        // With nothing to do it is read as what it says, not as a button.
        child: action != null
            ? island
            : Semantics(
                key: ValueKey('$id-notice'),
                container: true,
                liveRegion: true,
                label: text,
                excludeSemantics: true,
                child: island,
              ),
      );
    }

    final attention = work.attention;
    if (attention == null) {
      if (work.state != WorkState.failed) return const [];
      // The main agent's history decides the text: listen to its sessions
      // here only, not on the whole screen.
      return [
        ValueListenableBuilder<int>(
          valueListenable: _c.live,
          builder: (context, _, _) {
            final undelivered = _briefNotDelivered(work);
            return banner(
              undelivered == null ? s.hilFailedBody : s.hilCBriefNotDelivered,
              IslandTone.error,
              id: 'work-failed',
              action: !_canRetry
                  ? null
                  : IslandAction(
                      key: const ValueKey('work-failed-retry'),
                      label: s.commonRetry,
                      closes: false,
                      onPressed: _retrying ? null : () => _retryWork(work),
                    ),
            );
          },
        ),
      ];
    }
    switch (attention.kind) {
      case WorkNeedKind.hostKey:
        return [
          banner(
            s.hilHostKeyBody,
            IslandTone.warning,
            id: 'work-host-key',
            action: IslandAction(
              label: s.hilReview,
              closes: false,
              onPressed: () =>
                  openWorkHosts(context, widget.connection, hub: widget.hub),
            ),
          ),
        ];
      case WorkNeedKind.limit:
        return [banner(s.hilStatusLimit, IslandTone.warning, id: 'work-limit')];
      case WorkNeedKind.signedOut:
        // The session's own notice already shows the command.
        final said = _c.threads.any(
          (t) => t.value.items.any(
            (i) => i is AgentNoticeItem && i.kind == AgentNoticeKind.signedOut,
          ),
        );
        if (said) return const [];
        final need = _feed.needs.needs
            .where((n) => n.work == work.id && n.kind == WorkNeedKind.signedOut)
            .firstOrNull;
        final agent =
            need?.agent ??
            work.agentForSession(attention.session)?.agent ??
            work.coder?.agent ??
            '';
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
            child: AgentSignedOutCard(
              login: need?.login ?? '',
              onCheck: () async {
                final client = _feed.client;
                if (client == null) return;
                final text = await agentSignInState(context, client, agent);
                if (!context.mounted) return;
                showWorkNotice(context, text);
                await _c.load();
              },
            ),
          ),
        ];
      case WorkNeedKind.approval ||
          WorkNeedKind.proposal ||
          WorkNeedKind.unknown:
        return const [];
    }
  }
}

/// The open permissions of the thread's agents (or of one) as one small
/// pill above the input (mock v8-2): who asks and what about, ✕ ✓; a tap
/// opens every open card, whole, in its place. With none, [orElse].
class WorkApprovals extends StatefulWidget {
  const WorkApprovals({required this.scope, this.only, this.orElse, super.key});

  final WorkScope scope;
  final String? only;

  /// What sits there when nothing waits for the owner (the agents' pill).
  final Widget? orElse;

  @override
  State<WorkApprovals> createState() => _WorkApprovalsState();
}

class _WorkApprovalsState extends State<WorkApprovals> {
  final GlobalKey _face = GlobalKey(debugLabel: 'work-approvals-face');
  final GlobalKey _bounds = GlobalKey(debugLabel: 'work-approvals-band');

  WorkScope get _scope => widget.scope;

  List<({String session, AgentApprovalRequest request})> _open() => [
    for (final entry in _scope.controller.approvals)
      if ((widget.only == null || entry.session == widget.only) &&
          _scope.controller.threadFor(entry.session) != null)
        entry,
  ];

  Future<void> _answer(
    BuildContext context,
    String session,
    AgentApprovalRequest request,
    AgentApprovalChoice choice,
  ) async {
    final thread = _scope.controller.threadFor(session);
    if (thread == null) return;
    await thread.respond(request.requestId, choice);
    final error = thread.lastError;
    if (error != null && context.mounted) {
      thread.clearError();
      showWorkError(context, error);
    }
  }

  /// Every open card, whole, in the pill's place.
  Future<void> _show() => showWorkPillSheet<void>(
    context,
    anchorKey: _face,
    boundsKey: _bounds,
    sheetKey: const ValueKey('work-permission-sheet'),
    // The frame of the chat's sheets and its grip, as the chat band's.
    child: ValueListenableBuilder<int>(
      valueListenable: _scope.controller.live,
      builder: (sheet, _, _) {
        final open = _open();
        if (open.isEmpty) {
          // Answered (here or elsewhere): nothing left to show.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (sheet.mounted) Navigator.of(sheet).maybePop();
          });
          return const SizedBox.shrink();
        }
        return WorkPermissionSheetBody(
          card: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, entry) in open.indexed)
                if (_scope.controller.threadFor(entry.session)
                    case final thread?)
                  AgentPermissionCard(
                    // Request ids are only unique within a session (ACP
                    // counts from 1): two agents' cards never share a key.
                    key: ValueKey(
                      'agent-approval-${entry.session}-'
                      '${entry.request.requestId}',
                    ),
                    margin: EdgeInsets.only(top: i == 0 ? 0 : HermesSpace.x2),
                    request: entry.request,
                    agentName: _scope.feed.agentLabel(thread.session.agent),
                    helperOf: _helperParentName(_scope, thread.session.id),
                    cardsFull: _scope.feed.supports(WorkFeature.cardsFull),
                    cardsDiff: _scope.feed.supports(WorkFeature.cardsDiff),
                    answering: thread.isAnswering(entry.request.requestId),
                    onAnswer: _scope.readOnly
                        ? null
                        : (choice) => _answer(
                            sheet,
                            entry.session,
                            entry.request,
                            choice,
                          ),
                  ),
            ],
          ),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: _scope.controller.live,
    builder: (context, _, _) {
      final open = _open();
      if (open.isEmpty) return widget.orElse ?? const SizedBox.shrink();
      final first = open.first;
      final thread = _scope.controller.threadFor(first.session)!;
      final agent = _scope.work?.agentForSession(first.session);
      final agentId = agent?.agent ?? thread.session.agent;
      final name = _scope.feed.agentLabel(thread.session.agent);
      return Padding(
        padding: workPillMargin,
        child: SizedBox(
          key: _bounds,
          width: double.infinity,
          child: WorkPermissionPill(
            key: ValueKey(
              'work-permission-${first.session}-${first.request.requestId}',
            ),
            faceKey: _face,
            request: first.request,
            asker: agentPermissionAsker(
              Strings.of(context),
              first.request,
              name,
              helperOf: _helperParentName(_scope, thread.session.id),
            ),
            agent: agentId,
            mark: agent?.mark ?? _scope.feed.agentOf(agentId)?.mark ?? '',
            count: open.length,
            answering: thread.isAnswering(first.request.requestId),
            readOnly: _scope.readOnly,
            onAnswer: (choice) => unawaited(
              _answer(context, first.session, first.request, choice),
            ),
            onOpen: () => unawaited(_show()),
          ),
        ),
      );
    },
  );
}

class WorkReadOnlyBar extends StatelessWidget {
  const WorkReadOnlyBar({this.onContinue, super.key});

  /// Reopened from the history: «Seguir aquí» gives the box back.
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final muted = HermesType.support.copyWith(
      color: Theme.of(context).hermes.textSecondary,
    );
    final keep = onContinue;
    return SafeArea(
      top: false,
      child: Padding(
        key: const ValueKey('work-read-only'),
        padding: const EdgeInsets.all(HermesSpace.x4),
        child: keep == null
            ? Text(s.readOnlyNotice, textAlign: TextAlign.center, style: muted)
            : Row(
                children: [
                  Expanded(
                    child: Text(
                      s.hilReadingPast,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ),
                  const SizedBox(width: HermesSpace.x2),
                  FilledButton.tonal(
                    key: const ValueKey('work-keep-here'),
                    onPressed: keep,
                    child: Text(s.hilKeepHere),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The conversation of one agent of a thread (mock f15), drawn as the
/// normal chat is (owner, 28 nov, point 11): the chat's own header (round
/// back button, the agent's mark on its name pill, the state on the
/// island), its turns with the chat's live turn, its helpers as one-line
/// pills hanging from the turn, and the chat's own box, which writes only
/// to it (and only when it takes messages). Its stop is the box's, as in
/// the chat.
class WorkAgentScreen extends StatefulWidget {
  const WorkAgentScreen({
    required this.scope,
    required this.session,
    super.key,
  });

  final WorkScope scope;
  final String session;

  @override
  State<WorkAgentScreen> createState() => _WorkAgentScreenState();
}

class _WorkAgentScreenState extends State<WorkAgentScreen> {
  /// The way to the end (↓) of the agent's turns: their list's controller.
  final WorkScrub _scrub = WorkScrub();

  WorkScope get scope => widget.scope;
  String get session => widget.session;

  /// This chat's route, kept for a helper's «Open parent» (L5).
  Route<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    final workId = scope.controller.workId;
    if (_route case final old?) WorkAgentRoutes.remove(workId, session, old);
    WorkAgentRoutes.add(workId, session, _route = route);
  }

  @override
  void dispose() {
    if (_route case final route?) {
      WorkAgentRoutes.remove(scope.controller.workId, session, route);
    }
    _scrub.dispose();
    super.dispose();
  }

  /// Stops the agent: with its helpers at work, the agent and all it asked
  /// for (asked first); else its turn.
  Future<void> _stop(BuildContext context) async {
    final work = scope.work;
    final live = work == null
        ? 0
        : workLiveHelpers(
            workHelperTree(
              workHelperRows(work, scope.controller.liveSubagents),
              session,
            ),
          );
    if (live > 0 && scope.feed.supports(WorkFeature.helpers)) {
      await stopWorkBranch(context, scope, session);
      return;
    }
    final thread = scope.controller.threadFor(session);
    if (thread == null) return;
    await thread.stop();
    final error = thread.lastError;
    if (error != null && context.mounted) {
      thread.clearError();
      showWorkError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        scope.controller,
        scope.feed,
        ?scope.reading,
      ]),
      builder: (context, _) {
        final work = scope.work;
        final agent = work?.agentForSession(session);
        final t = WorkTexts.of(context);
        final name = t.agentName(agent, scope.feed.agentLabel);
        final thread = scope.controller.threadFor(session);
        final waiting = thread?.openApprovals.isNotEmpty ?? false;
        final running = (thread?.running ?? false) || (agent?.running ?? false);
        final navigator = Navigator.of(context);
        final header = FloatingChatHeader(
          key: const ValueKey('work-agent-header'),
          glass: true,
          // barra-1463 tramo 12 (the owner): the chat's header of tramo 11: the
          // agent's name as a plain title between two capsules; no pill and
          // no loose logo (the agent is said by the composer's placeholder
          // and the rows). Its «Modelo y sesión» stays in the ⋯.
          title: name,
          titleSemanticsLabel: [
            name,
            if (agent != null) t.role(agent.role),
            ?work?.title,
          ].join(', '),
          // The owner (tramo 12, correction): the agent's logo stays, in one line
          // with its name; only the pill goes.
          titleLogo: AgentMark(
            agent: agent?.agent ?? '',
            mark: agent?.mark ?? '',
            label: name,
            size: FloatingChatHeader.titleLogoSize,
          ),
          faces: const SizedBox.shrink(),
          pill: ChatIsland(
            restHidden: true,
            name: name,
            // «Modelo y sesión», as a long press on the chat's island; the
            // thread's ⋯ opens it too.
            onLongPress: work == null
                ? null
                : () =>
                      unawaited(showWorkModelSession(context, scope, session)),
            status: waiting
                ? IslandStatus.needsYou
                : running
                ? IslandStatus.working
                : IslandStatus.idle,
            semanticsName: [
              name,
              if (agent != null) t.role(agent.role),
              ?work?.title,
            ].join(', '),
          ),
          leading: navigator.canPop()
              ? FloatingHeaderButton(
                  key: const ValueKey('work-agent-back'),
                  icon: HIcons.arrow_back_rounded,
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => navigator.maybePop(),
                )
              : null,
          trailing: work == null
              ? null
              : WorkMoreButton(
                  buttonKey: const ValueKey('work-agent-thread'),
                  work: work,
                  // The ⋯ of this agent's chat (audit C9): its panels,
                  // history and «Modelo y sesión», not the thread's
                  // actions.
                  onPressed: (anchor) =>
                      showWorkThreadMenu(anchor, scope, work, session: session),
                ),
        );
        if (work == null) {
          return HermesReadingZone(
            child: Scaffold(
              body: WorkChatBody(
                header: header,
                body: (_) => const Center(child: ConsoleLoader.large()),
              ),
            ),
          );
        }
        return HermesReadingZone(
          child: Scaffold(
            body: WorkChatBody(
              header: header,
              scrub: _scrub,
              body: (padding) => WorkTimeline(
                scope: scope,
                only: session,
                padding: padding,
                scrub: _scrub,
                // A helper's chat leads back to its parent's (L5, T3).
                leading: [
                  if (workParentAgent(work, agent) case final parent?)
                    WorkOpenParent(scope: scope, parent: parent),
                ],
              ),
              foot: [
                // Only its permissions above the box: its helpers hang from
                // its turns in the transcript (WorkHelperTree), so no pill
                // lists or counts them a second time (14053).
                WorkApprovals(scope: scope, only: session),
                if (scope.connection.readOnly)
                  const WorkReadOnlyBar()
                else if (scope.readOnly)
                  WorkReadOnlyBar(
                    onContinue: () => scope.reading?.value = false,
                  )
                // A helper that takes no messages is read here; the box
                // would write to nobody.
                else if (agent != null && !workHelperWritable(work, agent))
                  const SafeArea(
                    top: false,
                    child: SizedBox(height: HermesSpace.x2),
                  )
                else
                  WorkComposer(
                    work: work,
                    feed: scope.feed,
                    fixedTarget: session,
                    onSend: scope.controller.send,
                    onBot: (_, _) async {},
                    onStop: () => unawaited(_stop(context)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The ⋯ of a thread's chat (and of an agent's in it), with the chat's
/// accent dot while the thread has changes (v30).
class WorkMoreButton extends StatelessWidget {
  const WorkMoreButton({
    required this.work,
    required this.onPressed,
    this.buttonKey = const ValueKey('work-more'),
    super.key,
  });

  final Work work;
  final void Function(BuildContext anchor) onPressed;
  final Key buttonKey;

  @override
  Widget build(BuildContext context) {
    final files = work.changes?.files ?? 0;
    final changed = files > 0;
    // One node for the reader: «Más, 3 cambios», the button's own action.
    return MergeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Builder(
            builder: (anchor) => FloatingHeaderButton(
              key: buttonKey,
              icon: HIcons.more_horiz_rounded,
              tooltip: Strings.of(context).hilMore,
              onPressed: () => onPressed(anchor),
            ),
          ),
          if (changed)
            PositionedDirectional(
              top: HermesSpace.x2,
              end: HermesSpace.x2,
              child: IgnorePointer(
                // The dot is said too: how many files changed (the chat's
                // git badge words).
                child: Semantics(
                  label: Strings.of(context).gitChanged(files),
                  child: WorkPillDot(
                    key: const ValueKey('work-more-dot'),
                    color: Theme.of(context).hermes.accent,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The body of every thread chat as the chat of Hermes draws its own
/// (v30, table B): the header floats over the turns with the composer's
/// glass and the notices float under it as islands; the foot (pill,
/// permission, box) floats in the foot's glass strip. The turns run under
/// all of them, from the top of the screen to its bottom, and keep their
/// room ([WorkMeasured]) so none is hidden. The sides keep clear of a
/// notch (landscape).
class WorkChatBody extends StatefulWidget {
  const WorkChatBody({
    required this.header,
    required this.body,
    this.foot = const [],
    this.notices = const [],
    this.scrub,
    super.key,
  });

  /// The chat's scrubber over the turns, fed by the [WorkTimeline] given
  /// the same link; null: none.
  final WorkScrub? scrub;

  /// A [FloatingChatHeader] with `glass: true`.
  final Widget header;

  /// The turns, given the padding that keeps the floating pieces' room.
  final Widget Function(EdgeInsets padding) body;

  /// Above the bottom edge, in the foot's glass.
  final List<Widget> foot;

  /// Under the header, over the turns.
  final List<Widget> notices;

  @override
  State<WorkChatBody> createState() => _WorkChatBodyState();
}

class _WorkChatBodyState extends State<WorkChatBody> {
  final ValueNotifier<double> _foot = ValueNotifier(0);
  final ValueNotifier<double> _notices = ValueNotifier(0);

  /// v34: the way to the end, beside the pill or alone over the box.
  final ValueNotifier<int> _capsules = ValueNotifier(0);
  ScrollAwayFromEnd? _away;

  @override
  void dispose() {
    _foot.dispose();
    _notices.dispose();
    _capsules.dispose();
    _away?.dispose();
    super.dispose();
  }

  /// [child] told of the way to the end of [WorkChatBody.scrub]'s list.
  Widget _toEnd(Widget child) {
    final scrub = widget.scrub;
    if (scrub == null) return child;
    if (_away?.controller != scrub.controller) {
      _away?.dispose();
      _away = ScrollAwayFromEnd(scrub.controller);
    }
    return ConsoleScrollToEndScope(
      away: _away!,
      onTap: scrub.toEnd,
      capsules: _capsules,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = FloatingChatHeader.insetFor(context);
    const base = WorkTimeline.defaultPadding;
    return SafeArea(
      top: false,
      bottom: false,
      child: Stack(
        children: [
          Positioned.fill(
            child: ListenableBuilder(
              listenable: Listenable.merge([_foot, _notices]),
              builder: (context, _) => widget.body(
                base.copyWith(
                  top: top + _notices.value + base.top,
                  bottom: (widget.foot.isEmpty ? 0 : _foot.value) + base.bottom,
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                widget.header,
                WorkMeasured(
                  onHeight: (h) => _notices.value = h,
                  child: Column(
                    key: const ValueKey('work-notices'),
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: widget.notices,
                  ),
                ),
              ],
            ),
          ),
          if (widget.foot.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: WorkMeasured(
                onHeight: (h) => _foot.value = h,
                // Carril M (barrido de cristal líquido): pie sólido sin
                // HermesGlassStrip; conserva la clave para los tests de layout.
                child: KeyedSubtree(
                  key: const ValueKey('work-foot-glass'),
                  child: _toEnd(
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: widget.foot,
                    ),
                  ),
                ),
              ),
            ),
          // v34 (T3 :366-395): with no pill, the way to the end alone,
          // over the box.
          ValueListenableBuilder<double>(
            valueListenable: _foot,
            builder: (context, foot, child) => Positioned(
              left: 0,
              right: 0,
              bottom: (widget.foot.isEmpty ? 0 : foot) + HermesSpace.x1,
              child: child!,
            ),
            child: _toEnd(const ConsoleLoneScrollToEnd()),
          ),
        ],
      ),
    );
  }
}

/// The name of the agent that asked for [session] when it is a helper
/// (§10.17), for its permission card; null for an agent of the team.
String? _helperParentName(WorkScope scope, String session) {
  final work = scope.work;
  final agent = work?.agentForSession(session);
  if (work == null || agent == null || !agent.isHelper) return null;
  final parent = work.agentForSession(agent.parent);
  if (parent == null) return null;
  return scope.feed.agentLabel(parent.agent);
}
