// Settings › Agents as a wall of logos (R1; v22 option A, chosen by the
// owner: NOTAS-v22.md, v22a-todos.png):
//
//   ● 5 listos · ● 1 necesita atención · ○ 5 sin instalar
//      [logo]        [logo]        [logo]
//   ● Claude Code   ● Codex     ● OpenCode
//
// Three a row, each logo at 48 with no box, its state dot and its name
// under it. Ready first, then those that need attention, then the ones not
// installed, faded to 38 %. A tap opens the agent's detail, where its
// switch and its commands are ([AgentDetailHeader] over the card). Only the
// agents the server lists are drawn: none is added here.
library;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../design/hicons.dart';
import '../../design/tokens.dart' show HermesSpace, HermesType;
import '../../theme/app_theme.dart';
import '../console_agents_models.dart';
import 'work/work_widgets.dart' show AgentMark;

/// The wall's sizes (v22a): logo 48, name 13.5, three a row, faded 38 %.
abstract final class AgentsWallSizes {
  static const double logo = 48;
  static const double name = 13.5;
  static const int columns = 3;
  static const double faded = 0.38;
  static const double dot = 7;
  static const double radius = 16;
}

/// Where an agent stands on the wall.
enum AgentWallState { ready, attention, missing }

AgentWallState agentWallState(ConsoleAgent agent) {
  if (!agent.detected) return AgentWallState.missing;
  return agent.usable ? AgentWallState.ready : AgentWallState.attention;
}

/// [agents] in the wall's order: ready, attention, not installed; the
/// server's order within each.
List<ConsoleAgent> agentWallOrder(List<ConsoleAgent> agents) => [
  for (final state in AgentWallState.values)
    for (final agent in agents)
      if (agentWallState(agent) == state) agent,
];

/// The dot of a state: green, amber, or a hollow ring.
class AgentWallDot extends StatelessWidget {
  const AgentWallDot({required this.state, super.key});

  final AgentWallState state;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Container(
      width: AgentsWallSizes.dot,
      height: AgentsWallSizes.dot,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: switch (state) {
          AgentWallState.ready => colors.success,
          AgentWallState.attention => colors.warning,
          AgentWallState.missing => null,
        },
        border: state == AgentWallState.missing
            ? Border.all(color: colors.textSecondary)
            : null,
      ),
    );
  }
}

/// «● 5 listos · ● 1 necesita atención · ○ 5 sin instalar».
class AgentsWallSummary extends StatelessWidget {
  const AgentsWallSummary({required this.agents, super.key});

  final List<ConsoleAgent> agents;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final counts = {for (final state in AgentWallState.values) state: 0};
    for (final agent in agents) {
      final state = agentWallState(agent);
      counts[state] = counts[state]! + 1;
    }
    final style = HermesType.support.copyWith(color: colors.textSecondary);
    return Padding(
      key: const ValueKey('agents-wall-summary'),
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x2),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: HermesSpace.x3,
        runSpacing: HermesSpace.x1,
        children: [
          for (final state in AgentWallState.values)
            if (counts[state]! > 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AgentWallDot(state: state),
                  const SizedBox(width: HermesSpace.x1 + 2),
                  Text(switch (state) {
                    AgentWallState.ready => s.agtWallReady(counts[state]!),
                    AgentWallState.attention => s.agtWallAttention(
                      counts[state]!,
                    ),
                    AgentWallState.missing => s.agtWallMissing(counts[state]!),
                  }, style: style),
                ],
              ),
        ],
      ),
    );
  }
}

/// The logos, three a row; [onOpen] opens an agent's detail.
class AgentsWall extends StatelessWidget {
  const AgentsWall({
    required this.agents,
    required this.stateOf,
    required this.onOpen,
    super.key,
  });

  final List<ConsoleAgent> agents;

  /// The state in words, for screen readers.
  final String Function(ConsoleAgent agent) stateOf;
  final ValueChanged<ConsoleAgent> onOpen;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth / AgentsWallSizes.columns;
      return Wrap(
        key: const ValueKey('agents-wall'),
        children: [
          for (final agent in agentWallOrder(agents))
            SizedBox(
              width: width,
              child: _Tile(
                agent: agent,
                state: stateOf(agent),
                onTap: () => onOpen(agent),
              ),
            ),
        ],
      );
    },
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.agent, required this.state, required this.onTap});

  final ConsoleAgent agent;
  final String state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final wall = agentWallState(agent);
    return Semantics(
      button: true,
      label: '${agent.displayName}, $state',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('agents-settings-agent-${agent.id}'),
        borderRadius: BorderRadius.circular(AgentsWallSizes.radius),
        onTap: onTap,
        child: Opacity(
          key: ValueKey('agents-wall-fade-${agent.id}'),
          opacity: wall == AgentWallState.missing ? AgentsWallSizes.faded : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x1,
              vertical: HermesSpace.x3,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AgentMark(
                  agent: agent.id,
                  mark: agent.mark,
                  label: agent.displayName,
                  size: AgentsWallSizes.logo,
                ),
                const SizedBox(height: HermesSpace.x2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AgentWallDot(state: wall),
                    const SizedBox(width: HermesSpace.x1 + 2),
                    Flexible(
                      child: Text(
                        agent.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AgentsWallSizes.name,
                          fontWeight: FontWeight.w700,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The head of an agent's detail: its logo, name and state, and ✕.
class AgentDetailHeader extends StatelessWidget {
  const AgentDetailHeader({
    required this.agent,
    required this.state,
    super.key,
  });

  final ConsoleAgent agent;
  final String state;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        HermesSpace.x4,
        HermesSpace.x3,
        HermesSpace.x1,
        HermesSpace.x1,
      ),
      child: Row(
        children: [
          AgentMark(
            agent: agent.id,
            mark: agent.mark,
            label: agent.displayName,
            size: 28,
          ),
          const SizedBox(width: HermesSpace.x3),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                agent.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: HermesType.title.copyWith(color: colors.textPrimary),
              ),
            ),
          ),
          AgentWallDot(state: agentWallState(agent)),
          const SizedBox(width: HermesSpace.x1 + 2),
          // A long state («Versión no compatible») gives way, never the ✕
          // (agents_settings_screen_test: 21 dp over).
          Flexible(
            child: Text(
              state,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ),
          IconButton(
            key: const ValueKey('agents-detail-close'),
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(HIcons.close_rounded),
          ),
        ],
      ),
    );
  }
}
