// «Modelo y sesión» for one agent of a thread (console 1.5): the chat's own
// sheet, from a long press on the agent's name or from the thread's ⋯.
//
// What the plugin allows today (upstream limit):
// - The model: `session.set_model` (ConsoleAgentsClient.setModel), honoured
//   only by the agents that publish their choices in `session.models`
//   (Claude Code). With those choices the sheet lists them and a pick
//   switches the model; without them it only names the model.
// - The reasoning effort: no RPC changes it, and few plugins publish it
//   (`WorkAgent.effort`). The sheet shows it and never changes it.
// - Fast mode and favourites belong to Hermes's own catalog: off here.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/desktop_session_config.dart';
import '../../../models/model_provider.dart';
import '../../../widgets/session_model_sheet.dart';
import '../../../widgets/status_pill_sheet.dart';
import '../../agent_thread_controller.dart';
import 'work_actions.dart' show showWorkError;
import 'work_scope.dart';

/// Opens «Modelo y sesión» for [session], an agent of [scope]'s thread.
/// The thread's ⋯ and the agent's header both open it.
Future<void> showWorkModelSession(
  BuildContext context,
  WorkScope scope,
  String session,
) {
  return showStatusPillSheet<void>(
    context: context,
    surfaceKey: const ValueKey('work-model-session'),
    title: Strings.of(context).chaModelSheetTitle,
    scrollBody: false,
    maxHeightFactor: 0.9,
    builder: (ctx) => ListenableBuilder(
      // The thread's own `session.info` and `session.models` keep it current.
      listenable: Listenable.merge([
        scope.controller,
        ?scope.controller.threadFor(session),
      ]),
      builder: (ctx, _) => _sheet(ctx, scope, session),
    ),
  );
}

Widget _sheet(BuildContext context, WorkScope scope, String session) {
  final agent = scope.work?.agentForSession(session);
  final thread = scope.controller.threadFor(session);
  final running = thread?.session.model ?? '';
  final model = running.isNotEmpty ? running : agent?.model;
  final options = thread?.models ?? const [];
  final labels = {
    for (final option in options)
      option.id: option.label.isNotEmpty ? option.label : option.id,
  };
  final slug = agent?.agent ?? thread?.session.agent ?? '';
  // Only an agent that lists its models takes `session.set_model`.
  final canPick = thread != null && options.isNotEmpty && !scope.readOnly;
  final providers = [
    if (options.isNotEmpty)
      ModelProvider(
        slug: slug,
        name: scope.feed.agentLabel(slug),
        isCurrent: true,
        authenticated: true,
        authType: '',
        oauthProviderId: '',
        keyEnv: '',
        warning: '',
        models: [for (final option in options) option.id],
      ),
  ];
  bool selected(String id) =>
      id == model || (labels[id] != null && labels[id] == model);
  final effort = agent?.effort;
  return SessionModelSheetBody(
    key: const ValueKey('work-model-session-body'),
    currentModel: model == null || model.isEmpty
        ? null
        : (modelId: model, providerSlug: providers.isEmpty ? null : slug),
    providers: providers,
    isSelected: (_, id) => selected(id),
    isSelectedProvider: (s) => s == slug,
    cardInfo: (_, _) =>
        SessionModelCardInfo(usable: canPick, reasoning: null, fast: null),
    modelLabel: (id) => labels[id] ?? id,
    onPick: canPick ? (_, id) => unawaited(_pick(context, thread, id)) : null,
    // No RPC changes the effort of an agent of a thread: shown, not set.
    reasoning: effort == null
        ? null
        : DesktopReasoningEffort.values.asNameMap()[effort],
    reasoningSupported: effort != null,
    onReasoning: null,
    fastMode: null,
    fastSupported: false,
    onFastMode: null,
  );
}

Future<void> _pick(
  BuildContext context,
  AgentThreadController thread,
  String model,
) async {
  await thread.setModel(model);
  final error = thread.lastError;
  if (error != null && context.mounted) {
    thread.clearError();
    showWorkError(context, error);
  }
}
