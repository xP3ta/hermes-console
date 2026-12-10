// «Open parent» in a helper's own chat (L5, the owner 04-dic, as T3's child
// thread): the way back to the chat of the agent that asked for it. It sits
// at the top of the transcript (the header is another lane's). When that
// chat is already under this one it is returned to; else it is opened, so
// the stack never grows parent → child → parent.
library;

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesRadius, HermesSpace, HermesType;
import '../../../navigation/unsaved_work_guard.dart';
import '../../../theme/app_theme.dart';
import '../../console_agents_work_models.dart';
import 'work_scope.dart';
import 'work_texts.dart';

/// The routes of the agents' chats on screen, by thread and session: the
/// newest of each, so «Open parent» can go back to it.
abstract final class WorkAgentRoutes {
  static final Map<String, Route<Object?>> _routes = {};

  static String _key(String workId, String session) => '$workId:$session';

  /// [route] shows the chat of [session] in thread [workId].
  static void add(String workId, String session, Route<Object?> route) =>
      _routes[_key(workId, session)] = route;

  /// [route] is gone (only if it is still the one kept).
  static void remove(String workId, String session, Route<Object?> route) {
    final key = _key(workId, session);
    if (identical(_routes[key], route)) _routes.remove(key);
  }

  /// The chat of [session] under the current route of [navigator], if any.
  static Route<Object?>? below(
    NavigatorState navigator,
    String workId,
    String session,
  ) {
    final route = _routes[_key(workId, session)];
    if (route == null || !route.isActive || route.isCurrent) return null;
    return route.navigator == navigator ? route : null;
  }
}

/// The agent that asked for [agent], when [agent] is a helper with its own
/// chat whose parent is an agent of [work]; null otherwise (a team agent
/// is nobody's child here).
WorkAgent? workParentAgent(Work work, WorkAgent? agent) {
  if (agent == null || !agent.isHelper) return null;
  final parent = agent.parent;
  if (parent == null || parent == agent.session) return null;
  final found = work.agentForSession(parent);
  return found?.session == null ? null : found;
}

/// Back to the chat of [parent]: returned to when it is under this one,
/// else opened.
void openWorkParent(BuildContext context, WorkScope scope, String parent) {
  final navigator = Navigator.of(context);
  final below = WorkAgentRoutes.below(
    navigator,
    scope.controller.workId,
    parent,
  );
  if (below != null) {
    // Popping back closes this helper's chat (and any route above the
    // parent's): its unsaved work asks first, as every bulk way out. After
    // the answer the parent's chat may be gone: then nothing is popped.
    UnsavedWorkGuard.leave(navigator, () {
      if (below.isActive) navigator.popUntil((route) => route == below);
    });
    return;
  }
  scope.openAgent(context, parent);
}

/// «↑ Chat padre · Claude Code», the first row of a helper's transcript.
class WorkOpenParent extends StatelessWidget {
  const WorkOpenParent({
    required this.scope,
    required this.parent,
    super.key,
  });

  final WorkScope scope;
  final WorkAgent parent;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final name = WorkTexts.of(context).agentName(parent, scope.feed.agentLabel);
    return Align(
      key: const ValueKey('work-open-parent-row'),
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        button: true,
        label: '${s.l5OpenParent}, $name',
        excludeSemantics: true,
        child: InkWell(
          key: const ValueKey('work-open-parent'),
          borderRadius: BorderRadius.circular(HermesRadius.control),
          onTap: () => openWorkParent(context, scope, parent.session!),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: HermesSpace.tap,
              minWidth: HermesSpace.tap,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x1),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    HIcons.arrow_upward_rounded,
                    size: HermesSpace.x4,
                    color: colors.accent,
                  ),
                  const SizedBox(width: HermesSpace.x2),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: s.l5OpenParent,
                            style: TextStyle(
                              color: colors.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          TextSpan(
                            text: ' · $name',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HermesType.support,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
