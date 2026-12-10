// What a chat's card says of its threads (owner's design, 28 nov; v30):
// the group of each thread, the attempts newer ones replaced, the one line
// of the card and the archived threads. There is no list of Hilos of its
// own: the threads live in their chat.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_app_bar.dart' show HermesAppBar;
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_actions.dart';
import 'work_widgets.dart';

enum WorkGroup { needsYou, running, review, done }

WorkGroup workGroupOf(Work work) {
  if (work.needsYou) return WorkGroup.needsYou;
  // A proposed thread is starting (the app starts it, 29 nov).
  if (work.state.live || work.state == WorkState.proposed) {
    return WorkGroup.running;
  }
  // Done with changes not saved yet: the owner looks and saves.
  if (work.state == WorkState.done && (work.changes?.unsaved ?? false)) {
    return WorkGroup.review;
  }
  return WorkGroup.done;
}

/// The stopped or failed attempts that a newer thread of the same chat and
/// the same title replaced: a card counts and lists the newer one only
/// (owner, 28 nov). Reopening one stays in the chat.
Set<String> workSuperseded(Iterable<Work> works) {
  final groups = <(String, String), List<Work>>{};
  for (final work in works) {
    final chat = work.origin.session;
    if (chat == null) continue;
    groups
        .putIfAbsent((chat, work.title.trim().toLowerCase()), () => [])
        .add(work);
  }
  final hidden = <String>{};
  for (final group in groups.values) {
    if (group.length < 2) continue;
    group.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    for (final older in group.skip(1)) {
      if (older.state == WorkState.stopped || older.state == WorkState.failed) {
        hidden.add(older.id);
      }
    }
  }
  return hidden;
}

/// Whether [work] matches the search words, over what a row shows.
bool workMatches(WorkFeed feed, Work work, String query) {
  final words = query.trim().toLowerCase();
  if (words.isEmpty) return true;
  bool has(String value) => value.toLowerCase().contains(words);
  return has(work.title) ||
      has(work.projectName) ||
      has(work.origin.ref ?? '') ||
      has(work.createdBy.label ?? '') ||
      work.agents.any((a) => has(feed.agentLabel(a.agent)) || has(a.label));
}

class WorkOfflineBanner extends StatelessWidget {
  const WorkOfflineBanner({required this.feed, super.key});

