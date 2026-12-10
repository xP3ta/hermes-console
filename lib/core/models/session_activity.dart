enum SessionActivityKind {
  idle,
  preparing,
  generating,
  usingTools,
  responding,
  waitingForUser,
  compacting,
  delegated,
  backgroundProcess,
}

final class SessionActivityProcess {
  const SessionActivityProcess({
    required this.id,
    required this.command,
    required this.notifyOnComplete,
    required this.startedAt,
    this.watchPatterns = const [],
    this.watchHit = false,
  });

  final String id;
  final String command;
  final bool notifyOnComplete;
  final DateTime? startedAt;
  final List<String> watchPatterns;
  final bool watchHit;
}

enum SessionActivityScheduleKind { loop, heartbeat }

final class SessionActivitySchedule {
  const SessionActivitySchedule({
    required this.kind,
    required this.status,
    required this.interval,
    required this.lastRunAt,
    required this.nextDueAt,
    required this.runCount,
    this.awaitingResponse = false,
    this.deferredByGoal = false,
  });

  final SessionActivityScheduleKind kind;
  final String status;
  final Duration interval;
  final DateTime? lastRunAt;
  final DateTime? nextDueAt;
  final int runCount;
  final bool awaitingResponse;
  final bool deferredByGoal;
}

/// Whether a goal in [status] is still at work: active, or waiting on
/// something. One that ended (done, cleared…) is not, nor is a paused one
/// («En espera»): the server keeps both until someone clears or resumes
/// them, and neither may keep a conversation busy.
bool sessionGoalWorks(String status) =>
    !_goalEnded.contains(status.trim().toLowerCase()) &&
    status.trim().toLowerCase() != 'paused';

/// Whether a goal in [status] ended and only waits to be cleared.
bool sessionGoalEnded(String status) =>
    _goalEnded.contains(status.trim().toLowerCase());

const Set<String> _goalEnded = {
  'done',
  'completed',
  'complete',
  'cancelled',
  'canceled',
  'failed',
  'cleared',
};

/// Whether a loop or heartbeat in [status] still runs. One that ended
/// (the server leaves a loop «done» until it is cleared) is not.
bool sessionScheduleRuns(String status) => !sessionScheduleEnded(status);

/// Whether a loop or heartbeat in [status] ended and waits to be cleared.
bool sessionScheduleEnded(String status) => const {
  'done',
  'completed',
  'complete',
  'stopped',
  'failed',
  'cancelled',
  'canceled',
  'cleared',
}.contains(status.trim().toLowerCase());

final class SessionActivityGoal {
  const SessionActivityGoal({required this.title, required this.status});

  final String title;
  final String status;
}

enum SessionActivityTaskStatus { pending, inProgress, completed, cancelled }

final class SessionActivityTask {
  const SessionActivityTask({
    required this.id,
    required this.content,
    required this.status,
  });

  final String id;
  final String content;
  final SessionActivityTaskStatus status;

  bool get pending =>
      status == SessionActivityTaskStatus.pending ||
      status == SessionActivityTaskStatus.inProgress;
}

final class SessionActivity {
  const SessionActivity({
    required this.foregroundTurn,
    required this.rosterTurn,
    required this.subagentCount,
    required this.processes,
    required this.foregroundKind,
    required this.observedAt,
    this.schedules = const [],
    this.goal,
    this.tasks = const [],
    this.stale = false,
    this.compacting = false,
  });

  const SessionActivity.idle()
    : foregroundTurn = false,
      rosterTurn = false,
      subagentCount = 0,
      processes = const [],
      schedules = const [],
      goal = null,
      tasks = const [],
      foregroundKind = SessionActivityKind.idle,
      observedAt = null,
      stale = false,
      compacting = false;

  final bool foregroundTurn;
  final bool rosterTurn;
  final int subagentCount;
  final List<SessionActivityProcess> processes;
  final List<SessionActivitySchedule> schedules;
  final SessionActivityGoal? goal;
  final List<SessionActivityTask> tasks;
  final SessionActivityKind foregroundKind;
  final DateTime? observedAt;
  final bool stale;

  /// Hay una compactación de contexto en curso en esta sesión: automática del
  /// backend, un `/compress` manual (que nunca abre un turno, así que
  /// [foregroundTurn] sigue en false) o una valla durable restaurada tras
  /// reabrir la app. Es solo presentación: NO cuenta para [active], porque
  /// [active] también es la señal de ciclo de vida de `ActiveChatService`
  /// (retener el chat al soltarlo, `activeIds`, el botón de parar). Una
  /// compactación ya sobrevive al descarte del chat gracias a su valla
  /// durable; retener el chat por ella cambiaría ese ciclo de vida, y con el
  /// almacén de vallas ilegible (fail-closed) lo retendría para siempre.
  final bool compacting;

  List<SessionActivityTask> get pendingTasks =>
      tasks.where((task) => task.pending).toList(growable: false);

  /// Trabajo de fondo que enseña la pastilla de actividad («En segundo plano»).
  /// Las tareas pendientes del agente NO cuentan aquí: tienen su propia sección
  /// y su progreso «2/4» en la pastilla; contarlas también aquí las narraba dos
  /// veces. Sí siguen contando como actividad ([active], [kind]).
  int get backgroundItemCount =>
      processes.length +
      schedules.where((it) => sessionScheduleRuns(it.status)).length +
      (goal == null || !sessionGoalWorks(goal!.status) ? 0 : 1);

  bool get active =>
      foregroundTurn ||
      rosterTurn ||
      subagentCount > 0 ||
      backgroundItemCount > 0 ||
      pendingTasks.isNotEmpty;

  /// Lo que las filas de Home/Conversaciones pintan como "vivo": [active] o
  /// una compactación en curso (ver [compacting]).
  bool get showsActivity => active || compacting;

  bool get willNotifyLater =>
      processes.any((process) => process.notifyOnComplete);

  SessionActivityKind get kind {
    if (compacting) return SessionActivityKind.compacting;
    if (foregroundTurn) return foregroundKind;
    if (subagentCount > 0) return SessionActivityKind.delegated;
    if (backgroundItemCount > 0 || pendingTasks.isNotEmpty) {
      return SessionActivityKind.backgroundProcess;
    }
    if (rosterTurn) return SessionActivityKind.generating;
    return SessionActivityKind.idle;
  }

  String? get processCommand {
    for (final process in processes) {
      final command = process.command.trim();
      if (command.isNotEmpty) return command;
    }
    return null;
  }

  DateTime? get startedAt {
    if (processes.isEmpty) return null;
    DateTime? earliest;
    for (final process in processes) {
      final candidate = process.startedAt;
      if (candidate != null &&
          (earliest == null || candidate.isBefore(earliest))) {
        earliest = candidate;
      }
    }
    return earliest ?? observedAt;
  }
}
