// The alternative of PROTOCOL §10.12 (harness-plugin 371f4b6): when a bot's
// `work_create` cannot reach the plugin it answers with a proposal and has no
// effect; the app that sees that row in the chat's history creates the thread,
// with the tool call's id as `client_request_id`, so devices do not duplicate
// it. The server applies the bot's limits and the bot's autonomy.
//
// Pure: history rows in, drafts out. The caller passes only the turn that has
// just ended; opening an old chat creates nothing.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/deferred_tool_call.dart';
import 'console_agents_errors.dart';
import 'console_agents_models.dart';
import 'console_agents_work_client.dart';
import 'console_agents_work_models.dart';

const workCreateToolName = 'work_create';

/// How old a row may be. The server now dedupes a bot's calls forever
/// (1.2.0-c20); the app still only looks at the turn that has just ended and
/// at rows this recent, so opening an old chat never materializes anything.
const workProposalMaxAge = Duration(hours: 12);

/// The `work.create` calls owed for the last turn of [rows] (the chat's REST
/// history, oldest first): one per `work_create` result that says
/// `materialized: false`.
///
/// A result counts only when the call that produced it was `work_create`
/// itself (directly or through the `tool_call` bridge), never because its
/// text looks like one: what any other tool read cannot start a thread.
List<WorkDraft> workProposalDrafts(
  List<Map<String, dynamic>> rows, {
  required String chatSession,
  required String profile,
  required DateTime now,
}) {
  var start = 0;
  for (var i = rows.length - 1; i >= 0; i--) {
    if (rows[i]['role'] == 'user') {
      start = i + 1;
      break;
    }
  }
  final calls = <String, (String, Object?)>{};
  final drafts = <WorkDraft>[];
  final seen = <String>{};
  for (var i = start; i < rows.length; i++) {
    final row = rows[i];
    if (row['role'] == 'assistant') {
      final list = row['tool_calls'];
      if (list is! List) continue;
      for (final call in list) {
        if (call is! Map) continue;
        final id = call['id'];
        final function = call['function'];
        final name = function is Map ? function['name'] : call['name'];
        if (id is! String || id.isEmpty || name is! String) continue;
        calls[id] = (
          name,
          function is Map ? function['arguments'] : call['arguments'],
        );
      }
      continue;
    }
    if (row['role'] != 'tool') continue;
    final id = row['tool_call_id'];
    if (id is! String || id.isEmpty || seen.contains(id)) continue;
    if (_tooOld(row['timestamp'], now)) continue;
    final invocation =
        calls[id] ??
        switch (row['name'] ?? row['tool_name']) {
          final String name => (name, row['args']),
          _ => null,
        };
    final isCreate =
        row['tool_name'] == workCreateToolName ||
        (invocation != null && _isWorkCreate(invocation.$1, invocation.$2));
    if (!isCreate) continue;
    final draft = _draftOf(
      row['content'],
      toolCallId: id,
      chatSession: chatSession,
      profile: profile,
    );
    if (draft == null) continue;
    seen.add(id);
    drafts.add(draft);
  }
  return drafts;
}

/// Why a bot's threads wait for the owner, by thread id, from the
/// `work_create` answers in [rows] (§10.25: `confirm_reason`, e.g.
/// `no_worktree` when an `auto` bot's thread has no worktree of its own).
/// Only answers of `work_create` itself count, as in [workProposalDrafts].
Map<String, String> workConfirmReasons(List<Map<String, dynamic>> rows) {
  final calls = <String, (String, Object?)>{};
  final reasons = <String, String>{};
  for (final row in rows) {
    if (row['role'] == 'assistant') {
      final list = row['tool_calls'];
      if (list is! List) continue;
      for (final call in list) {
        if (call is! Map) continue;
        final id = call['id'];
        final function = call['function'];
        final name = function is Map ? function['name'] : call['name'];
        if (id is! String || id.isEmpty || name is! String) continue;
        calls[id] = (
          name,
          function is Map ? function['arguments'] : call['arguments'],
        );
      }
      continue;
    }
    if (row['role'] != 'tool') continue;
    final id = row['tool_call_id'];
    if (id is! String || id.isEmpty) continue;
    final invocation =
        calls[id] ??
        switch (row['name'] ?? row['tool_name']) {
          final String name => (name, row['args']),
          _ => null,
        };
    final isCreate =
        row['tool_name'] == workCreateToolName ||
        (invocation != null && _isWorkCreate(invocation.$1, invocation.$2));
    if (!isCreate) continue;
    final result = decodeToolArguments(row['content']);
    if (result is! Map || result['ok'] != true) continue;
    final work = result['work'];
    final reason = result['confirm_reason'];
    if (work is String && work.isNotEmpty && reason is String) {
      reasons[work] = reason;
    }
  }
  return reasons;
}

