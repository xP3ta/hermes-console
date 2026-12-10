// What sits beside a thread, or over it on a narrow screen (mocks 08–09 of
// 29 nov): one screen with tabs «Cambios | Uso» under the
// faces of who worked on the thread; the terminal and the files apart.
// Terminal and files are the app's own, opened in the thread's
// folder. A folder on an SSH computer is reached through the server: its
// files with the plugin's `work.files`, its terminal with `work.shell` or
// `work.terminal` (`work_terminal_pane.dart`).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart' show HermesAction, HermesMenuButton;
import '../../../design/tokens.dart' show HermesChrome, HermesSpace, HermesType;
import '../../../services/herdr_agents.dart' show herdrShellQuote;
import '../../../theme/app_theme.dart';
import '../../../theme/work_band_tokens.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart' show HermesSegment;
import '../../../widgets/pill_morph.dart' show PillMorphSurface;
import '../../console_agents_work_models.dart';
import '../../../screens/git_cambios_parts.dart' show GitRemoteCopy;
import '../../../work_hermes/work_git_copy.dart'
    show WorkGitCambios, WorkGitCopy, workGitCopies;
import '../../console_agents_work_client.dart';
import '../../work_feed.dart' show WorkFeedState;
import '../../../work_hermes/work_files_pane.dart';
import '../../../work_hermes/work_ssh_files.dart';
import 'work_changes_panel.dart';
import 'work_chrome.dart' show WorkSegmented, WorkSubpage;
import 'work_scope.dart';
import 'work_terminal_pane.dart';
import 'work_usage_view.dart';

/// The lines offered under «Abrir terminal aquí».
const List<String> workQuickCommands = [
  'git status',
  'npm test',
  'git log --oneline -20',
];

/// `cd` into [folder], then [command]. Null for a folder that could not be
/// typed safely.
String? workTerminalLine(String folder, [String? command]) {
  if (folder.isEmpty || folder.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
    return null;
  }
  final cd = 'cd -- ${herdrShellQuote(folder)}';
  return command == null ? cd : '$cd && $command';
}

String _paneTitle(Strings s, WorkPane pane) => switch (pane) {
  WorkPane.changes => s.hilChanges,
  WorkPane.terminal => s.hilTerminalTab,
  WorkPane.files => s.hilFiles,
  WorkPane.usage => s.hilUsage,
  WorkPane.git => s.hilChanges,
};

/// The panes of the one screen with tabs (owner, 29 nov, mocks 08–09):
/// «Cambios | Uso», in this order («Vista previa» and «Equipo» left,
/// owner 30 nov). The terminal and the files keep their own screens (the ⋯ of
/// that screen opens them).
const List<WorkPane> workTabbedPanes = [WorkPane.changes, WorkPane.usage];

String _tabLabel(Strings s, WorkPane pane) => switch (pane) {
  WorkPane.changes => s.hilChanges,
  WorkPane.usage => s.hilTabUsage,
  _ => _paneTitle(s, pane),
};

/// A pane over the thread. One of [workTabbedPanes] opens the one screen
/// with tabs at its tab ([WorkPanesScreen]); the terminal and the files
/// keep the one header of the second-level screens ([WorkSubpage]).
class WorkPaneScreen extends StatelessWidget {
  const WorkPaneScreen({required this.scope, required this.pane, super.key});

  final WorkScope scope;
  final WorkPane pane;

  @override
  Widget build(BuildContext context) => workTabbedPanes.contains(pane)
      ? WorkPanesScreen(scope: scope, initial: pane)
      : WorkSubpage(
          title: _paneTitle(Strings.of(context), pane),
          body: WorkPaneContent(scope: scope, pane: pane),
        );
}

/// The thread's panes on one screen, in the frame of the chat's sheets
/// (radius, opaque fill and line of the pill's sheets): a grip, the
/// thread's name, ⋯ and close over one segmented control «Cambios | Uso»
/// and the open tab under it. Dragging the grip down closes it. A tab is
/// built the first time it is shown and keeps what it read while the
/// others are shown.
class WorkPanesScreen extends StatefulWidget {
  const WorkPanesScreen({
    required this.scope,
    this.initial = WorkPane.changes,
    super.key,
  });

  final WorkScope scope;
  final WorkPane initial;

  @override
  State<WorkPanesScreen> createState() => _WorkPanesScreenState();
}

