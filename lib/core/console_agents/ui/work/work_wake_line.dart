// The plugin's wake line in a bot's chat (PROTOCOL §10.12, §10.24): Hermes
// stores `[console-work] wrk_…: <state>[, needs:<kind>]` as a message of the
// owner, but it is for the bot's model. Bot Chat shows it as a small notice
// of the thread in the app's words, never as the owner's bubble, live and
// when the history is read.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../../work_servers_watch.dart';
import 'work_navigation.dart';
import 'work_texts.dart';

/// One wake line, read from a message's whole text.
final class WorkWakeLine {
  const WorkWakeLine({
    required this.work,
    required this.state,
    this.need,
    this.verdict,
    this.round,
    this.exhausted = false,
    this.dirty,
    this.ahead,
    this.error,
    this.stalled,
    this.role,
    this.extras = const <String, String>{},
  });

  final String work;
  final String state;
  final String? need;
  final String? verdict;
  final String? round;
  final bool exhausted;
  final int? dirty;
  final int? ahead;
  final String? error;
  final String? stalled;
  final String? role;

  /// Any additional unknown trailing `key=value` tokens emitted by newer
  /// plugin versions (e.g. `resumed=code`, `slot=waiting`).
  final Map<String, String> extras;

  static final RegExp _line = RegExp(
    r'^\[console-work\] (wrk_[A-Za-z0-9_-]{22}): ([a-z_]+)(?:, needs:([a-z_]+))?(?:[ \t]+(.+))?$',
  );
  static final RegExp _kvToken = RegExp(r'^([a-z][a-z0-9_-]*)=([^\s]+)$');

  /// The line [text] is, or null when it is anything else.
  ///
  /// Accepts the canonical prefix `[console-work] wrk_…: <state>[, needs:<k>]`
  /// plus optional structured trailing tokens emitted by the plugin
  /// (`verdict=<v>`, `round=<r>/<max>`, `exhausted`, `dirty=N`, `ahead=M`,
  /// `error=<x>`, `stalled=<n>m`, `role=<r>`, or future `key=value` fields).
  /// Trailing free prose is rejected so owner messages mentioning a wake tag
  /// never disappear into a notice.
  static WorkWakeLine? parse(String text) {
    final trimmed = text.trim();
    if (trimmed.contains('\n') || trimmed.contains('\r')) return null;
    final m = _line.firstMatch(trimmed);
    if (m == null) return null;
    final tail = m[4];
    String? verdict;
    String? round;
    var exhausted = false;
    int? dirty;
    int? ahead;
    String? error;
    String? stalled;
    String? role;
    Map<String, String>? extras;
    if (tail != null && tail.isNotEmpty) {
      for (final token in tail.split(RegExp(r'[ \t]+'))) {
        if (token == 'exhausted') {
          exhausted = true;
          continue;
        }
        final kv = _kvToken.firstMatch(token);
        if (kv == null) return null;
        final key = kv[1]!;
        final value = kv[2]!;
        switch (key) {
          case 'verdict':
            verdict = value;
          case 'round':
            round = value;
          case 'dirty':
            dirty = int.tryParse(value);
          case 'ahead':
            ahead = int.tryParse(value);
          case 'error':
            error = value;
          case 'stalled':
            stalled = value;
          case 'role':
            role = value;
          default:
            (extras ??= <String, String>{})[key] = value;
        }
      }
    }
    return WorkWakeLine(
      work: m[1]!,
      state: m[2]!,
      need: m[3],
      verdict: verdict,
      round: round,
      exhausted: exhausted,
      dirty: dirty,
      ahead: ahead,
      error: error,
      stalled: stalled,
      role: role,
      extras: extras == null
          ? const <String, String>{}
          : Map<String, String>.unmodifiable(extras),
    );
  }

  /// Parses one or more wake lines coalesced into a single stored message
  /// (separated by blank/new lines). Returns an empty list if any non-empty
  /// line is not a valid wake line so normal owner text is never stripped.
  static List<WorkWakeLine> parseAll(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('[console-work] ')) return const [];
    final single = parse(trimmed);
    if (single != null) return <WorkWakeLine>[single];
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.length < 2) return const [];
    final parsed = <WorkWakeLine>[];
    for (final line in lines) {
      final wake = parse(line);
      if (wake == null) return const [];
      parsed.add(wake);
    }
    return List<WorkWakeLine>.unmodifiable(parsed);
  }
}

