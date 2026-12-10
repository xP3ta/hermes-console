// What a Hilo says, composed from the data the service sends (PROTOCOL §10.3,
// §10.5): the status line of a row, the steps and «Paso N de M · …». Nothing
// is guessed: without a published task there is no task, and there are no
// percentages.
library;

import 'package:flutter/widgets.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../utils/relative_time.dart';
import '../../console_agents_models.dart' show AgentPermissions;
import '../../console_agents_work_models.dart';

/// How a status line is drawn. Amber is only for what waits on the owner;
/// red only for what is broken with nothing to answer.
enum WorkTone { plain, live, attention, ready, error }

typedef WorkStatusLine = ({String text, WorkTone tone});

/// The name of an agent id (`agents.list`), when it is known.
typedef AgentNameOf = String Function(String agent);

final class WorkTexts {
  const WorkTexts(this.s, {this.languageCode = 'es'});

  factory WorkTexts.of(BuildContext context) => WorkTexts(
    Strings.of(context),
    languageCode: Localizations.localeOf(context).languageCode,
  );

  final Strings s;
  final String languageCode;

  /// «20 s», «4 min», «1 h 5 min».
  String duration(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    if (value < 60) return s.hilSeconds(value);
    if (value < 3600) return s.hilMinutes(value ~/ 60);
    return s.hilHoursMinutes(value ~/ 3600, (value % 3600) ~/ 60);
  }

  /// «1:42», «1:02:07»: a running clock.
  static String clock(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    String two(int n) => n.toString().padLeft(2, '0');
    final h = value ~/ 3600;
    final m = (value % 3600) ~/ 60;
    final sec = value % 60;
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
  }

  /// Whole seconds from [start] (epoch seconds) to [end] or [now].
  static int? elapsed(double? start, {double? end, required DateTime now}) {
    if (start == null || start <= 0) return null;
    final until = end ?? now.millisecondsSinceEpoch / 1000;
    final seconds = (until - start).round();
    return seconds < 0 ? 0 : seconds;
  }

  String ago(double timestamp, DateTime now) =>
      relativeTime(timestamp, languageCode: languageCode, now: now);

  String agentName(WorkAgent? agent, AgentNameOf? nameOf) {
    if (agent == null) return '';
    if (agent.label.isNotEmpty) return agent.label;
    return nameOf?.call(agent.agent) ?? agent.agent;
  }

  /// The status of a row. [home] words it for the Home card («Programando ·
  /// 4 min», «Listo para guardar»); lists say it live («En vivo · Claude
  /// programa», «Sin guardar · ayer»).
  WorkStatusLine status(
    Work work, {
    required DateTime now,
    bool home = false,
    AgentNameOf? nameOf,
  }) {
    final attention = work.attention;
    // A proposal does not wait for the owner: the app starts it (29 nov).
    if (attention != null && attention.kind != WorkNeedKind.proposal) {
      return (text: needLabel(attention.kind), tone: WorkTone.attention);
    }
    final when = work.updatedAt > 0 ? ago(work.updatedAt, now) : '';
    String dated(String text) => when.isEmpty ? text : '$text · $when';
    switch (work.state) {
      case WorkState.proposed:
        return (text: s.hilStatusProposal, tone: WorkTone.plain);
      case WorkState.queued:
        return (text: s.hilStatusQueued, tone: WorkTone.plain);
      case WorkState.running || WorkState.reviewing:
        final reviewing = work.state == WorkState.reviewing;
        final verb = reviewing ? s.hilStatusReviewing : s.hilStatusCoding;
        final busy = work.busyAgent ?? (reviewing ? work.reviewer : work.coder);
        if (home) {
          final seconds = elapsed(_liveSince(work), now: now);
          return (
            text: seconds == null ? verb : '$verb · ${duration(seconds)}',
            tone: WorkTone.live,
          );
        }
        final name = agentName(busy, nameOf);
        if (name.isEmpty) return (text: verb, tone: WorkTone.live);
        return (
          text: reviewing
              ? s.hilStatusLiveReviewing(name)
              : s.hilStatusLiveCoding(name),
          tone: WorkTone.live,
        );
      case WorkState.done:
        if (work.changes?.unsaved ?? false) {
          return (
            text: home ? s.hilStatusReadyToSave : dated(s.hilStatusUnsaved),
            tone: WorkTone.ready,
          );
        }
        return (text: dated(s.hilStatusDone), tone: WorkTone.plain);
      case WorkState.failed:
        return (text: dated(s.hilStatusFailed), tone: WorkTone.error);
      case WorkState.stopped:
        return (text: dated(s.hilStatusStopped), tone: WorkTone.plain);
      case WorkState.undone:
        return (text: dated(s.hilStatusUndone), tone: WorkTone.plain);
      case WorkState.unknown:
        return (text: when, tone: WorkTone.plain);
    }
  }

