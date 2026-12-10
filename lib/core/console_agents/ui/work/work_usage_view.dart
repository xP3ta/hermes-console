// What a thread's agents have used (`usage.get`, §10.14), as T3 says it
// (owner, 29 nov, mock 09 and rediseno-v17-limites): «Límites | Tokens».
// «Límites» is what is LEFT of each window of each agent («62 % te queda»),
// a bar, when it renews and one sentence; an agent that publishes none says
// so in one line. «Tokens» is the thread's tokens by agent, then by account
// and by helper. Only what each agent publishes: a missing number is said
// to be missing, never shown as zero, and what the server does not give
// (the plan's name, the thread's context, the compaction mark) is not
// drawn. With helpers (§10.17, `usage.get {tree: true}`) each agent's and
// helper's own row follows, nested; a native helper's row is shown but not
// added up (its agent's total may already hold it). The bot's own use is the
// app's analytics screen.
//
// The windows follow Orca's usage tracking (orca.dev/docs/agents/usage-
// tracking): per account, the use against the plan, the percentage of each
// window with a bar and the time to its reset, the tightest window first, a
// warning past 80 %, and a provider without data reads «sin datos», never
// zero. A window's key (`five_hour`, `seven_day_opus`) is said in words.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/list.dart'
    show HermesListGroup, HermesListRow, HermesSectionHeader;
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesRadius, HermesSpace, HermesType;
import '../../../screens/usage_analytics_screen.dart';
import '../../../theme/app_theme.dart';
import '../../../usage/usage_analytics.dart'
    show formatCompactCount, formatUsageCost;
import '../../../widgets/hermes_premium_ui.dart' show HermesSegment;
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../agents_texts.dart';
import 'work_accounts.dart';
import 'work_chrome.dart' show WorkErrorLine, WorkLoading, WorkSegmented;
import 'work_helpers_view.dart' show workHelperTitle, workHelperTree;
import 'work_scope.dart';
import 'work_texts.dart';
import 'work_widgets.dart';

/// Test seam: the clock the reset times are told against.
@visibleForTesting
DateTime Function()? debugWorkUsageNow;

/// From this share of a window on, it is said to be near its limit.
const double workUsageWarnPercent = 80;

/// A window's key in words: the names the plugins send (Claude Code's
/// `five_hour`, `seven_day`, `seven_day_opus`…, `session`, `weekly_all`,
/// `daily`…), then `<n>_hour` / `<n>_day`; anything else is made readable
/// (`burst_limit` → «Burst limit»), never shown raw.
String workUsageWindowName(Strings s, String key) {
  final k = key.trim().toLowerCase().replaceAll('-', '_');
  switch (k) {
    case 'five_hour' || '5h' || '5_hour' || 'session' || 'current_session':
      return s.hilPaneWindow5h;
    case 'seven_day' ||
        '7d' ||
        '7_day' ||
        'week' ||
        'weekly' ||
        'weekly_all' ||
        'current_week':
      return s.hilPaneWindowWeek;
    case 'daily' || 'day' || 'one_day' || '1d' || '1_day':
      return s.hilPaneWindowDay;
    case 'monthly' || 'month':
      return s.hilPaneWindowMonth;
    case 'overage' || 'extra' || 'extra_usage':
      return s.hilPaneWindowExtra;
  }
  final model = RegExp(
    r'^(?:seven_day|weekly|week)_([a-z0-9_]+)$',
  ).firstMatch(k);
  if (model != null) return s.hilPaneWindowWeekOf(_readable(model.group(1)!));
  final hours = RegExp(r'^(\d+)_?h(?:our|ours)?$').firstMatch(k);
  if (hours != null) return s.hilPaneWindowHours(int.parse(hours.group(1)!));
  final days = RegExp(r'^(\d+)_?d(?:ay|ays)?$').firstMatch(k);
  if (days != null) return s.hilPaneWindowDays(int.parse(days.group(1)!));
  return _readable(k);
}

