// A thread's separate copy in the chat's Git panel (v31, the one
// «Cambios»). The Git client lives here, with the rest of the threads' Git
// (work_changes_view.dart): Console Agents' own folder never reaches the
// gateway (gateway_wire_contract_drift_test); its panel is given these
// copies by the screen that shows it ([WorkCopyBuilder]).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../console_agents/console_agents_work_models.dart';
import '../console_agents/ui/work/work_changes_panel.dart'
    show WorkCopyBuilder, workCopyIn, workCopyStatusKey;
import '../models/connection.dart';
import '../screens/git_cambios_parts.dart' show GitRepoSection;
import '../screens/git_cambios_view.dart' show GitCambiosSource, GitCambiosView;
import '../screens/git_hub_screen.dart';
import '../services/git_review_controller.dart' show GitStatusCache;
import '../services/git_review_gateway.dart';
import '../services/tui_gateway_client.dart';

/// Test seam: the Git client of a server for the threads' copies.
@visibleForTesting
HermesGitReviewGateway Function(SavedConnection connection)?
debugWorkChangesGateway;

/// The plugin's count of each copy last read by [workWarmCopies], by
/// connection and folder.
final Map<String, int> _warmedDirty = {};

/// Reads into [GitStatusCache] the status of the copies on this server
/// that the chat counts ([workCopyIn]) when the plugin's count of one
/// moved since (or it was never read): the badge then counts what each
/// copy's «Cambios» lists before it is opened. A copy on another computer
/// is read only by its «Cambios» (through `work.git`): when its count
/// moves, what «Cambios» read of it is forgotten, and the badge says the
/// plugin's count until it is opened again.
void workWarmCopies(
  HermesGitReviewGateway? gateway,
  String connectionId,
  Iterable<Work> threads,
  String? folder, {
  Set<String> sessions = const {},
}) {
  final cache = GitStatusCache.instance;
  for (final work in threads) {
    if (!workCopyIn(work, folder, sessions: sessions)) continue;
    final path = workCopyStatusKey(work);
    final key = '$connectionId\n$path';
    final dirty = work.changes?.dirty ?? 0;
    final before = _warmedDirty[key];
    _warmedDirty[key] = dirty;
    if (work.host.isSsh) {
      if (before != null && before != dirty) cache.forget(connectionId, path);
      continue;
    }
    if (before == dirty && cache.knows(connectionId, path)) continue;
    if (gateway == null || gateway.gitReviewKnownUnsupported) continue;
    unawaited(cache.prefetch(gateway, connectionId, path));
  }
}

/// The copies of [connection]'s threads, read with [gateway] (the chat's
/// own Git client, shared) or, without one, a client of each copy's own.
/// With [saves] (a thread's own «Cambios» tab) each copy offers «Guardar».
/// [sectionsOf] gives a copy the rows of its repository (L10: its pull
/// requests and issues) under its files.
WorkCopyBuilder workGitCopies(
  SavedConnection connection, {
  HermesGitReviewGateway? gateway,
  bool saves = false,
  List<GitRepoSection> Function(Work work)? sectionsOf,
}) =>
    (work, {required readOnly}) => WorkGitCopy(
      key: ValueKey('work-changes-git-${work.id}'),
      connection: connection,
      work: work,
      readOnly: readOnly,
      gateway: gateway,
      saves: saves,
      sections: sectionsOf?.call(work) ?? const [],
    );

/// [work]'s copy in the chat's Git panel, embedded: the scope, the count
/// and the files, no ship row.
class WorkGitCopy extends StatefulWidget {
  const WorkGitCopy({
    required this.connection,
    required this.work,
    required this.readOnly,
    this.gateway,
    this.saves = false,
    this.sections = const [],
    super.key,
  });

  final SavedConnection connection;
  final Work work;
  final bool readOnly;

  /// The chat's own client; null: one of this copy's own, closed with it.
  final HermesGitReviewGateway? gateway;

  /// A thread's own «Cambios» tab (owner, 30 Nov): «Guardar» stays.
  final bool saves;

  /// Rows of «Repositorio» under the copy's files (L10).
  final List<GitRepoSection> sections;

  @override
  State<WorkGitCopy> createState() => _WorkGitCopyState();
}

class _WorkGitCopyState extends State<WorkGitCopy> {
  HermesGitReviewGateway? _gateway;
  TuiGatewayClient? _owned;

  HermesGitReviewGateway get _git => _gateway ??= () {
    if (widget.gateway case final given?) return given;
    final injected = debugWorkChangesGateway?.call(widget.connection);
    if (injected != null) return injected;
    return _owned = TuiGatewayClient(widget.connection);
  }();

  @override
  void dispose() {
    // Only the client it opened: the chat's is the chat's to close.
    final owned = _owned;
    if (owned != null) unawaited(owned.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GitHubScreen(
    gateway: _git,
    connectionId: widget.connection.id,
    repoPath: widget.work.gitPath,
    embedded: true,
    showShip: false,
    // v31 (owner 1 Dec, G9): in the chat's panel the agent saves; here
    // one only looks. A thread's own tab keeps «Guardar» (owner, 30 Nov).
    agentSaves: !widget.saves,
    saves: widget.saves,
    sessionReadOnly: widget.readOnly || widget.connection.readOnly,
    moreSections: widget.sections,
  );
}

/// The one «Cambios» from a thread's ⋯ (m1472): [sources] (the thread's
/// copy, [hereId], and those of its chat's other threads), read with a
/// Git client of its own, closed with it; a copy on another computer
/// through its own (`work.git`).
class WorkGitCambios extends StatefulWidget {
  const WorkGitCambios({
    required this.connection,
    required this.sources,
    required this.hereId,
    super.key,
  });

  final SavedConnection connection;
  final List<GitCambiosSource> sources;
  final String hereId;

  @override
  State<WorkGitCambios> createState() => _WorkGitCambiosState();
}

class _WorkGitCambiosState extends State<WorkGitCambios> {
  HermesGitReviewGateway? _gateway;
  TuiGatewayClient? _owned;

  HermesGitReviewGateway get _git => _gateway ??= () {
    final injected = debugWorkChangesGateway?.call(widget.connection);
    if (injected != null) return injected;
    return _owned = TuiGatewayClient(widget.connection);
  }();

  @override
  void dispose() {
    final owned = _owned;
    if (owned != null) unawaited(owned.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GitCambiosView(
    connectionId: widget.connection.id,
    // Only opened when a copy of this server needs it.
    git: widget.sources.any((source) => source.gateway == null) ? _git : null,
    hereId: widget.hereId,
    sources: widget.sources,
  );
}
