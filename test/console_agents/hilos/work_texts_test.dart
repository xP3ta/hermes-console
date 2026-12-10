// What a Hilo says: the permission headline in the app's language, the status
// line of each state, the steps and «Paso N de M», and a thread's name when it
// has none of its own.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/agent_permission_card.dart';
import 'package:hermes_android/core/console_agents/ui/agent_thread_title.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

import '../support/fake_console_agents_server.dart';

Work _work(Map<String, dynamic> over) {
  final base =
      FakeConsoleAgentsServer.eventPayload('work.changed')['work']
          as Map<String, dynamic>;
  return Work.fromJson({...base, ...over})!;
}

void main() {
  final es = StringsEs();
  final t = WorkTexts(es);
  final now = DateTime.fromMillisecondsSinceEpoch(1795800300 * 1000);

  AgentApprovalRequest ask(String title, [String command = '']) =>
      AgentApprovalRequest(
        requestId: 'r',
        title: title,
        command: command,
        choices: AgentApprovalChoice.values,
        cwd: '',
      );

  test('the permission headline is translated from what the service wrote', () {
    expect(
      agentPermissionHeadline(es, ask('Run this?', 'npm test'), 'Claude Code'),
      (title: 'Claude Code quiere ejecutar una orden', detail: null),
    );
    expect(
      agentPermissionHeadline(
        es,
        ask('Allow Claude Code to change src/a.ts?'),
        'Claude Code',
      ),
      (title: 'Claude Code quiere cambiar src/a.ts', detail: null),
    );
    expect(
      agentPermissionHeadline(es, ask('Allow Codex to change files?'), 'Codex'),
      (title: 'Codex quiere cambiar archivos', detail: null),
    );
    expect(
      agentPermissionHeadline(
        es,
        ask('Allow Claude Code to use WebFetch: https://a.test?'),
        'Claude Code',
      ),
      (title: 'Claude Code quiere usar WebFetch', detail: 'https://a.test'),
    );
    // An unknown sentence is kept as detail, never dropped.
    expect(agentPermissionHeadline(es, ask('Delete the database'), 'Qwen'), (
      title: 'Qwen te pide permiso',
      detail: 'Delete the database',
    ));
    expect(
      agentPermissionHeadline(es, ask('Allow Qwen?'), 'Qwen').detail,
      isNull,
    );
  });

  test('a row says what waits for the owner before its state', () {
    final waiting = _work({
      'state': 'running',
      'attention': {'kind': 'approval'},
    });
    expect(t.status(waiting, now: now).text, 'Pide permiso');
    expect(t.status(waiting, now: now).tone, WorkTone.attention);
    for (final entry in {
      'signed_out': 'Falta iniciar sesión',
      'host_key': 'Falta confirmar el equipo',
    }.entries) {
      final work = _work({
        'state': 'failed',
        'attention': {'kind': entry.key},
      });
      // Something to answer: amber, not red.
      expect(t.status(work, now: now), (
        text: entry.value,
        tone: WorkTone.attention,
      ));
    }
    expect(
      t.status(_work({'state': 'failed', 'attention': null}), now: now).tone,
      WorkTone.error,
    );
    // A proposal never waits for the owner (29 nov): the app starts it.
    // A list says it neutrally, «Sin empezar» (F2): one the app will not
    // start (old, read-only, failed) never says «Empezando…» for ever.
    final proposed = _work({
      'state': 'proposed',
      'attention': {'kind': 'proposal'},
    });
    expect(t.status(proposed, now: now), (
      text: 'Sin empezar',
      tone: WorkTone.plain,
    ));
    expect(proposed.needsYou, isFalse);
  });

  test('a running thread says who works; Home says for how long', () {
    final work = _work({
      'state': 'running',
      'attention': null,
      'stages': [
        {'kind': 'code', 'state': 'now', 'started_at': 1795800060},
      ],
      'agents': [
        {
          'agent': 'claude',
          'label': 'Claude',
          'role': 'code',
          'turn': 'running',
        },
      ],
    });
    expect(t.status(work, now: now).text, 'En vivo · Claude programa');
    expect(t.status(work, now: now).tone, WorkTone.live);
    expect(t.status(work, now: now, home: true).text, 'Programando · 4 min');
  });

  test('done with unsaved changes is «Sin guardar», ready on Home', () {
    final work = _work({
      'state': 'done',
      'attention': null,
      'changes': {'dirty': 2, 'ahead': 0},
    });
    expect(t.status(work, now: now).text, startsWith('Sin guardar'));
    expect(t.status(work, now: now, home: true).text, 'Listo para guardar');
    final clean = _work({
      'state': 'done',
      'attention': null,
      'changes': {'dirty': 0, 'ahead': 0},
    });
    expect(t.status(clean, now: now).text, startsWith('Terminado'));
  });

  test('the step line is composed from `current`, with no invented parts', () {
    final base = {
      'state': 'running',
      'attention': null,
      'agents': [
        {
          'agent': 'claude',
          'label': 'Claude',
          'role': 'code',
          'session': 'cas_1',
        },
      ],
      'stages': [
        {'kind': 'plan', 'state': 'done', 'started_at': 10, 'ended_at': 30},
        {'kind': 'code', 'state': 'now', 'started_at': 1795800198},
        {'kind': 'review', 'state': 'next'},
        {'kind': 'save', 'state': 'next'},
      ],
    };
    final tool = _work({
      ...base,
      'current': {
        'stage': 1,
        'kind': 'tool',
        'session': 'cas_1',
        'tool': {'name': 'terminal', 'detail': 'npm test'},
      },
    });
    // Never the command itself: it is in «Ver detalle» (Fold, 29 nov).
    expect(
      t.stepLine(tool, now: now),
      'Paso 2 de 4 · Claude está ejecutando una orden',
    );
    final task = _work({
      ...base,
      'current': {'stage': 1, 'kind': 'task', 'task': 'Pasar las pruebas'},
    });
    expect(
      t.stepLine(task, now: now),
      'Paso 2 de 4 · Claude: Pasar las pruebas',
    );
    expect(t.stageState(tool.stages[0], now: now), 'Hecho · 20 s');
    expect(t.stageState(tool.stages[1], now: now), 'Ahora · 1:42');
    expect(t.stageState(tool.stages[2], now: now), 'Después');
    expect(t.stageState(tool.stages[3], now: now), 'Lo decides tú');
    // A stopped thread says so, whatever `current` still carries.
    final stopped = _work({
      ...base,
      'state': 'stopped',
      'current': {'stage': 1, 'kind': 'task', 'task': 'Pasar las pruebas'},
    });
    expect(t.stepLine(stopped, now: now), startsWith('Parado'));
  });

  test('durations and clocks', () {
    expect(t.duration(20), '20 s');
    expect(t.duration(240), '4 min');
    expect(t.duration(3900), '1 h 5 min');
    expect(WorkTexts.clock(102), '1:42');
    expect(WorkTexts.clock(3727), '1:02:07');
  });

  test('a thread without a name of its own is named by what was asked', () {
    String title(String own, [String? asked]) => agentThreadTitle(
      title: own,
      agentName: 'Claude Code',
      cwd: '/srv/projects/tienda',
      firstMessage: asked,
    );
    expect(title('Arreglar el carrito', 'otra'), 'Arreglar el carrito');
    expect(title('', '\n  Añade un   botón\nmás'), 'Añade un botón');
    expect(title('claude code', 'Añade un botón'), 'Añade un botón');
    expect(title('Claude Code'), 'tienda · Claude Code');
    expect(title('', 'x' * 200).length, 80);
    expect(agentThreadTitle(title: '', agentName: 'Codex', cwd: ''), 'Codex');
  });

  // Family I: no initials any more; Kimi Code wears its maker's mark and an
  // agent without one a neutral glyph (see i_marks_test.dart).
  test('agents have a bundled mark by id or file, else their maker\'s', () {
    expect(agentMarkGlyph('claude'), isNotNull);
    expect(agentMarkGlyph('mine', 'codex-color.svg'), isNotNull);
    expect(agentMarkGlyph('mine', 'kimi-code.png'), isNull);
    expect(agentMakerGlyph('mine', 'kimi-code.png'), isNotNull);
    expect(agentMakerGlyph('agy', 'antigravity-color.svg'), isNull);
  });
}