/// `burst_limit` → «Burst limit».
String _readable(String key) {
  final words = key.split('_').where((w) => w.isNotEmpty).join(' ');
  if (words.isEmpty) return key;
  return words[0].toUpperCase() + words.substring(1);
}

/// The windows with the most used first (the one about to run out leads);
/// windows without a percentage go last.
List<AgentUsageWindow> workUsageWindowsByUse(List<AgentUsageWindow> windows) =>
    [...windows]
      ..sort((a, b) => (b.usedPercent ?? -1).compareTo(a.usedPercent ?? -1));

/// When [resetsAt] (seconds since the epoch) comes: «en 2 h», «en 45 min»
/// within a day; the date and time after that; said in the past when it
/// already went (the percentage is then from before the reset).
String workUsageResetText(BuildContext context, double resetsAt, DateTime now) {
  final s = Strings.of(context);
  final at = DateTime.fromMillisecondsSinceEpoch(
    (resetsAt * 1000).round(),
  ).toLocal();
  final left = at.difference(now);
  if (left.isNegative) return s.hilPaneResetSince(_date(context, at));
  if (left < const Duration(days: 1)) {
    final minutes = (left.inSeconds / 60).ceil();
    final h = minutes ~/ 60;
    final m = minutes % 60;
    final time = h == 0
        ? '$m min'
        : m == 0
        ? '$h h'
        : '$h h $m min';
    return s.hilPaneResetsIn(time);
  }
  return s.hilPaneResetsOn(_date(context, at));
}

String _date(BuildContext context, DateTime at) {
  final l = MaterialLocalizations.of(context);
  return '${l.formatShortMonthDay(at)} '
      '${l.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';
}

/// How long a window lasts, by its key, when the key says it (`five_hour`,
/// `seven_day…`, `daily`, `<n>_hour`, `<n>_day`); null for any other (a
/// month is not one length).
Duration? workUsageWindowLength(String key) {
  final k = key.trim().toLowerCase().replaceAll('-', '_');
  switch (k) {
    case 'five_hour' || '5h' || '5_hour' || 'session' || 'current_session':
      return const Duration(hours: 5);
    case 'daily' || 'day' || 'one_day' || '1d' || '1_day':
      return const Duration(days: 1);
  }
  if (RegExp(
    r'^(?:seven_day|7d|7_day|week|weekly|current_week)(?:_.*)?$',
  ).hasMatch(k)) {
    return const Duration(days: 7);
  }
  final hours = RegExp(r'^(\d+)_?h(?:our|ours)?$').firstMatch(k);
  if (hours != null) return Duration(hours: int.parse(hours.group(1)!));
  final days = RegExp(r'^(\d+)_?d(?:ay|ays)?$').firstMatch(k);
  if (days != null) return Duration(days: int.parse(days.group(1)!));
  return null;
}

/// Whether the use of a window keeps up with its time: true when less than
/// the share of the window gone by is used, false when more, null when it
/// cannot be told (no percentage, no reset ahead, a window of no known
/// length).
bool? workUsageOnPace(AgentUsageWindow window, DateTime now) {
  final used = window.usedPercent;
  final resetsAt = window.resetsAt;
  final length = workUsageWindowLength(window.name);
  if (used == null || resetsAt == null || length == null) return null;
  final at = DateTime.fromMillisecondsSinceEpoch((resetsAt * 1000).round());
  final left = at.difference(now);
  if (left.isNegative || left > length) return null;
  final gone = 1 - left.inSeconds / length.inSeconds;
  return used <= gone * 100;
}

/// The window's name on its card: «5 horas», «Semana», …
String _cardName(Strings s, String key) {
  final k = key.trim().toLowerCase().replaceAll('-', '_');
  if (workUsageWindowLength(k) == const Duration(hours: 5) &&
      !RegExp(r'^\d').hasMatch(k)) {
    return s.hilTabWindow5h;
  }
  return workUsageWindowName(s, key);
}

String _time(BuildContext context, DateTime at) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(at),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