/// The rows of one user turn of Bot Chat split into wake lines and the
/// rest, in order: a line Hermes stored while the bot answered comes as a
/// later row of the turn and must not join the owner's bubble either.
/// [wakeFirst]: the turn began with a wake line.
({List<WorkWakeLine> wakes, List<T> rest, bool wakeFirst})
splitWorkWakeLines<T>(List<T> rows, String Function(T row) textOf) {
  final wakes = <WorkWakeLine>[];
  final rest = <T>[];
  for (final row in rows) {
    final parsed = WorkWakeLine.parseAll(textOf(row));
    if (parsed.isEmpty) {
      rest.add(row);
    } else {
      wakes.addAll(parsed);
    }
  }
  return (
    wakes: wakes,
    rest: rest,
    wakeFirst:
        rows.isNotEmpty && WorkWakeLine.parseAll(textOf(rows.first)).isNotEmpty,
  );
}

/// «Hilo «Login»: Terminado» / «Un hilo: Programando · ronda 1/2», with
/// the app's own words for the state, the need and the review round.
String workWakeText(Strings s, WorkWakeLine wake, {String? title}) {
  final state = switch (WorkState.of(wake.state)) {
    WorkState.proposed => s.hilStatusProposal,
    WorkState.queued => s.hilStatusQueued,
    WorkState.running => s.hilStatusCoding,
    WorkState.reviewing => s.hilStatusReviewing,
    WorkState.done => s.hilStatusDone,
    WorkState.failed => s.hilStatusFailed,
    WorkState.stopped => s.hilStatusStopped,
    WorkState.undone => s.hilStatusUndone,
    WorkState.unknown => switch (wake.state) {
      'waiting' || 'needs' => s.hilStageWaiting,
      _ => wake.state,
    },
  };
  final name = title?.trim() ?? '';
  final head = name.isEmpty
      ? s.hilWakeAny(state)
      : s.hilWakeTitled(name, state);
  final parts = <String>[head];
  final kind = wake.need;
  if (kind != null) {
    final need = WorkTexts(s).needLabel(WorkNeedKind.of(kind));
    if (need != state) parts.add(need);
  }
  final round = wake.round;
  if (round != null && round.isNotEmpty) {
    parts.add(s.hilWakeRound(round));
  }
  return parts.join(' · ');
}

/// The notice Bot Chat shows instead of the owner's bubble. The thread's
/// title comes from the feed the app already holds for [connection]
/// (nothing is asked for it); a tap opens the thread.
class WorkWakeNotice extends StatelessWidget {
  const WorkWakeNotice({
    required this.wake,
    required this.connection,
    this.hub,
    super.key,
  });

  final WorkWakeLine wake;
  final SavedConnection connection;

  /// The hub of the chat's Hilos band (the app's when null).
  final ConsoleAgentsHub? hub;

  WorkFeed? get _feed =>
      WorkFeed.peek(connection, hub: hub) ??
      WorkServersWatch.instance?.feedOf(connection.id);

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    if (feed == null) return _line(context, null);
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) => _line(context, feed),
    );
  }

  Widget _line(BuildContext context, WorkFeed? feed) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final text = workWakeText(s, wake, title: feed?.work(wake.work)?.title);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HermesSpace.x3,
        vertical: HermesSpace.x1,
      ),
      child: Center(
        child: InkWell(
          key: ValueKey('work-wake-${wake.work}'),
          borderRadius: BorderRadius.circular(HermesSpace.x2),
          onTap: () =>
              openWork(context, connection, wake.work, hub: feed?.hub ?? hub),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x2,
              vertical: HermesSpace.x1,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  HIcons.call_split_rounded,
                  size: 16,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: HermesSpace.x1),
                Flexible(
                  child: Text(
                    text,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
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

/// One or more [WorkWakeNotice]s stacked vertically (used when Hermes
/// coalesced multiple wake lines into a single stored user row).
class WorkWakeNoticeList extends StatelessWidget {
  const WorkWakeNoticeList({
    required this.wakes,
    required this.connection,
    this.hub,
    super.key,
  });

  final List<WorkWakeLine> wakes;
  final SavedConnection connection;
  final ConsoleAgentsHub? hub;

  @override
  Widget build(BuildContext context) {
    if (wakes.length == 1) {
      return WorkWakeNotice(
        wake: wakes.single,
        connection: connection,
        hub: hub,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final wake in wakes)
          WorkWakeNotice(wake: wake, connection: connection, hub: hub),
      ],
    );
  }
}