class _WorkPanesScreenState extends State<WorkPanesScreen> {
  late WorkPane _tab = workTabbedPanes.contains(widget.initial)
      ? widget.initial
      : WorkPane.changes;
  late final Set<WorkPane> _opened = {_tab};

  void _select(WorkPane pane) => setState(() {
    _tab = pane;
    _opened.add(pane);
  });

  double _drag = 0;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final scope = widget.scope;
    final colors = Theme.of(context).hermes;
    final chrome = HermesChrome.of(colors);
    final more = HermesMenuButton<WorkPane>(
      key: const ValueKey('work-panes-more'),
      tooltip: s.hilMore,
      icon: const Icon(HIcons.more_horiz_rounded),
      actions: (_) => [
        HermesAction(
          key: const ValueKey('work-panes-terminal'),
          value: WorkPane.terminal,
          label: s.hilTerminalTab,
          icon: HIcons.terminal_rounded,
        ),
        HermesAction(
          key: const ValueKey('work-panes-files'),
          value: WorkPane.files,
          label: s.hilFiles,
          icon: HIcons.folder_outlined,
        ),
      ],
      onSelected: (pane) => scope.openPane(context, pane),
    );
    final head = GestureDetector(
      key: const ValueKey('work-panes-head'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) =>
          _drag = (_drag + d.delta.dy).clamp(0, double.infinity),
      onVerticalDragCancel: () => _drag = 0,
      onVerticalDragEnd: (d) {
        final close = _drag > HermesSpace.tap || (d.primaryVelocity ?? 0) > 700;
        _drag = 0;
        if (close) Navigator.of(context).maybePop();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The grip of the chat's pill sheets (v30).
          Padding(
            padding: const EdgeInsets.only(top: HermesSpace.x2),
            child: ExcludeSemantics(
              child: Container(
                key: const ValueKey('work-panes-handle'),
                width: PillMorphSurface.handleSize.width,
                height: PillMorphSurface.handleSize.height,
                decoration: BoxDecoration(
                  color: colors.textSecondary.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(
                    PillMorphSurface.handleSize.height / 2,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: HermesWorkBand.sheetHeadPadding,
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: DefaultTextStyle.merge(
                      style: HermesType.title.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          scope.controller,
                          scope.feed,
                        ]),
                        builder: (context, _) {
                          final work = scope.work;
                          if (work == null) return const SizedBox.shrink();
                          return _WorkPanesTitle(work: work);
                        },
                      ),
                    ),
                  ),
                ),
                more,
                IconButton(
                  key: const ValueKey('work-panes-close'),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(
                    HIcons.close_rounded,
                    size: HermesWorkBand.pillIcon + 2,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      key: const ValueKey('work-panes-screen'),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(PillMorphSurface.edgeMargin),
          child: Material(
            key: const ValueKey('work-panes-frame'),
            color: chrome.opaque,
            surfaceTintColor: Colors.transparent,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PillMorphSurface.sheetRadius),
              side: BorderSide(color: chrome.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                head,
                Expanded(
                  child: WorkPaneTabs(
                    scope: scope,
                    tab: _tab,
                    opened: _opened,
                    onTab: _select,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The one segmented control of the panes and the open tab under it.
class WorkPaneTabs extends StatelessWidget {
  const WorkPaneTabs({
    required this.scope,
    required this.tab,
    required this.opened,
    required this.onTab,
    super.key,
  });

  final WorkScope scope;
  final WorkPane tab;

  /// The tabs already shown: only those exist (and keep what they read).
  final Set<WorkPane> opened;
  final ValueChanged<WorkPane> onTab;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.pageH,
            HermesSpace.x1,
            HermesSpace.pageH,
            0,
          ),
          child: WorkSegmented<WorkPane>(
            key: const ValueKey('work-pane-tabs'),
            value: tab,
            onChanged: onTab,
            segments: [
              for (final pane in workTabbedPanes)
                HermesSegment(
                  key: ValueKey('work-pane-tab-${pane.name}'),
                  value: pane,
                  label: _tabLabel(s, pane),
                ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: workTabbedPanes.indexOf(tab),
            sizing: StackFit.expand,
            children: [
              for (final pane in workTabbedPanes)
                opened.contains(pane)
                    ? KeyedSubtree(
                        key: ValueKey('work-pane-body-${pane.name}'),
                        child: WorkPaneContent(scope: scope, pane: pane),
                      )
                    : const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    );
  }
}

/// A pane beside the thread, with its close button. One of
/// [workTabbedPanes] shows the same tabs as the phone's screen, under the
/// faces of who worked on the thread.
class WorkPaneBody extends StatefulWidget {
  const WorkPaneBody({
    required this.scope,
    required this.pane,
    required this.onClose,
    super.key,
  });

  final WorkScope scope;
  final WorkPane pane;
  final VoidCallback onClose;

  @override
  State<WorkPaneBody> createState() => _WorkPaneBodyState();
}

class _WorkPaneBodyState extends State<WorkPaneBody> {
  late WorkPane _tab = widget.pane;
  late final Set<WorkPane> _opened = {_tab};

  /// Another tab asked from the thread (its ⋯) while the column is open:
  /// the same column shows it.
  @override
  void didUpdateWidget(WorkPaneBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pane != oldWidget.pane &&
        workTabbedPanes.contains(widget.pane)) {
      _tab = widget.pane;
      _opened.add(widget.pane);
    }
  }

  void _select(WorkPane pane) => setState(() {
    _tab = pane;
    _opened.add(pane);
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final scope = widget.scope;
    final tabbed = workTabbedPanes.contains(widget.pane);
    final close = IconButton(
      key: const ValueKey('work-pane-close'),
      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
      onPressed: widget.onClose,
      icon: const Icon(HIcons.close_rounded),
    );
    if (!tabbed) {
      return Column(
        children: [
          Row(
            children: [
              const SizedBox(width: HermesSpace.x4),
              Expanded(
                child: Text(
                  _paneTitle(s, widget.pane),
                  style: HermesType.title.copyWith(color: colors.textPrimary),
                ),
              ),
              close,
            ],
          ),
          Expanded(
            child: WorkPaneContent(scope: scope, pane: widget.pane),
          ),
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            const SizedBox(width: HermesSpace.tap),
            Expanded(
              child: Center(
                child: ListenableBuilder(
                  listenable: Listenable.merge([scope.controller, scope.feed]),
                  builder: (context, _) {
                    final work = scope.work;
                    if (work == null) return const SizedBox.shrink();
                    return _WorkPanesTitle(work: work);
                  },
                ),
              ),
            ),
            close,
          ],
        ),
        Expanded(
          child: WorkPaneTabs(
            scope: scope,
            tab: _tab,
            opened: _opened,
            onTab: _select,
          ),
        ),
      ],
    );
  }
}

/// A thread's copy on an SSH computer in the one panel: read and written
/// through the plugin's `work.git` (§10.9), as its own view did.
WorkCopyBuilder _sshCopy(WorkScope owner, {required bool saves}) {
  final feed = owner.feed;
  return (work, {required readOnly}) => WorkGitCopy(
    key: ValueKey('work-changes-git-${work.id}'),
    connection: owner.connection,
    work: work,
    readOnly: readOnly,
    saves: saves,
    gateway: GitRemoteCopy(
      (op, {file, message, scope}) => feed.run(
        (client) => client.workGit(
          work.id,
          WorkGitOp.values.byName(op),
          file: file,
          message: message,
          scope: scope,
        ),
      ),
      branch: work.worktree?.branch,
      writes: !readOnly,
    ),
  );
}

/// Opening a thread's «Cambios» counts them again, once (`work.get
/// {refresh_changes}`), as soon as the thread can be asked: edits made
/// outside a turn show. Moved from the thread's own view (G1).
class _WorkRecount extends StatefulWidget {
  const _WorkRecount({required this.scope, required this.child});

  final WorkScope scope;
  final Widget child;

  @override
  State<_WorkRecount> createState() => _WorkRecountState();
}

class _WorkRecountState extends State<_WorkRecount> {
  bool _recounted = false;

  @override
  void initState() {
    super.initState();
    widget.scope.controller.addListener(_recount);
    // After this frame: the load tells the screen, which is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _recount());
  }

  @override
  void dispose() {
    widget.scope.controller.removeListener(_recount);
    super.dispose();
  }

  void _recount() {
    if (_recounted || !mounted) return;
    final feed = widget.scope.feed;
    if (feed.client == null || feed.state != WorkFeedState.ready) return;
    _recounted = true;
    unawaited(widget.scope.controller.load(refreshChanges: true));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class WorkPaneContent extends StatelessWidget {
  const WorkPaneContent({required this.scope, required this.pane, super.key});

  final WorkScope scope;
  final WorkPane pane;

  @override
  Widget build(BuildContext context) => switch (pane) {
    WorkPane.usage => WorkUsageView(scope: scope),
    // v31 (owner 1 Dec, G1): the thread's «Cambios» tab and its ⋯ show the
    // chat's one panel, on this thread's copy; a thread on an SSH computer
    // too, its copy read through the plugin's `work.git` (GitRemoteCopy).
    // m1472 (the owner, 6 Dec): the thread's ⋯ opens the one «Cambios» on its
    // copy, with its chat's other threads under «Todos los hilos».
    WorkPane.git => ListenableBuilder(
      listenable: Listenable.merge([
        scope.controller,
        scope.feed,
        ?scope.reading,
      ]),
      builder: (context, _) {
        final work = scope.work;
        if (work == null) return const Center(child: ConsoleLoader.medium());
        final feed = scope.feed;
        final born = work.origin.session;
        final threads = [
          work,
          for (final other in feed.works)
            if (other.id != work.id &&
                workCopyIn(other, work.folder, sessions: {?born}))
              other,
        ];
        final session = work.coder?.session;
        return WorkGitCambios(
          key: ValueKey('work-git-${work.id}'),
          connection: scope.connection,
          hereId: work.id,
          sources: [
            for (final thread in threads)
              workCambiosSource(
                feed,
                thread,
                readOnly: scope.readOnly,
                onAsk: identical(thread, work) && session != null
                    ? () => scope.openAgent(context, session)
                    : null,
              ),
          ],
        );
      },
    ),
    WorkPane.changes => ListenableBuilder(
      listenable: Listenable.merge([scope.controller, ?scope.reading]),
      builder: (context, _) {
        final work = scope.work;
        if (work == null) return const Center(child: ConsoleLoader.medium());
        return _WorkRecount(
          scope: scope,
          child: WorkChangesPanel(
            key: ValueKey('work-changes-${work.id}'),
            connection: scope.connection,
            feed: scope.feed,
            only: work.id,
            readOnly: scope.readOnly,
            // Owner, 30 Nov: the thread's own «Cambios» keeps its «Guardar»
            // (m1472 shows none; left as it was).
            saves: true,
            copy: work.host.isSsh
                ? _sshCopy(scope, saves: true)
                : workGitCopies(scope.connection, saves: true),
          ),
        );
      },
    ),
    WorkPane.terminal || WorkPane.files => ListenableBuilder(
      listenable: scope.controller,
      builder: (context, _) {
        final work = scope.work;
        if (work == null) return const Center(child: ConsoleLoader.medium());
        // Keyed by server and folder: two servers with the same path never
        // share what one of them read.
        final place = '${scope.connection.id}:${work.host.id}:${work.gitPath}';
        if (pane == WorkPane.terminal) {
          return WorkTerminalPane(
            key: ValueKey('work-terminal-$place'),
            scope: scope,
            work: work,
          );
        }
        if (work.host.isSsh) {
          if (!scope.feed.supports(WorkFeature.hostFiles)) {
            return _OtherComputer(work: work);
          }
          return WorkSshFilesPane(
            key: ValueKey('work-ssh-files-$place'),
            scope: scope,
            work: work,
          );
        }
        return WorkFilesPane(
          key: ValueKey('work-files-$place'),
          scope: scope,
          work: work,
        );
      },
    ),
  };
}

class _OtherComputer extends StatelessWidget {
  const _OtherComputer({required this.work});

  final Work work;

  @override
  Widget build(BuildContext context) => Center(
    key: const ValueKey('work-other-computer'),
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(HermesSpace.x6),
      child: Text(
        Strings.of(context).hilOtherComputer(
          work.host.label.isNotEmpty ? work.host.label : work.host.id,
        ),
        textAlign: TextAlign.center,
        style: HermesType.text.copyWith(
          color: Theme.of(context).hermes.textSecondary,
        ),
      ),
    ),
  );
}

/// The thread's name over its panes (no faces since the owner's 30 nov).
class _WorkPanesTitle extends StatelessWidget {
  const _WorkPanesTitle({required this.work});

  final Work work;

  @override
  Widget build(BuildContext context) => Text(
    work.title.isEmpty ? work.projectName : work.title,
    key: const ValueKey('work-panes-title'),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}