/// «en 3 h 12 min» within a day, «el vie 21:00» after; said in the past
/// when it already went (the percentage is then from before the reset).
String workUsageResetShort(
  BuildContext context,
  double resetsAt,
  DateTime now,
) {
  final s = Strings.of(context);
  final at = DateTime.fromMillisecondsSinceEpoch(
    (resetsAt * 1000).round(),
  ).toLocal();
  final left = at.difference(now);
  if (left.isNegative) return s.hilPaneResetSince(_date(context, at));
  if (left < const Duration(days: 1)) {
    final minutes = (left.inSeconds / 60).ceil();
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return s.hilTabResetIn(
      h == 0
          ? '$m min'
          : m == 0
          ? '$h h'
          : '$h h $m min',
    );
  }
  String day;
  try {
    day = DateFormat.E(
      Localizations.localeOf(context).toLanguageTag(),
    ).format(at).replaceAll('.', '');
  } on Object {
    day = MaterialLocalizations.of(context).formatShortMonthDay(at);
  }
  return s.hilTabResetOn(day, _time(context, at));
}

/// What is left of each window of one agent (mock 09): its name and when
/// it renews, «62 % te queda» large, a bar of what is left and one
/// sentence: when it renews (a window that renews within a day) or whether
/// the use keeps up with the time (only when that can be told).
class WorkLimitCard extends StatelessWidget {
  const WorkLimitCard({
    required this.windows,
    required this.now,
    required this.keyOf,
    super.key,
  });

  final List<AgentUsageWindow> windows;
  final DateTime now;
  final String Function(AgentUsageWindow window) keyOf;

  @override
  Widget build(BuildContext context) {
    // R10 (v30, «el mismo lenguaje visual que el chat de Hermes»): the
    // windows are rows of Hermes's own group, its surface and its inset
    // dividers, not a box of its own with full-width lines.
    return HermesListGroup(
      key: const ValueKey('work-limit-card'),
      children: [
        for (final window in workUsageWindowsByUse(windows))
          _window(context, window),
      ],
    );
  }

