// How threads sit among chats (mocks f2, f16): one born from a chat hangs
// under it, indented with a line; one without a chat in the list stands among
// the chats of the bot that leads it.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../design/tokens.dart' show HermesSpace;
import '../../../models/connection.dart';
import '../../../models/session.dart';
import '../../console_agents_directory.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_actions.dart';
import 'work_clock.dart';
import 'work_navigation.dart' show openWorkOrChat;
import 'work_widgets.dart';

/// The bot a thread is listed under: the one that leads it, else the main one.
String workOwner(Work work) =>
    Session.profileOwner(work.createdBy.profile ?? '');

/// [works] by the chat each was born from, newest first as given.
Map<String, List<Work>> worksByChat(Iterable<Work> works) {
  final byChat = <String, List<Work>>{};
  for (final work in works) {
    final chat = work.origin.session;
    if (chat == null || chat.isEmpty) continue;
    byChat.putIfAbsent(chat, () => []).add(work);
  }
  return byChat;
}

/// The threads under a chat known by any of [ids] (a compressed chat changes
/// its own).
List<Work> worksUnder(Map<String, List<Work>> byChat, Set<String> ids) =>
    byChat.isEmpty ? const [] : [for (final id in ids) ...?byChat[id]];

/// The threads that hang under one chat.
class WorkNestedRows extends StatelessWidget {
  const WorkNestedRows({
    required this.works,
    required this.feed,
    required this.onOpen,
    this.selectedId,
    super.key,
  });

  final List<Work> works;
  final WorkFeed feed;
  final ValueChanged<Work> onOpen;
  final String? selectedId;

  @override
  Widget build(BuildContext context) => WorkClock(
    every: const Duration(seconds: 30),
    builder: (context, now) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final work in works)
          WorkRow(
            key: ValueKey('work-nested-${work.id}'),
            work: work,
            connectionId: feed.connection.id,
            nameOf: feed.agentLabel,
            now: now,
            indent: HermesSpace.x6,
            selected: work.id == selectedId,
            onTap: () => onOpen(work),
            onLongPress: feed.readOnly
                ? null
                : () => showWorkActions(context, feed, work),
          ),
      ],
    ),
  );
}

/// What each bot's threads wait on the owner for, from the server's needs
/// (`needs.list`, every page), by [ownerOf] of each need's thread.
Map<String, int> workNeedsByOwner(
  WorkFeed feed,
  String Function(Work work) ownerOf,
) {
  if (!feed.visible) return const {};
  final needs = <String, int>{};
  for (final need in feed.needs.needs) {
    final work = feed.work(need.work);
    if (work == null) continue;
    final owner = ownerOf(work);
    needs[owner] = (needs[owner] ?? 0) + 1;
  }
  return needs;
}

/// The first thread of [owner] that waits on the owner, as `needs.list`
/// orders them; null when none does.
Work? workNeedOf(WorkFeed feed, String owner) {
  if (!feed.visible) return null;
  for (final need in feed.needs.needs) {
    final work = feed.work(need.work);
    if (work != null && workOwner(work) == owner) return work;
  }
  return null;
}

/// The amber number of each bot (the main one under `default`): what its
/// threads wait on the owner for, as `needs.list` counts it. Empty where the
/// app does not watch the server's agents or the server has no Hilos.
class WorkBotNeeds extends StatefulWidget {
  const WorkBotNeeds({
    required this.connection,
    required this.builder,
    this.directory,
    super.key,
  });

  final SavedConnection connection;

  /// Defaults to [ConsoleAgentsDirectory.instance].
  final ConsoleAgentsDirectory? directory;

  /// [open] opens the chat of a thread of one bot that waits on the owner.
  final Widget Function(
    BuildContext context,
    Map<String, int> needs,
    void Function(String owner) open,
  )
  builder;

  @override
  State<WorkBotNeeds> createState() => _WorkBotNeedsState();
}

class _WorkBotNeedsState extends State<WorkBotNeeds> {
  WorkFeed? _feed;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didUpdateWidget(WorkBotNeeds old) {
    super.didUpdateWidget(old);
    if (old.connection.id != widget.connection.id) {
      _feed?.release();
      _watch();
    }
  }

  void _watch() {
    final directory = widget.directory ?? ConsoleAgentsDirectory.instance;
    _feed = directory == null
        ? null
        : WorkFeed.acquire(widget.connection, hub: directory.effectiveHub);
  }

  @override
  void dispose() {
    _feed?.release();
    super.dispose();
  }

  /// Opens the chat of the first thread of [owner] that waits on the
  /// owner: threads live in their chat, there is no list of them.
  void _open(String owner) {
    final feed = _feed;
    if (feed == null) return;
    final work = workNeedOf(feed, owner);
    if (work == null) return;
    unawaited(openWorkOrChat(context, widget.connection, work, hub: feed.hub));
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    if (feed == null) return widget.builder(context, const {}, _open);
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        final needs = <String, int>{};
        if (feed.visible) {
          for (final need in feed.needs.needs) {
            final work = feed.work(need.work);
            if (work == null) continue;
            final owner = workOwner(work);
            needs[owner] = (needs[owner] ?? 0) + 1;
          }
        }
        return widget.builder(context, needs, _open);
      },
    );
  }
}