  /// When the current step began: the stage that is `now`, else `current`.
  static double? _liveSince(Work work) {
    for (final stage in work.stages) {
      if (stage.state == WorkStageState.now && stage.startedAt != null) {
        return stage.startedAt;
      }
    }
    return work.current?.since;
  }

  String needLabel(WorkNeedKind kind) => switch (kind) {
    WorkNeedKind.approval => s.hilStatusPermission,
    WorkNeedKind.signedOut => s.hilStatusSignIn,
    WorkNeedKind.proposal => s.hilStatusProposal,
    WorkNeedKind.hostKey => s.hilStatusHostKey,
    WorkNeedKind.limit => s.hilStatusLimit,
    WorkNeedKind.unknown => s.hilStageWaiting,
  };

  String stageName(WorkStageKind kind) => switch (kind) {
    WorkStageKind.plan => s.hilStagePlan,
    WorkStageKind.code => s.hilStageCode,
    WorkStageKind.review => s.hilStageReview,
    WorkStageKind.save => s.hilStageSave,
    WorkStageKind.unknown => '',
  };

  /// Under a step: «Hecho · 20 s», «Ahora · 1:42», «Después»… [work] is
  /// the thread: the step that waits for the owner (save, `waiting_owner`)
  /// and any step of a finished thread say «Ahora» without a running clock
  /// (Android integration: «Ahora · 34:03» on a finished thread).
  String stageState(WorkStage stage, {required DateTime now, Work? work}) {
    switch (stage.state) {
      case WorkStageState.done:
        final seconds = elapsed(stage.startedAt, end: stage.endedAt, now: now);
        return stage.endedAt == null || seconds == null
            ? s.hilStageDone
            : '${s.hilStageDone} · ${duration(seconds)}';
      case WorkStageState.now:
        if (stage.kind == WorkStageKind.save ||
            (work != null && _waitsForOwner(work))) {
          return s.hilStageNow;
        }
        final seconds = elapsed(stage.startedAt, now: now);
        return seconds == null
            ? s.hilStageNow
            : '${s.hilStageNow} · ${clock(seconds)}';
      case WorkStageState.waiting:
        return s.hilStageWaiting;
      case WorkStageState.next:
        return stage.kind == WorkStageKind.save
            ? s.hilStageYouDecide
            : s.hilStageNext;
      case WorkStageState.failed:
        return s.hilStatusFailed;
      case WorkStageState.stopped:
        return s.hilStatusStopped;
      case WorkStageState.ended:
        return s.hilStatusDone;
      case WorkStageState.skipped:
        return s.hilStageSkipped;
    }
  }

  /// Nothing runs: the thread ended, or its step is the owner's.
  static bool _waitsForOwner(Work work) =>
      switch (work.state) {
        WorkState.done ||
        WorkState.failed ||
        WorkState.stopped ||
        WorkState.undone => true,
        _ => false,
      } ||
      work.current?.kind == WorkCurrentKind.waitingOwner;

  /// Who does a step: the bot or the agent's name, or «Tú».
  String stageBy(WorkStage stage, AgentNameOf? nameOf) {
    if (stage.byKind == 'owner') return s.hilYou;
    final label = stage.byLabel;
    if (label != null && label.isNotEmpty) return label;
    final id = stage.byId;
    if (id == null) return '';
    return stage.byKind == 'agent' ? nameOf?.call(id) ?? id : id;
  }

  /// What is happening now, in words. Empty when the service says nothing.
  String currentText(Work work, {AgentNameOf? nameOf}) {
    if (work.state == WorkState.proposed) return s.hilNowProposed;
    final current = work.current;
    if (current == null) return '';
    final agent = agentName(
      work.agentForSession(current.session) ?? work.busyAgent ?? work.coder,
      nameOf,
    );
    switch (current.kind) {
      case WorkCurrentKind.starting:
        return s.hilNowStarting(agent);
      case WorkCurrentKind.task:
        final task = current.task;
        return task == null || task.trim().isEmpty
            ? s.hilNowThinking(agent)
            : s.hilNowTask(agent, oneLine(task));
      case WorkCurrentKind.tool:
        return toolText(
          agent,
          current.toolName,
          current.toolDetail,
          stage: _stageKindAt(work, current.stage),
        );
      case WorkCurrentKind.thinking:
        return s.hilNowThinking(agent);
      case WorkCurrentKind.waitingApproval:
        return s.hilNowWaitingApproval(agent);
      case WorkCurrentKind.waitingOwner:
        return s.hilNowWaitingOwner;
      case WorkCurrentKind.helpers:
        // «Claude y 2 ayudantes trabajando» (§10.5): the count is the live one.
        final running = work.helpers.running;
        return running > 0
            ? s.hilHWorkingWith(agent, running)
            : s.hilNowThinking(agent);
      case WorkCurrentKind.queued:
        return s.hilNowQueued;
      case WorkCurrentKind.idle:
        // A plugin before 1.2.0-c32 said `idle` during a turn with nothing
        // to tell yet: the step's agent at work is not «En pausa» (H18).
        final busy = work.agentForSession(current.session);
        if (busy != null && busy.running) return s.hilNowThinking(agent);
        return s.hilNowIdle;
      case WorkCurrentKind.unknown:
        return '';
    }
  }

