// Family T (hoja «Agentes», píldoras sobre la caja, chat de un agente): four
// threads of one profile's chat, one agent each, with long titles — one at
// work, one waiting for the owner, one stopped, one done — built from the
// contract's running thread.
import '../support/hilos_redesign_support.dart';

const tWorking = 'wrk_T1WorkingAAAAAAAAAAAAA';
const tAsking = 'wrk_T2AskingAAAAAAAAAAAAAA';
const tStopped = 'wrk_T3StoppedAAAAAAAAAAAAA';
const tDone = 'wrk_T4DoneAAAAAAAAAAAAAAAA';

const tWorkingSession = 'cas_T1AAAAAAAAAAAAAAAAAAAA';
const tAskingSession = 'cas_T2AAAAAAAAAAAAAAAAAAAA';
const tStoppedSession = 'cas_T3AAAAAAAAAAAAAAAAAAAA';
const tDoneSession = 'cas_T4AAAAAAAAAAAAAAAAAAAA';

const tWorkingTitle =
    'Console 1.5: rediseño de pantallas de segundo nivel y de la hoja de '
    'agentes';
const tAskingTitle =
    'Prueba: arranque directo sin permisos en el servidor de pruebas';
const tStoppedTitle =
    'Console: aspecto del cristal líquido — auditoría y plan de arreglos';
const tDoneTitle = 'Cambiar una palabra del README y comprobar que compila';

/// One thread of the chat with one Claude Code agent in [phase]
/// (`working`, `asking`, `stopped`, `done`).
Map<String, dynamic> tThread(
  String id,
  String title,
  String session,
  String phase, {
  double createdAt = 1795800000,
}) => runningRow((w) {
  w['id'] = id;
  w['title'] = title;
  w['permissions'] = 'full';
  w['attention'] = null;
  w['needs_count'] = 0;
  w['created_at'] = createdAt;
  w['subagents'] = <Object>[];
  w['helpers'] = {
    'running': 0,
    'waiting': 0,
    'done': 0,
    'failed': 0,
    'total': 0,
  };
  final agent = (w['agents'] as List).cast<Map<String, dynamic>>().first
    ..['session'] = session
    ..['permissions'] = 'full'
    ..['model'] = 'Opus 5.5'
    ..['effort'] = 'high';
  final live = phase == 'working' || phase == 'asking';
  agent['state'] = live ? 'running' : 'stopped';
  agent['turn'] = switch (phase) {
    'working' => 'running',
    'asking' => 'waiting',
    _ => 'idle',
  };
  w['agents'] = [agent];
  w['state'] = switch (phase) {
    'stopped' => 'stopped',
    'done' => 'done',
    _ => 'running',
  };
  if (phase == 'done') w['changes'] = null;
  w['stages'] = [
    for (final stage in (w['stages'] as List).cast<Map<String, dynamic>>())
      if (stage['kind'] != 'review')
        if (stage['kind'] == 'code')
          (stage
            ..['by'] = {'kind': 'agent', 'id': session, 'label': 'Claude Code'}
            ..['state'] = switch (phase) {
              'working' => 'now',
              'asking' => 'waiting',
              'stopped' => 'stopped',
              _ => 'done',
            }
            ..['started_at'] = createdAt + 21
            ..['ended_at'] = live ? null : createdAt + 55)
        else
          stage,
  ];
  w['current'] = phase == 'working'
      ? {
          'stage': 1,
          'session': session,
          'kind': 'tool',
          'task': null,
          'tool': {'name': 'read_file', 'detail': 'work_agent_rows.dart'},
          'since': 1795800115.0,
        }
      : null;
});

/// The four threads: at work, asking, stopped, done.
List<Map<String, dynamic>> tFour() => [
  tThread(tWorking, tWorkingTitle, tWorkingSession, 'working'),
  tThread(
    tAsking,
    tAskingTitle,
    tAskingSession,
    'asking',
    createdAt: 1795800010,
  ),
  tThread(
    tStopped,
    tStoppedTitle,
    tStoppedSession,
    'stopped',
    createdAt: 1795799000,
  ),
  tThread(tDone, tDoneTitle, tDoneSession, 'done', createdAt: 1795798000),
];

/// Only what ended: one stopped, one done.
List<Map<String, dynamic>> tEnded() => [
  tThread(
    tStopped,
    tStoppedTitle,
    tStoppedSession,
    'stopped',
    createdAt: 1795799000,
  ),
  tThread(tDone, tDoneTitle, tDoneSession, 'done', createdAt: 1795798000),
];

/// A card to change one file of the asking thread.
Map<String, dynamic> tFileNeed() => fileNeed()
  ..['work'] = tAsking
  ..['session'] = tAskingSession;

/// The helper at work in [workingRow] whose steps the sheet unfolds.
const tHelper = 'toolu_01EscribirPruebas0002';

/// The tools [tHelper] used, as Claude's stream tells them
/// (`subagent.tool`, §10.17): three that ended and the one in hand.
const tSteps = [
  ('search_files', 'grep -n "avatar" lib/core'),
  ('read_file', 'lib/core/console_agents/ui/work/work_agent_chat.dart'),
  ('patch', 'work_chat_band.dart +14 −6'),
  ('terminal', 'flutter test test/console_agents/hilos/t_agents_test.dart'),
];

/// `session.resume` of Claude's session with [tSteps] in its history; any
/// other session has none.
Map<String, dynamic> tResumeWithSteps(Map<String, dynamic> params) {
  final session = params['session'];
  return {
    'session': {
      'id': session,
      'agent': 'claude',
      'cwd': '/home/me/work/tienda',
      'state': 'running',
      'title': 'Arreglar el inicio de sesión',
    },
    'events': [
      if (session == 'cas_C0deAAAAAAAAAAAAAAAAAA')
        for (final (i, (tool, preview)) in tSteps.indexed)
          {
            'seq': i + 1,
            'ts': 1795800100.0 + i * 12,
            'type': 'subagent.tool',
            'payload': {
              'subagent_id': tHelper,
              'goal': 'Escribir las pruebas',
              'tool_name': tool,
              'tool_preview': preview,
              'tool_count': i + 1,
            },
          },
    ],
    'more': false,
    'open_approvals': <Object>[],
    'running': true,
  };
}
