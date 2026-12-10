// The needs of a server as local notices: mapped from `needs.list` for the
// app's live feed, and read once for the background listening (one socket per
// read, closed after it). The app has no push server.
library;

import 'dart:async';

import '../models/connection.dart';
import '../services/notifications/work_need_notices.dart';
import 'console_agents_client.dart';
import 'console_agents_errors.dart';
import 'console_agents_hub.dart';
import 'console_agents_work_client.dart';
import 'console_agents_work_models.dart';

/// [creatorOf] names who created a thread (`created_by.label`), when the
/// app has its row: a proposal is theirs (§10.24). [titleOf] gives a
/// thread's title from its row: an approval's `Need.title` is the card's
/// own title (`Allow Claude Code to change <path>?`, or a tool's), never the
/// thread's, so it is never shown on the lock screen (security review
/// finding 9); without the row the notice names no thread.
List<WorkNeedNotice> workNeedNotices(
  WorkNeeds needs,
  String Function(String agent) nameOf, {
  String? Function(String work)? creatorOf,
  String? Function(String work)? titleOf,
}) => [
  for (final need in needs.needs)
    WorkNeedNotice(
      needId: need.id,
      kind: need.kind.wire,
      workId: need.work,
      sessionId: need.session,
      title: need.kind == WorkNeedKind.approval
          ? (need.work == null ? null : titleOf?.call(need.work!)) ?? ''
          : need.title,
      // A helper's card (§10.17) says which helper asks, after its agent.
      who: [
        if (need.agent.isNotEmpty) nameOf(need.agent),
        if (need.subagentName case final helper? when helper.trim().isNotEmpty)
          helper.trim(),
      ].join(' · '),
      since: need.since?.round(),
      host: need.host,
      helperBy: need.approval?.helperBy,
      helperAgent: need.approval?.helperAgent,
      creator: need.kind == WorkNeedKind.proposal && need.work != null
          ? creatorOf?.call(need.work!)
          : null,
    ),
];

/// What waits for the owner on [connection] right now; null when it has no
/// Hilos to ask about. Throws [ConsoleAgentsException] when it cannot be read.
Future<List<WorkNeedNotice>?> readWorkNeedNotices(
  ConsoleAgentsHub hub,
  SavedConnection connection, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (connection.sshGateway) return null;
  final lease = hub.acquire(connection);
  try {
    final detection = await lease.detect();
    if (!detection.available) {
      switch (detection.availability) {
        case ConsoleAgentsAvailability.pluginMissing:
        case ConsoleAgentsAvailability.unsupported:
          return null;
        default:
          throw const ConsoleAgentsException(
            ConsoleAgentsFailureKind.unreachable,
          );
      }
    }
    if (detection.bridge?.hasWork == false) return null;
    final client = lease.client;
    await _ready(client, timeout);
    if (!client.supports(WorkFeature.needs)) return null;
    final needs = await client.listNeeds().timeout(timeout);
    var names = const <String, String>{};
    final titles = <String, String>{};
    if (needs.needs.isNotEmpty) {
      // The agents' names; without them their ids are shown.
      try {
        final agents = await client.listAgents().timeout(timeout);
        names = {for (final a in agents) a.id: a.displayName};
      } on Object {
        // Kept empty.
      }
      // An approval names its thread by the thread's own row, never by the
      // card's title; a few threads at most, best effort.
      final threads = {
        for (final need in needs.needs)
          if (need.kind == WorkNeedKind.approval) ?need.work,
      }.take(_maxTitlesRead);
      for (final id in threads) {
        try {
          final detail = await client.getWork(id).timeout(timeout);
          if (detail.work.id == id) titles[id] = detail.work.title;
        } on Object {
          // That notice names no thread.
        }
      }
    }
    return workNeedNotices(
      needs,
      (agent) => names[agent] ?? agent,
      titleOf: (work) => titles[work],
    );
  } on TimeoutException {
    throw const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable);
  } finally {
    lease.release();
  }
}

/// Threads whose title the background listening reads for one round.
const int _maxTitlesRead = 4;

Future<void> _ready(ConsoleAgentsClient client, Duration timeout) async {
  final done = Completer<void>();
  void check() {
    if (done.isCompleted) return;
    final status = client.status.value;
    if (status.ready) {
      done.complete();
    } else if (status.state == ConsoleAgentsConnectionState.failed ||
        status.state == ConsoleAgentsConnectionState.backingOff) {
      done.completeError(
        const ConsoleAgentsException(ConsoleAgentsFailureKind.unreachable),
      );
    }
  }

  client.status.addListener(check);
  try {
    client.start();
    check();
    await done.future.timeout(timeout);
  } finally {
    client.status.removeListener(check);
  }
}