  /// What an agent's tool does, as a short human phrase for «Paso N de M ·
  /// …» (Fold, 29 nov): «está ejecutando una orden», «está leyendo
  /// README.md», «está editando archivos»… Never the raw command, a patch or
  /// a search pattern: those stay in «Ver detalle». A file is named only when
  /// it is one short file name. An unknown tool says what the step does
  /// («está programando»), never its slug.
  String toolText(
    String agent,
    String? name,
    String? detail, {
    WorkStageKind stage = WorkStageKind.unknown,
  }) {
    final tool = stepToolKey(name);
    if (_commands.contains(tool)) return s.hilStepRunning(agent);
    if (_searches.contains(tool)) return s.hilStepSearching(agent);
    if (_reads.contains(tool)) {
      final file = stepFileName(detail);
      return file == null
          ? s.hilStepReadingFiles(agent)
          : s.hilStepReadingFile(agent, file);
    }
    if (_edits.contains(tool)) {
      final file = stepFileName(detail);
      return file == null
          ? s.hilStepEditingFiles(agent)
          : s.hilStepEditingFile(agent, file);
    }
    if (_web.contains(tool) || tool.startsWith('browser')) {
      return s.hilStepWeb(agent);
    }
    if (_delegates.contains(tool)) return s.hilStepDelegating(agent);
    if (_plans.contains(tool)) return s.hilStepPlanning(agent);
    if (tool.isEmpty) return s.hilNowThinking(agent);
    return switch (stage) {
      WorkStageKind.plan => s.hilStepPlanning(agent),
      WorkStageKind.code => s.hilStepCoding(agent),
      WorkStageKind.review => s.hilStepReviewing(agent),
      _ => s.hilStepWorking(agent),
    };
  }

  /// `Bash` → `bash`, `MultiEdit` → `multiedit`, `mcp__fs__read_file` →
  /// `read_file`.
  static String stepToolKey(String? name) {
    var tool = (name ?? '').trim().toLowerCase();
    if (tool.startsWith('mcp__') || tool.startsWith('connectors__')) {
      tool = tool.split('__').last;
    }
    return tool;
  }

  /// The one short file name of a tool's [detail] (`README.md`,
  /// `/home/me/app/lib/main.dart:10-40` → `main.dart`), or null when the
  /// detail is anything else (a patch, a command, several paths).
  static String? stepFileName(String? detail) {
    var text = (detail ?? '').trim();
    if (text.isEmpty) return null;
    // A patch (`apply_patch`): the file it changes, when it is only one.
    final patched = RegExp(
      r'^\*\*\* (?:Update|Add|Delete) File: (\S+)\s*$',
      multiLine: true,
    ).allMatches(text).map((m) => m.group(1)!).toSet();
    if (patched.length == 1) {
      text = patched.single;
    } else if (patched.length > 1) {
      return null;
    }
    // One path and nothing else: no spaces, quotes or shell signs.
    if (!RegExp(r'^[\w./\\:+@~-]+$').hasMatch(text)) return null;
    text = text.replaceFirst(RegExp(r':\d+(?:-\d+)?$'), '');
    final slash = text.lastIndexOf(RegExp(r'[/\\]'));
    final base = slash < 0 ? text : text.substring(slash + 1);
    if (base.isEmpty || base.length > 32) return null;
    // A file name, not a folder or a word: «README.md», «Makefile».
    if (!RegExp(r'^[\w.+-]+$').hasMatch(base)) return null;
    if (!base.contains('.') && !_bareFiles.contains(base)) return null;
    return base;
  }

  static const _bareFiles = {
    'Makefile',
    'Dockerfile',
    'Gemfile',
    'Procfile',
    'Rakefile',
    'Justfile',
    'LICENSE',
  };

  /// What an agent does now, without its name («Ejecutando npm test»,
  /// «Leyendo README.md»): the third line of its card and of its row in
  /// «Agentes». Nothing is guessed: without a tool it is «Pensando».
  String activity(String? name, String? detail) {
    final tool = (name ?? '').toLowerCase();
    if (detail != null && detail.isNotEmpty) {
      if (_activityCommands.contains(tool)) return s.hilPRunning(detail);
      if (_activityReads.contains(tool)) return s.hilPReading(detail);
      if (_activityEdits.contains(tool)) return s.hilPEditing(detail);
    }
    if (name == null || name.isEmpty) return s.hilPThinking;
    return s.hilPUsing(name);
  }

