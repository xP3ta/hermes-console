// «The agents of the turn» of a chat (owner's v30, from T3's
// deriveThreadTurnSubagents): the work pill counts the agents of the open
// chat's running turn — or, once it ended, of its latest turn with agents —
// not every agent the profile ever started. An agent still running from an
// older turn stays counted. Pure: the caller passes the chat's activities,
// the turn each was started in and the chat's turns — not
// `key.scope.turnEpoch`: Console keeps the roster per session and that
// epoch is always 0 (ActiveChatService._subagentScope).
library;

import 'dart:math' as math;

import '../../models/subagent_activity.dart';
import 'console_work_pill.dart';
import 'work_provider_logos.dart';

bool _live(SubagentActivity a) =>
    !a.isTerminal && a.phase != SubagentActivityPhase.unknown;

/// The pill's agents for [activities] (the chat's, closed ones left out by
/// the caller). [activeEpoch]: the running turn's epoch, null when none
/// runs. [latestEpoch]: the latest turn started in the chat, null when
/// unknown. [turnOf] is the turn [agent] was started in. [providerOf]
/// names each agent's provider (Hermes' own by default). Null: no agent to
/// show.
ConsoleWorkPillAgents? chatTurnAgents(
  List<SubagentActivity> activities, {
  required int? activeEpoch,
  required int? latestEpoch,
  required int Function(SubagentActivity agent) turnOf,
  WorkProvider Function(SubagentActivity agent)? providerOf,
}) {
  if (activities.isEmpty) return null;
  int epoch(SubagentActivity a) => turnOf(a);
  final latestHasAgents =
      latestEpoch != null && activities.any((a) => epoch(a) == latestEpoch);
  final newest = activities.map(epoch).reduce(math.max);
  final turn = activeEpoch ?? (latestHasAgents ? latestEpoch : newest);
  final picked = [
    for (final a in activities)
      if (epoch(a) == turn || _live(a)) a,
  ];
  if (picked.isEmpty) return null;
  final providers = <WorkProvider>[];
  for (final a in picked) {
    final provider = providerOf?.call(a) ?? WorkProvider.hermes;
    if (!providers.contains(provider)) providers.add(provider);
  }
  return ConsoleWorkPillAgents(
    providers: providers,
    live: picked.where(_live).length,
    total: picked.length,
    settled: picked.where((a) => a.isTerminal).length,
    turnActive: activeEpoch != null,
    latestTurn: latestEpoch == null || turn == latestEpoch,
  );
}