  Widget _window(BuildContext context, AgentUsageWindow window) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final used = window.usedPercent;
    final resetsAt = window.resetsAt;
    final left = used == null ? null : (100 - used).clamp(0, 100).round();
    final warn = used != null && used >= workUsageWarnPercent;
    final fill = warn
        ? colors.warning
        : (left ?? 0) >= 75
        ? colors.success
        : colors.accent;
    String? sentence;
    if (resetsAt != null) {
      final at = DateTime.fromMillisecondsSinceEpoch(
        (resetsAt * 1000).round(),
      ).toLocal();
      final ahead = at.difference(now);
      if (!ahead.isNegative && ahead < const Duration(days: 1)) {
        sentence = s.hilTabRenewsAt(_time(context, at));
      }
    }
    sentence ??= switch (workUsageOnPace(window, now)) {
      true => s.hilTabPaceGood,
      false => s.hilTabPaceFast,
      null => null,
    };
    final figureStyle = HermesType.display.copyWith(
      fontSize: HermesType.figureSize,
      fontWeight: FontWeight.w800,
      height: 1.1,
      color: colors.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final restStyle = HermesType.body.copyWith(
      fontWeight: FontWeight.w700,
      color: colors.textSecondary,
    );
    Widget leftLine() {
      if (left == null) {
        return Text(
          s.hilPaneNoData,
          style: HermesType.body.copyWith(color: colors.textSecondary),
        );
      }
      // «62 % te queda» is one sentence in every language; only the figure
      // is drawn large, wherever the language puts it.
      final whole = s.hilTabLeftOf(left);
      final figure = s.hilPanePercent(left);
      final at = whole.indexOf(figure);
      return Text.rich(
        at < 0
            ? TextSpan(text: whole, style: restStyle)
            : TextSpan(
                children: [
                  if (at > 0)
                    TextSpan(text: whole.substring(0, at), style: restStyle),
                  TextSpan(text: figure, style: figureStyle),
                  if (at + figure.length < whole.length)
                    TextSpan(
                      text: whole.substring(at + figure.length),
                      style: restStyle,
                    ),
                ],
              ),
        key: const ValueKey('p-usage-window-left'),
      );
    }

    return Padding(
      key: ValueKey(keyOf(window)),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        HermesSpace.rowH,
        HermesSpace.x4,
        HermesSpace.rowH,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  _cardName(s, window.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: HermesType.body.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              if (resetsAt != null) ...[
                const SizedBox(width: HermesSpace.x2),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(
                    '↻ ${workUsageResetShort(context, resetsAt, now)}',
                    key: const ValueKey('p-usage-window-reset'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: HermesType.support.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: HermesSpace.x2),
          Row(
            children: [
              if (warn) ...[
                Icon(
                  HIcons.warning_amber_rounded,
                  size: 18,
                  color: colors.warning,
                  semanticLabel: s.hilPaneNearLimit,
                ),
                const SizedBox(width: HermesSpace.x1),
              ],
              Expanded(child: leftLine()),
            ],
          ),
          if (left != null) ...[
            const SizedBox(height: HermesSpace.x2),
            ClipRRect(
              borderRadius: BorderRadius.circular(HermesRadius.tag),
              child: LinearProgressIndicator(
                key: const ValueKey('p-usage-window-bar'),
                value: left / 100,
                minHeight: 10,
                color: fill,
                // The track a shade over the card, as the mock's.
                backgroundColor: colors.textPrimary.withValues(alpha: 0.08),
              ),
            ),
          ],
          if (sentence != null) ...[
            const SizedBox(height: HermesSpace.x2),
            Text(
              sentence,
              key: const ValueKey('p-usage-window-sentence'),
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// The two tabs of «Uso».
enum WorkUsageTab { limits, tokens }

class WorkUsageView extends StatefulWidget {
  const WorkUsageView({
    required this.scope,
    this.initialTab = WorkUsageTab.limits,
    super.key,
  });

  final WorkScope scope;
  final WorkUsageTab initialTab;

  @override
  State<WorkUsageView> createState() => _WorkUsageViewState();
}

class _WorkUsageViewState extends State<WorkUsageView> {
  List<AgentUsage>? _usage;
  List<AgentUsageNode> _tree = const [];

  /// The same sums by agent and Console Code account (§10.20).
  List<AgentUsage> _accounts = const [];
  bool _partial = false;
  Object? _error;
  late WorkUsageTab _tab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final work = widget.scope.controller.workId;
      final feed = widget.scope.feed;
      final tree = feed.supports(WorkFeature.helpers);
      // The whole answer (tree, accounts) when the server has either.
      final whole = tree || feed.supports(WorkFeature.accounts);
      final usage = await feed.run(
        (client) => whole
            ? client.usageTree(work: work, tree: tree)
            : client
                  .usage(work: work)
                  .then((agents) => WorkUsage(agents: agents)),
      );
      if (mounted) {
        setState(() {
          _usage = usage.agents;
          _tree = usage.tree;
          _accounts = feed.supports(WorkFeature.accounts)
              ? usage.accounts
              : const [];
          _partial = usage.partial || usage.tree.any((n) => n.subtreePartial);
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final usage = _usage;
    final error = _error;
    final note = HermesType.support.copyWith(color: colors.textSecondary);
    if (usage == null) {
      if (error == null) return const WorkLoading();
      return ListView(
        key: const ValueKey('work-usage-error'),
        padding: HermesPaneScale.page,
        children: [
          WorkErrorLine(
            message: AgentsTexts.of(context).error(error),
            retryLabel: s.commonRetry,
            onRetry: _load,
          ),
        ],
      );
    }
    final work = widget.scope.work;
    final now = debugWorkUsageNow?.call() ?? DateTime.now();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('work-usage'),
        padding: HermesPaneScale.page,
        children: [
          WorkSegmented<WorkUsageTab>(
            key: const ValueKey('work-usage-tabs'),
            value: _tab,
            onChanged: (tab) => setState(() => _tab = tab),
            segments: [
              HermesSegment(
                key: const ValueKey('work-usage-tab-limits'),
                value: WorkUsageTab.limits,
                label: s.hilTabLimits,
              ),
              HermesSegment(
                key: const ValueKey('work-usage-tab-tokens'),
                value: WorkUsageTab.tokens,
                label: s.hilTabTokens,
              ),
            ],
          ),
          const SizedBox(height: HermesPaneScale.gap),
          if (usage.isEmpty)
            Text(s.hilUsageEmpty, style: note)
          else if (_tab == WorkUsageTab.limits)
            ..._limits(context, usage, now)
          else
            ..._tokens(context, usage, work),
        ],
      ),
    );
  }

  /// One agent's name, its mark and, at the right, whose account its
  /// windows are (the slot of the mock's «Suscripción»: the plan's name is
  /// not published).
  Widget _who(BuildContext context, String agent, {String? right, Key? key}) {
    final colors = Theme.of(context).hermes;
    final feed = widget.scope.feed;
    final name = feed.agentLabel(agent);
    return ConstrainedBox(
      key: key,
      constraints: const BoxConstraints(minHeight: HermesSpace.x8 + 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
        child: Row(
          children: [
            AgentMark(
              agent: agent,
              mark: feed.agentOf(agent)?.mark ?? '',
              label: name,
              size: 24,
            ),
            const SizedBox(width: HermesSpace.x3),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: HermesType.body.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
            ),
            if (right != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(
                  right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: HermesType.support.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// «Límites»: each agent's windows, by account when the server splits
  /// them (§10.20), never twice; an agent without any, one line.
  List<Widget> _limits(
    BuildContext context,
    List<AgentUsage> usage,
    DateTime now,
  ) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final out = <Widget>[];
    final quiet = <AgentUsage>[];
    for (final agent in usage) {
      final byAccount = [
        for (final row in _accounts)
          if (row.agent == agent.agent &&
              row.reported &&
              row.windows.isNotEmpty)
            row,
      ];
      final sources = byAccount.isNotEmpty
          ? byAccount
          : [if (agent.reported && agent.windows.isNotEmpty) agent];
      if (sources.isEmpty) {
        quiet.add(agent);
        continue;
      }
      for (final row in sources) {
        final tag = byAccount.isEmpty
            ? row.agent
            : '${row.agent}-${row.account ?? workDefaultAccount}';
        if (out.isNotEmpty) out.add(const SizedBox(height: HermesSpace.x3));
        out
          ..add(
            _who(
              context,
              row.agent,
              key: ValueKey('work-usage-limits-$tag'),
              right: byAccount.isEmpty
                  ? null
                  : workAccountLabel(s, row.account),
            ),
          )
          ..add(const SizedBox(height: HermesSpace.x2))
          ..add(
            WorkLimitCard(
              windows: row.windows,
              now: now,
              keyOf: (window) => 'p-usage-window-$tag-${window.name}',
            ),
          );
      }
    }
    if (quiet.isNotEmpty && out.isNotEmpty) {
      out.add(const SizedBox(height: HermesSpace.x3));
    }
    for (final agent in quiet) {
      out.add(
        _who(
          context,
          agent.agent,
          key: ValueKey('work-usage-${agent.agent}'),
          right: s.hilTabNoLimits,
        ),
      );
    }
    if (out.isEmpty) {
      out.add(
        Text(
          s.hilTabNoLimits,
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
      );
    }
    return out;
  }

  /// «Tokens»: each agent's total and its split, the account and helper
  /// sums when the server gives them, «Consumo de Atlas» and a note.
  List<Widget> _tokens(
    BuildContext context,
    List<AgentUsage> usage,
    Work? work,
  ) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.scope.feed;
    final profile = work?.createdBy.profile;
    String count(int? value) =>
        value == null ? s.hilUsageUnpublished : formatCompactCount(value);
    final rows = <Widget>[];
    for (final agent in usage) {
      final name = feed.agentLabel(agent.agent);
      final mark = AgentMark(
        agent: agent.agent,
        mark: feed.agentOf(agent.agent)?.mark ?? '',
        label: name,
        size: 22,
      );
      if (!agent.reported) {
        rows.add(
          HermesListRow(
            key: ValueKey('work-usage-${agent.agent}'),
            leading: mark,
            title: name,
            muted: true,
            value: s.hilTabNotPublished,
          ),
        );
        continue;
      }
      final input = agent.inputTokens;
      final output = agent.outputTokens;
      final total = input == null || output == null ? null : input + output;
      rows
        ..add(
          ConstrainedBox(
            key: ValueKey('work-usage-${agent.agent}'),
            constraints: const BoxConstraints(minHeight: HermesSpace.rowMin),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HermesSpace.rowH,
                vertical: HermesSpace.rowV,
              ),
              child: Row(
                children: [
                  mark,
                  const SizedBox(width: HermesSpace.rowIconGap),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.body.copyWith(
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    total == null ? s.hilTabNotPublished : count(total),
                    key: ValueKey('work-usage-total-${agent.agent}'),
                    style: HermesType.body.copyWith(
                      fontWeight: FontWeight.w800,
                      color: total == null
                          ? colors.textSecondary
                          : colors.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        )
        ..add(
          HermesListRow(
            key: ValueKey('work-usage-split-${agent.agent}'),
            title: s.hilTabTokensSplit,
            muted: true,
            value: [
              count(input),
              count(output),
              count(agent.cachedTokens),
            ].join(' · '),
          ),
        );
      if (agent.costUsd case final cost?) {
        rows.add(
          HermesListRow(
            title: s.hilUsageCost,
            muted: true,
            value: formatUsageCost(cost),
          ),
        );
      }
    }
    final costHidden = usage.any((a) => a.reported && a.costUsd == null);
    return [
      HermesListGroup(key: const ValueKey('work-usage-tokens'), children: rows),
      if (_accounts.isNotEmpty) ..._accountsSection(context),
      if (_tree.isNotEmpty && work != null) _treeSection(context, work),
      if (work != null && work.createdBy.isBot && profile != null) ...[
        const SizedBox(height: HermesPaneScale.gap),
        HermesListGroup(
          children: [
            HermesListRow(
              key: const ValueKey('work-usage-bot'),
              title: s.hilUsageBot(WorkTexts.botName(work)),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => UsageAnalyticsScreen(
                    connection: widget.scope.connection,
                    profile: profile,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x1,
          HermesSpace.x3,
          HermesSpace.x1,
          0,
        ),
        child: Text(
          costHidden ? s.hilTabCostNote : s.hilTabTokensNote,
          key: const ValueKey('work-usage-note'),
          style: HermesType.support.copyWith(color: colors.textSecondary),
        ),
      ),
    ];
  }

  /// «Por cuenta» (§10.20): one row per agent and account; a null account is
  /// the dashboard's own sign-in. What was not published stays unknown (its
  /// windows are in «Límites»).
  List<Widget> _accountsSection(BuildContext context) {
    final s = Strings.of(context);
    final feed = widget.scope.feed;
    String count(int? value) =>
        value == null ? s.hilUsageUnpublished : formatCompactCount(value);
    return [
      HermesSectionHeader(s.hilAByAccount),
      HermesListGroup(
        key: const ValueKey('work-usage-accounts'),
        children: [
          for (final row in _accounts)
            HermesListRow(
              key: ValueKey(
                'work-usage-account-${row.agent}-'
                '${row.account ?? workDefaultAccount}',
              ),
              leading: AgentMark(
                agent: row.agent,
                mark: feed.agentOf(row.agent)?.mark ?? '',
                label: feed.agentLabel(row.agent),
                size: 28,
              ),
              title:
                  '${feed.agentLabel(row.agent)} · '
                  '${workAccountLabel(s, row.account)}',
              subtitle: row.reported
                  ? [
                      s.hilHUsageInOut(
                        count(row.inputTokens),
                        count(row.outputTokens),
                      ),
                      if (row.costUsd != null) formatUsageCost(row.costUsd!),
                    ].join(' · ')
                  : s.hilUsageNone,
              value: s.hilUsageSessions(row.sessions),
            ),
        ],
      ),
    ];
  }

  /// Each agent of the team, then its helpers under it (mock f20).
  Widget _treeSection(BuildContext context, Work work) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final feed = widget.scope.feed;
    final t = WorkTexts.of(context);
    final rows = <({AgentUsageNode node, int level, String name})>[];
    final placed = <AgentUsageNode>{};
    for (final team in _tree.where((n) => n.subagentId == null)) {
      final session = team.session;
      final agent = work.agentForSession(session);
      rows.add((
        node: team,
        level: 0,
        name: agent == null
            ? feed.agentLabel(team.agent)
            : '${t.agentName(agent, feed.agentLabel)} · ${t.role(agent.role)}',
      ));
      placed.add(team);
      if (session == null) continue;
      for (final entry in workHelperTree(work.subagents, session)) {
        final node = _tree
            .where((n) => n.subagentId == entry.sub.id)
            .firstOrNull;
        if (node == null) continue;
        rows.add((
          node: node,
          level: entry.level + 1,
          name: workHelperTitle(s, entry.sub),
        ));
        placed.add(node);
      }
    }
    // Helpers the thread no longer lists (older than the ones it keeps).
    for (final node in _tree) {
      if (placed.contains(node)) continue;
      rows.add((node: node, level: 1, name: feed.agentLabel(node.agent)));
    }
    String count(int? value) =>
        value == null ? s.hilUsageUnpublished : formatCompactCount(value);
    String own(AgentUsageNode node) =>
        node.inputTokens == null &&
            node.outputTokens == null &&
            node.totalTokens != null
        ? s.hilHUsageTotal(count(node.totalTokens))
        : s.hilHUsageInOut(count(node.inputTokens), count(node.outputTokens));
    final secondary = HermesType.support.copyWith(color: colors.textSecondary);
    return Column(
      key: const ValueKey('work-usage-tree'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HermesSectionHeader(s.hilHUsageTree),
        HermesListGroup(
          dividerIndent: HermesSpace.rowDividerIndent,
          children: [
            for (final row in rows)
              Padding(
                key: ValueKey(
                  'work-usage-node-${row.node.subagentId ?? row.node.session}',
                ),
                // A helper sits under its agent.
                padding: EdgeInsetsDirectional.only(
                  start: HermesSpace.x4 * row.level,
                ),
                child: HermesListRow(
                  leading: AgentMark(
                    agent: row.node.agent,
                    mark: feed.agentOf(row.node.agent)?.mark ?? '',
                    label: feed.agentLabel(row.node.agent),
                    size: 22,
                  ),
                  title: row.name,
                  // One short line (S2 j): a node that publishes nothing
                  // says only that; one not added up says only that, its
                  // total at the right; else its tokens, its cost and, for
                  // an agent with helpers, the sum of its branch.
                  subtitle: !row.node.reported
                      ? s.hilUsageNone
                      : !row.node.counted
                      ? s.hilHUsageNotCounted
                      : [
                          own(row.node),
                          if (row.node.costUsd != null)
                            formatUsageCost(row.node.costUsd!),
                          if (row.level == 0 &&
                              rows.any(
                                (r) =>
                                    r.level > 0 &&
                                    r.node.rootSession == row.node.session,
                              ))
                            s.hilHUsageBranch(
                              count(row.node.subtreeInputTokens),
                              count(row.node.subtreeOutputTokens),
                            ),
                        ].join(' · '),
                  // Its total alone, short: the line says why it is apart.
                  value: row.node.reported && !row.node.counted
                      ? count(
                          row.node.totalTokens ??
                              (row.node.inputTokens == null &&
                                      row.node.outputTokens == null
                                  ? null
                                  : (row.node.inputTokens ?? 0) +
                                        (row.node.outputTokens ?? 0)),
                        )
                      : null,
                ),
              ),
            if (_partial)
              Padding(
                key: const ValueKey('work-usage-partial'),
                padding: const EdgeInsets.all(HermesPaneScale.cardPadding),
                child: Text(s.hilHUsagePartial, style: secondary),
              ),
          ],
        ),
      ],
    );
  }
}
