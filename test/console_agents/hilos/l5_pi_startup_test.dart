// L5 · 2 (el propietario, 04-dic): Pi pinta su arranque (versión, lista de SKILL.md,
// aviso de versión nueva) como si fuera su respuesta. Diagnóstico: lo emite
// pi-acp al abrir la sesión como `agent_message_chunk` sin id; el plugin lo
// guarda tal cual como `message` (`acp-m1`) y la app lo pintaba como texto
// del agente. Aquí se muestra plegado, con título, y la lista al abrirlo.
// Los textos imitan la forma de los reales (pi v1.7.0); las rutas son
// inventadas.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/ui/agent_startup_banner.dart';
import 'package:hermes_android/core/console_agents/ui/agent_timeline_views.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turn_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_turns.dart';

import '../support/work_fake_client.dart';

const _skills = [
  'product-launch-video',
  'media-use',
  'hyperframes-registry',
  'hyperframes-keyframes',
  'hyperframes-creative',
  'hyperframes-core',
  'hyperframes-cli',
  'hyperframes-audio',
  'hyperframes-animation',
  'hyperframes',
  'general-video',
];

String _banner({List<String> project = const [], String? update}) => [
  'pi v1.7.0',
  '---',
  '',
  '## Skills',
  for (final name in _skills) '- /home/user/.agents/skills/$name/SKILL.md',
  for (final name in project) '- /srv/web/.pi/skills/$name/SKILL.md',
  '',
  if (update != null) ...['---', update, ''],
].join('\n');

Future<void> _pump(WidgetTester tester, String text) async {
  tester.view.physicalSize = const Size(390, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: SingleChildScrollView(
          child: AgentItemView(
            item: AgentAssistantItem(key: 'acp-m1', text: text, at: 1),
            agentLabel: 'Pi',
            style: AgentBubbleStyle.chat,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

String _all(WidgetTester tester) => [
  for (final e in find.byType(RichText).evaluate())
    (e.widget as RichText).text.toPlainText(),
].join(' | ');

void main() {
  testWidgets('plegado: un título con la versión y cuántas skills, sin rutas', (
    tester,
  ) async {
    await _pump(tester, _banner());
    final all = _all(tester);
    expect(all, contains('Arranque de Pi v1.7.0'));
    expect(all, contains('11 skills'));
    // Negativa: ni el volcado de rutas ni el «## Skills» en crudo.
    expect(all, isNot(contains('SKILL.md')));
    expect(all, isNot(contains('/home/user')));
    expect(all, isNot(contains('## Skills')));
  });

  testWidgets('al abrirlo: las skills por su nombre, las del proyecto y el '
      'aviso de versión', (tester) async {
    await _pump(
      tester,
      _banner(
        project: ['elegant-sites', 'awwwards-3d'],
        update: 'New version available: v1.8.0 (installed v1.7.0).',
      ),
    );
    expect(_all(tester), contains('13 skills'));
    expect(find.byKey(const ValueKey('agent-startup-banner-list')), findsNothing);
    final toggle = find.byKey(const ValueKey('agent-startup-banner-toggle'));
    // Toque de 48 dp como mínimo.
    expect(tester.getSize(toggle).height, greaterThanOrEqualTo(48));
    await tester.tap(toggle);
    await tester.pump();
    final list = find.byKey(const ValueKey('agent-startup-banner-list'));
    expect(list, findsOneWidget);
    for (final name in [..._skills, 'elegant-sites', 'awwwards-3d']) {
      expect(
        find.descendant(of: list, matching: find.text(name)),
        findsOneWidget,
        reason: name,
      );
    }
    expect(
      find.descendant(
        of: list,
        matching: find.textContaining('New version available: v1.8.0'),
      ),
      findsOneWidget,
    );
    // Negativa: tampoco abierto enseña rutas.
    expect(_all(tester), isNot(contains('/srv/web')));
  });

  test('lectura estricta: lo que no es el arranque sigue siendo respuesta', () {
    final read = parseAgentStartupBanner(_banner())!;
    expect(read.version, 'v1.7.0');
    expect(read.skills, _skills);
    expect(read.notes, isEmpty);
    // Una respuesta normal con «## Skills» no es el arranque.
    expect(
      parseAgentStartupBanner('He mirado tus skills.\n\n## Skills\n- a/SKILL.md'),
      isNull,
    );
    // Ni una que empieza parecida pero dice otra cosa entre medias.
    expect(
      parseAgentStartupBanner(
        'pi v1.7.0\n---\n\n## Skills\n- a/SKILL.md\nY además arreglé el test.',
      ),
      isNull,
    );
    // Sin skills no hay nada que plegar.
    expect(parseAgentStartupBanner('pi v1.7.0\n---\n\n## Skills\n'), isNull);
  });

  testWidgets('en el chat del hilo, también mientras llega en vivo', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final turn = WorkTurn(session: 'cas_pi', index: 0, live: true)
      ..streaming = _banner();
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: SingleChildScrollView(
            child: WorkTurnView(
              turn: turn,
              agent: null,
              agentLabel: 'Pi',
              connectionId: 'c1',
              now: DateTime(2026, 12, 5),
              expanded: false,
              onExpand: () {},
              alone: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AgentStartupBannerView), findsOneWidget);
    expect(_all(tester), isNot(contains('SKILL.md')));
  });
}
