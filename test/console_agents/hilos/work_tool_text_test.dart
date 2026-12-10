// What an agent's tool does, in WorkTexts' words: the «Agentes» rows say
// it (work_agent_rows.dart), never the raw command, a patch or a search
// pattern. These cases were the step band's (c_step_band_test) until the
// band left (owner, 30 nov); the phrases themselves are still in use.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_texts.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';

const _git =
    'GD=\$(git rev-parse --git-common-dir); echo "\$GD"; printf '
    "'capturas/\\nINFORME-PANTALLAS.md\\n' >> "
    '"\$(git rev-parse --git-dir)/info/exclude"';

const _patch =
    '*** Begin Patch\n*** Update File: lib/main.dart\n@@\n-old\n+new\n'
    '*** End Patch';

final _es = StringsEs();
final _t = WorkTexts(_es);

void main() {
  group('a tool, as a short human phrase', () {
    final cases = <(String, String?, String)>[
      // Commands, whatever the agent calls its shell.
      ('Bash', _git, 'Claude Code está ejecutando una orden'),
      ('terminal', 'npm test', 'Claude Code está ejecutando una orden'),
      ('shell', 'ls -la\ncat x', 'Claude Code está ejecutando una orden'),
      ('exec_command', 'cargo test', 'Claude Code está ejecutando una orden'),
      ('execute_code', 'print(1)', 'Claude Code está ejecutando una orden'),
      ('BashOutput', 'bash_1', 'Claude Code está ejecutando una orden'),
      // Reading: a short file name, else «archivos».
      ('Read', 'README.md', 'Claude Code está leyendo README.md'),
      (
        'read_file',
        '/home/me/work/tienda/lib/src/auth/session_store.dart',
        'Claude Code está leyendo session_store.dart',
      ),
      ('Read', 'lib/main.dart:10-40', 'Claude Code está leyendo main.dart'),
      ('LS', '/home/me/work/tienda', 'Claude Code está leyendo archivos'),
      ('view', 'a b.md', 'Claude Code está leyendo archivos'),
      (
        'Read',
        'a_really_long_file_name_that_goes_on_and_on_forever.dart',
        'Claude Code está leyendo archivos',
      ),
      // Searching: never the pattern.
      ('Grep', r'TODO|FIXME\s+\(', 'Claude Code está buscando en el código'),
      ('Glob', '**/*.dart', 'Claude Code está buscando en el código'),
      ('search_files', 'login', 'Claude Code está buscando en el código'),
      // Editing: a short file name, never the patch.
      ('Edit', 'README.md', 'Claude Code está editando README.md'),
      ('edit_file', 'README.md', 'Claude Code está editando README.md'),
      ('MultiEdit', 'lib/a.dart', 'Claude Code está editando a.dart'),
      ('Write', 'docs/NOTAS.md', 'Claude Code está editando NOTAS.md'),
      ('write_file', 'Makefile', 'Claude Code está editando Makefile'),
      ('apply_patch', _patch, 'Claude Code está editando main.dart'),
      (
        'apply_patch',
        '*** Begin Patch\n*** Update File: a.dart\n*** Add File: b.dart\n',
        'Claude Code está editando archivos',
      ),
      ('str_replace', 'old = 1\nnew = 2', 'Claude Code está editando archivos'),
      ('patch', null, 'Claude Code está editando archivos'),
      (
        'NotebookEdit',
        'analisis.ipynb',
        'Claude Code está editando analisis.ipynb',
      ),
      // The web, helpers, the plan.
      (
        'WebFetch',
        'https://example.com/a?b=c',
        'Claude Code está consultando la web',
      ),
      ('WebSearch', 'flutter fold', 'Claude Code está consultando la web'),
      ('Task', 'Buscar usos del login', _es.hilStepDelegating('Claude Code')),
      ('delegate_task', 'x', _es.hilStepDelegating('Claude Code')),
      ('TodoWrite', '[{"content": "x"}]', 'Claude Code está planificando'),
      ('update_plan', 'x', 'Claude Code está planificando'),
      // MCP and unknown tools: what the step does, never the slug.
      ('mcp__fs__read_file', 'README.md', 'Claude Code está leyendo README.md'),
      ('mcp__linear__create_issue', '{"a": 1}', 'Claude Code está programando'),
      ('SomethingNew', 'whatever --flag', 'Claude Code está programando'),
      ('', null, 'Claude Code está pensando'),
    ];
    for (final (tool, detail, what) in cases) {
      test('$tool → «$what»', () {
        final line = _t.toolText(
          'Claude Code',
          tool,
          detail,
          stage: WorkStageKind.code,
        );
        expect(line, what);
        expect(line, isNot(contains('\n')));
        if (detail != null && detail.length > 14) {
          expect(line, isNot(contains(detail)));
        }
        expect(line, isNot(contains(tool.isEmpty ? '\u0000' : '__')));
      });
    }

    test('an unknown tool says what its step does', () {
      for (final (stage, what) in [
        (WorkStageKind.plan, 'Claude Code está planificando'),
        (WorkStageKind.code, 'Claude Code está programando'),
        (WorkStageKind.unknown, 'Claude Code está trabajando'),
      ]) {
        expect(
          _t.toolText('Claude Code', 'odd_tool', 'x', stage: stage),
          what,
        );
      }
    });

    test('the Agentes sheet\'s own line is as before', () {
      expect(_t.activity('read_file', 'README.md'), 'Leyendo README.md');
      expect(_t.activity('terminal', 'npm test'), 'Ejecutando npm test');
    });

    test('a file name is only ever one short name', () {
      expect(WorkTexts.stepFileName('README.md'), 'README.md');
      expect(WorkTexts.stepFileName(r'C:\src\app.ts'), 'app.ts');
      expect(WorkTexts.stepFileName('rm -rf x.md'), isNull);
      expect(WorkTexts.stepFileName(r'$(cat a).md'), isNull);
      expect(WorkTexts.stepFileName('src/'), isNull);
      expect(WorkTexts.stepFileName('notes'), isNull);
      expect(WorkTexts.stepFileName(null), isNull);
    });
  });
}