bool _isWorkCreate(String name, Object? arguments) {
  if (name == workCreateToolName) return true;
  final wrapped = unwrapDeferredToolCall(name, arguments);
  return wrapped != null &&
      wrapped.length == 1 &&
      wrapped.single.name == workCreateToolName;
}

bool _tooOld(Object? timestamp, DateTime now) {
  if (timestamp is! num) return false;
  final at = DateTime.fromMillisecondsSinceEpoch((timestamp * 1000).round());
  return now.difference(at) > workProposalMaxAge;
}

/// The answer of a replayed bot proposal (1.2.0-c20, PROTOCOL §10.19 «Hilos
/// de bots para siempre»): `work.create {created_by_tool}` with a
/// `tool_call_id` the server has seen returns the same thread forever, or,
/// when that call never made one, `refused` «already handled». That second
/// answer is not an error to show: the proposal was dealt with and is never
/// tried again (with `auto` it would start agents nobody asked for now).
///
/// Since §10.23 the answer says it in `data.handled: true`; the sentence is
/// the fallback of an older plugin. An error with `data.retry: true` is a
/// reason that may change (agent signed out, no room…): not handled, and
/// shown to the owner.
bool workProposalAlreadyHandled(Object error) {
  if (error is! ConsoleAgentsRpcException || error.method != 'work.create') {
    return false;
  }
  if (error.data['handled'] == true) return true;
  if (error.data['retry'] == true) return false;
  return error.reason == ConsoleAgentsRpcReason.refused &&
      error.message.toLowerCase().contains('already handled');
}

/// `client_request_id` must be the tool call's id and fits in 64 characters;
/// a longer id is sent as its SHA-256 in both places, the same on every
/// device.
String workRequestIdOf(String toolCallId) => toolCallId.length <= 64
    ? toolCallId
    : sha256.convert(utf8.encode(toolCallId)).toString();

WorkDraft? _draftOf(
  Object? content, {
  required String toolCallId,
  required String chatSession,
  required String profile,
}) {
  final result = decodeToolArguments(content);
  if (result is! Map ||
      result['ok'] != true ||
      result['materialized'] != false) {
    return null;
  }
  final proposal = result['proposal'];
  if (proposal is! Map) return null;
  final title = _text(proposal['title'], 80);
  final brief = _text(proposal['brief'], 8000);
  if (title == null || brief == null) return null;
  final agents = <WorkAgentChoice>[];
  final listed = proposal['agents'];
  if (listed is List) {
    for (final entry in listed) {
      if (entry is! Map) continue;
      final agent = _text(entry['agent'], 64);
      final role = switch (entry['role']) {
        'code' => WorkAgentRole.code,
        'review' => WorkAgentRole.review,
        _ => null,
      };
      if (agent != null && role != null) {
        agents.add(WorkAgentChoice(agent, role));
      }
    }
  }
  final source = proposal['source'];
  final kind = switch (source is Map ? source['kind'] : null) {
    'issue' => 'issue',
    'sentry' => 'sentry',
    'linear' => 'linear',
    _ => 'chat',
  };
  String? fromSource(String key) =>
      source is Map ? _text(source[key], 500) : null;
  final requestId = workRequestIdOf(toolCallId);
  return WorkDraft(
    title: title,
    brief: brief,
    clientRequestId: requestId,
    plan: _text(proposal['plan'], 300),
    agents: agents.isEmpty ? null : agents,
    folder: _text(proposal['folder'], 4096),
    // `worktree: true` is the server's own default (a copy when there is git).
    worktreeMode: proposal['worktree'] == false ? 'none' : null,
    // Never `full`: a bot cannot ask for it.
    permissions: switch (proposal['permissions']) {
      'ask' => AgentPermissions.ask,
      'edits' => AgentPermissions.edits,
      _ => null,
    },
    // The thread hangs under this chat; outside text keeps its kind so the
    // server fences it.
    origin: WorkOrigin(
      kind: kind,
      session: chatSession,
      url: fromSource('url'),
      ref: fromSource('ref'),
      title: fromSource('title'),
    ),
    createdByProfile: profile.trim().isEmpty ? 'default' : profile.trim(),
    createdBySession: chatSession,
    createdByToolCall: requestId,
  );
}

String? _text(Object? value, int max) {
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  return text.length > max ? text.substring(0, max) : text;
}
