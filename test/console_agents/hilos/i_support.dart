// Family I's data: the plugin's whole agent catalog and the fixture's
// running thread led by the main profile («Dirige Hermes»), for the marks
// tests and the captures.
import 'package:hermes_android/core/models/agent_profile.dart';

import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart' show runningWork;
import '../support/work_fake_client.dart';

/// The plugin's agent catalog (`catalog.py` ROWS): id, label, mark file.
const iCatalog = [
  ('claude', 'Claude Code', 'claudecode-color.svg', true),
  ('codex', 'Codex', 'codex-color.svg', true),
  ('opencode', 'OpenCode', 'opencode.svg', false),
  ('gemini', 'Gemini CLI', 'geminicli-color.svg', false),
  ('qwen', 'Qwen Code', 'qwen-color.svg', false),
  ('kimi', 'Kimi Code', 'kimi-code.png', false),
  ('copilot', 'Copilot CLI', 'githubcopilot.svg', false),
  ('cline', 'Cline', 'cline.svg', false),
  ('agy', 'Antigravity', 'antigravity-color.svg', false),
];

List<Map<String, dynamic>> iAgentRows() => [
  for (final (id, label, mark, installed) in iCatalog)
    {
      'id': id,
      'label': label,
      'kind': id == 'claude' || id == 'codex' ? 'builtin' : 'acp',
      'custom': false,
      'program': id,
      'args': <String>[],
      'installed': installed,
      'login': '$id login',
      'install': 'install $id',
      'mark': mark,
      'continues': true,
      'asks_checked': true,
    },
];

/// The fixture's running thread, led by the main profile («Dirige Hermes»).
void iLedByHermes(FakeWork env) {
  Map<String, dynamic> lead(Map<String, dynamic> w) => w
    ..['created_by'] = {
      'kind': 'bot',
      'profile': 'default',
      'label': 'Hermes',
      'session': 'fb4d759a',
      'client': null,
    };
  env.client.answers['work.get'] = (_) {
    final detail = FakeConsoleAgentsServer.resultOf('work.get');
    lead(detail['work'] as Map<String, dynamic>);
    return detail;
  };
  env.client.answers['work.list'] = (_) {
    final list = FakeConsoleAgentsServer.resultOf('work.list');
    for (final w in (list['works'] as List).cast<Map<String, dynamic>>()) {
      if (w['id'] == runningWork) lead(w);
    }
    return list;
  };
}

/// The main profile as the roster lists it, with the droplet shape it chose
/// in the face picker.
AgentProfile iMainProfile() => AgentProfile.fromJson({
  'name': 'default',
  'path': '/home/u/.hermes',
  'is_default': true,
  'display_name': 'Hermes',
  'ui_meta': {
    'hermes-bots': {
      'shape': 'droplet',
      'color': '#2bb5a0',
      'useShapeColor': true,
    },
  },
});