  // [activity] (the Agentes sheet) keeps its own lists, as before.
  static const _activityCommands = {
    'terminal',
    'bash',
    'shell',
    'execute',
    'command',
    'exec_command',
  };
  static const _activityReads = {
    'read',
    'read_file',
    'view',
    'grep',
    'glob',
    'search',
  };
  static const _activityEdits = {
    'edit',
    'write',
    'write_file',
    'patch',
    'apply_patch',
    'str_replace',
  };

  static const _commands = {
    'terminal',
    'bash',
    'shell',
    'execute',
    'command',
    'exec_command',
    'run_command',
    'execute_code',
    'local_shell',
    'process',
    'bashoutput',
    'killshell',
    'killbash',
  };
  static const _reads = {
    'read',
    'read_file',
    'view',
    'ls',
    'list',
    'list_dir',
    'list_files',
    'notebookread',
  };
  static const _searches = {
    'grep',
    'glob',
    'search',
    'search_files',
    'find',
    'codebase_search',
  };
  static const _edits = {
    'edit',
    'edit_file',
    'multiedit',
    'write',
    'write_file',
    'create_file',
    'patch',
    'apply_patch',
    'str_replace',
    'str_replace_editor',
    'str_replace_based_edit_tool',
    'notebookedit',
  };
  static const _web = {
    'webfetch',
    'websearch',
    'web_fetch',
    'web_search',
    'web_extract',
    'fetch',
  };
  static const _delegates = {'task', 'agent', 'delegate_task', 'spawn_agent'};
  static const _plans = {
    'todowrite',
    'todo_write',
    'todo',
    'todo_list',
    'update_plan',
    'exitplanmode',
  };

  /// «Paso 2 de 4 · …» under the stepper; the plain status once nothing runs.
  String stepLine(Work work, {required DateTime now, AgentNameOf? nameOf}) {
    final current = work.current;
    final running =
        work.state == WorkState.proposed ||
        work.state.live ||
        (work.state == WorkState.done &&
            current?.kind == WorkCurrentKind.waitingOwner &&
            (work.changes?.unsaved ?? false));
    if (!running || current == null || work.stages.isEmpty) {
      return status(work, now: now, nameOf: nameOf).text;
    }
    final what = currentText(work, nameOf: nameOf);
    final step = current.stage.clamp(0, work.stages.length - 1) + 1;
    if (what.isEmpty) return status(work, now: now, nameOf: nameOf).text;
    return oneLine(s.hilStepOf(step, work.stages.length, what));
  }

  /// [text] on one line: the band under the steps never wraps.
  static String oneLine(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  static WorkStageKind _stageKindAt(Work work, int index) =>
      index >= 0 && index < work.stages.length
      ? work.stages[index].kind
      : WorkStageKind.unknown;

  /// «Mi servidor», the project's folder and, for a bot's thread, who leads.
  String subtitle(Work work) => [
    if (work.createdBy.isBot) s.hilDirectedBy(botName(work)),
    if (work.host.label.isNotEmpty) hostName(work.host),
    if (work.projectName.isNotEmpty) work.projectName,
  ].join(' · ');

  /// The computer a thread works on, in the app's words: the plugin names
  /// this server «This server» in English, so the local host is always
  /// [Strings.hilThisServer]; another computer keeps its own label.
  String hostName(WorkHostRef host) =>
      workHostName(s, id: host.id, kind: host.kind, label: host.label);

  static String botName(Work work) =>
      work.createdBy.label ?? work.createdBy.profile ?? '';

  String permissions(AgentPermissions value) => switch (value) {
    AgentPermissions.ask => s.hilPermAsk,
    AgentPermissions.edits => s.hilPermEdits,
    AgentPermissions.full => s.hilPermFull,
  };

  String permissionsHelp(AgentPermissions value) => switch (value) {
    AgentPermissions.ask => s.hilPermAskHelp,
    AgentPermissions.edits => s.hilPermEditsHelp,
    AgentPermissions.full => s.hilPermFullHelp,
  };

  String role(WorkAgentRole role) => switch (role) {
    WorkAgentRole.code => s.hilRoleCode,
    WorkAgentRole.review => s.hilRoleReview,
    WorkAgentRole.helper => s.hilRoleHelper,
    WorkAgentRole.other => s.hilRoleOther,
  };
}

/// [WorkTexts.hostName] for any host row (`hosts.list`, a thread's `host`).
String workHostName(
  Strings s, {
  required String id,
  required String kind,
  required String label,
}) {
  if (kind == 'local' || id == 'local') return s.hilThisServer;
  return label.isNotEmpty ? label : id;
}