  final WorkFeed feed;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('work-offline'),
        margin: const EdgeInsets.only(bottom: HermesSpace.x2),
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x3,
          HermesSpace.x1,
          HermesSpace.x1,
          HermesSpace.x1,
        ),
        decoration: BoxDecoration(
          color: colors.surfaceVariant,
          borderRadius: BorderRadius.circular(HermesRadius.control),
        ),
        child: Row(
          children: [
            Icon(
              HIcons.cloud_off_rounded,
              size: 18,
              color: colors.textSecondary,
            ),
            const SizedBox(width: HermesSpace.x2),
            Expanded(
              child: Text(
                s.hilOffline,
                style: HermesType.support.copyWith(color: colors.textSecondary),
              ),
            ),
            IconButton(
              key: const ValueKey('work-offline-retry'),
              tooltip: s.commonRetry,
              onPressed: feed.refresh,
              icon: const Icon(HIcons.refresh_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// Whether any of [chats] (the parts of one chat) has archived threads,
/// one row asked of each; null when the server could not say.
Future<bool?> workChatHasArchived(WorkFeed feed, List<String> chats) async {
  var unknown = false;
  final answers = await Future.wait([
    for (final chat in chats)
      feed
          .run(
            (client) =>
                client.listWorks(archived: true, originSession: chat, limit: 1),
          )
          .then<bool?>((page) => page.works.any((work) => work.archived))
          .catchError((Object _) => null),
  ]);
  for (final has in answers) {
    if (has == true) return true;
    if (has == null) unknown = true;
  }
  return unknown ? null : false;
}

/// The archived threads of one chat, all its parts [chats], read a page at
/// a time; one can be brought back.
class ArchivedWorksScreen extends StatefulWidget {
  const ArchivedWorksScreen({
    required this.feed,
    required this.chats,
    required this.onOpen,
    super.key,
  });

  final WorkFeed feed;
  final List<String> chats;
  final ValueChanged<Work> onOpen;

  @override
  State<ArchivedWorksScreen> createState() => _ArchivedWorksScreenState();
}

class _ArchivedWorksScreenState extends State<ArchivedWorksScreen> {
  final List<Work> _works = [];
  bool _loading = true;
  bool _more = false;

  /// Where each part goes on («load more»): its own oldest row read, and
  /// only the parts that have more.
  final Map<String, double> _cursor = {};
  final Set<String> _partsWithMore = {};

  /// Rows read but older than where a part with more has got to: shown
  /// once that part reaches them, so the list stays newest first.
  final List<Work> _held = [];

  /// Each load's number: a reload drops a «load more» still on its way.
  int _generation = 0;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool older = false}) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final parts = older ? _partsWithMore.toList() : widget.chats;
      final pages = await Future.wait([
        for (final chat in parts)
          widget.feed.run(
            (client) => client.listWorks(
              archived: true,
              originSession: chat,
              limit: 50,
              before: older ? _cursor[chat] : null,
            ),
          ),
      ]);
      if (!mounted || generation != _generation) return;
      setState(() {
        if (!older) {
          _works.clear();
          _cursor.clear();
          _held.clear();
        }
        _partsWithMore.clear();
        for (final (i, page) in pages.indexed) {
          if (page.works.isEmpty) continue;
          _cursor[parts[i]] = page.works.last.updatedAt;
          if (page.more) _partsWithMore.add(parts[i]);
        }
        // Shown down to the newest point a part with more has reached.
        final floor = _partsWithMore.isEmpty
            ? double.negativeInfinity
            : _partsWithMore.map((part) => _cursor[part]!).reduce(math.max);
        final known = {for (final w in _works) w.id};
        final rows = [..._held, for (final page in pages) ...page.works]
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        _held.clear();
        for (final w in rows) {
          if (!w.archived || !known.add(w.id)) continue;
          if (w.updatedAt >= floor) {
            _works.add(w);
          } else {
            _held.add(w);
          }
        }
        _more = _partsWithMore.isNotEmpty;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _actions(Work work) async {
    final done = await showWorkActions(context, widget.feed, work);
    if (done && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final Widget body;
    if (_works.isEmpty && _loading) {
      body = const Center(child: ConsoleLoader.large());
    } else if (_works.isEmpty && _error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(HermesSpace.x6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                AgentsTexts.of(context).error(_error!),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: HermesSpace.x3),
              OutlinedButton(onPressed: _load, child: Text(s.commonRetry)),
            ],
          ),
        ),
      );
    } else if (_works.isEmpty) {
      body = Center(
        child: Text(
          s.hilNothingArchived,
          style: HermesType.text.copyWith(color: colors.textSecondary),
        ),
      );
    } else {
      body = ListView.builder(
        padding: const EdgeInsets.all(HermesSpace.x3),
        itemCount: _works.length + (_more ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _works.length) {
            return Center(
              child: TextButton(
                onPressed: _loading ? null : () => _load(older: true),
                child: Text(s.hilLoadMore),
              ),
            );
          }
          final work = _works[index];
          return Row(
            children: [
              Expanded(
                child: WorkRow(
                  key: ValueKey('work-archived-${work.id}'),
                  work: work,
                  connectionId: widget.feed.connection.id,
                  nameOf: widget.feed.agentLabel,
                  onTap: () => widget.onOpen(work),
                  onLongPress: () => _actions(work),
                ),
              ),
              if (!widget.feed.readOnly)
                IconButton(
                  key: ValueKey('work-unarchive-${work.id}'),
                  tooltip: s.hilUnarchive,
                  icon: const Icon(HIcons.unarchive_outlined),
                  onPressed: () async {
                    final done = await archiveWork(
                      context,
                      widget.feed,
                      work,
                      archived: false,
                    );
                    if (done && mounted) await _load();
                  },
                ),
            ],
          );
        },
      );
    }
    return Scaffold(
      appBar: HermesAppBar(title: Text(s.hilArchived)),
      body: SafeArea(top: false, child: body),
    );
  }
}
