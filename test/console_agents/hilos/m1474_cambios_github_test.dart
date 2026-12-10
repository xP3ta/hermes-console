// m1474 · GitHub/GitLab dentro de «Cambios» del chat (maqueta aprobada por
// el propietario, 7 dic): los segmentos «Cambios | Pull requests | Issues» del repo de
// la carpeta del chat, un selector de repo siempre visible (logo de la
// marca, `owner/repo`, «GitHub · repo de este chat», «Cambiar ▾») y su hoja
// «Elegir repositorio» (buscador; «De este chat», «GitHub · tus repos»,
// «GitLab» solo con sesión), recordada por chat; «Trabajar» pide al agente
// del chat que cree el hilo; el detalle de una PR con «Pedir cambios»,
// «Aprobar» y «Trabajar en esta PR»; sin sesión, sin remoto y con error.
// Nada se publica: los fakes responden y se mira lo que se enviaría.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_forge.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_new_sheet.dart'
    show WorkNewScreen;
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/screens/lock_screen.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/widgets/link_brand_icon.dart'
    show ServiceBrandIcon;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _folder = '/home/me/hermes-console';

/// Lo que «Trabajar» envió al chat (el mismo envío que el compositor).
final List<String> _asked = [];

/// Lo que responde ese envío: false, el chat no pudo enviarlo.
bool _askOk = true;

Finder _key(String key) => find.byKey(ValueKey(key));

Map<String, dynamic> _item(int n, String title, String kind) => {
  'number': n,
  'title': title,
  'state': 'open',
  'url': kind == 'prs'
      ? 'https://github.com/xpeta/hermes-console/pull/$n'
      : 'https://github.com/xpeta/hermes-console/issues/$n',
  'author': 'xpeta',
};

/// El `gh`/`glab` del servidor (doble): una PR y dos issues de cada repo
/// leído, o [failure].
void _forge(
  FakeWork env, {
  Object? failure,
  bool gitlab = false,
  List<Map<String, dynamic>> repos = const [
    {
      'name_with_owner': 'xpeta/hermes-console-push',
      'url': 'https://github.com/xpeta/hermes-console-push',
      'description': 'Copia para empujar',
    },
    {
      'name_with_owner': 'xpeta/hilos-prueba',
      'url': 'https://github.com/xpeta/hilos-prueba',
    },
  ],
}) {
  env.client.answers['issues.list'] = (p) {
    if (failure != null) throw failure;
    return p['kind'] == 'prs'
        ? {
            'items': [_item(46, 'Cambios con GitHub dentro', 'prs')],
            'more': false,
          }
        : {
            'items': [
              _item(51, 'Extensiones tarda en cargar', 'issues'),
              _item(50, 'Toggles bloqueados sin motivo', 'issues'),
            ],
            'more': false,
          };
  };
  env.client.answers['issues.view'] = (p) => {
    'item': _item(
      p['number'] as int,
      p['kind'] == 'prs' ? 'Cambios con GitHub dentro' : 'Extensiones',
      p['kind'] as String,
    ),
    'body': 'Añade las pestañas.',
    'comments': <Object>[],
    'checks': <Object>[],
  };
  env.client.answers['forges.status'] = (p) => {
    'installed': true,
    'signed_in': p['source'] == 'github' || gitlab,
    'user': 'xpeta',
  };
  env.client.answers['repos.list'] = (p) => p['source'] == 'gitlab'
      ? {
          'repos': [
            {
              'name_with_owner': 'demos/infra',
              'url': 'https://gitlab.com/demos/infra',
            },
          ],
          'more': false,
        }
      : {'repos': repos, 'more': false};
  env.client.answers['prs.review'] = (_) => <String, dynamic>{};
  // Los agentes que este servidor tiene: ni Codex ni ninguno fijo.
  env.client.agentRows = [
    for (final (id, label) in const [
      ('claude', 'Claude Code'),
      ('agy', 'Antigravity'),
      ('pi', 'pi'),
    ])
      {
        'id': id,
        'label': label,
        'kind': 'builtin',
        'custom': false,
        'program': id,
        'args': <String>[],
        'installed': true,
        'login': '',
        'install': '',
        'mark': '',
        'continues': true,
        'asks_checked': true,
      },
  ];
}

Future<FakeWork> _pump(
  WidgetTester tester, {
  String? remote = 'git@github.com:xpeta/hermes-console.git',
  String chat = 'chat-1',
  void Function(FakeWork env)? server,
  FakeWork? reuse,
  String? panel,
  Future<String?> Function()? readRemote,
  ConsoleAgentsHub? hub,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // Un servidor que lee repos por nombre (palabra `repos`, §10.28).
  final env =
      reuse ??
      FakeWork(features: [...FakeConsoleAgentsServer.allFeatures, 'repos']);
  serve(env, const []);
  (server ?? _forge)(env);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: WorkChatCambiosPanel(
          key: ValueKey('panel-${panel ?? chat}'),
          connection: env.connection,
          hub: hub ?? env.hub,
          folder: _folder,
          chatId: chat,
          readRemote: readRemote ?? () async => remote,
          askChat: (text) async {
            _asked.add(text);
            return _askOk;
          },
          changes: GitHubScreen(
            gateway: FakeGitHubGateway(),
            connectionId: env.connection.id,
            repoPath: _folder,
            agentSaves: true,
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await settle(tester);
}

/// «Cambios» que cuenta cuántas veces se monta.
class _Counted extends StatefulWidget {
  const _Counted();

  static int made = 0;

  @override
  State<_Counted> createState() => _CountedState();
}

class _CountedState extends State<_Counted> {
  @override
  void initState() {
    super.initState();
    _Counted.made++;
  }

  @override
  Widget build(BuildContext context) => const Text('los cambios');
}

/// Un servidor cuya conexión no puede llevar el Bearer (login por cookie).
class _NoSignInHub extends ConsoleAgentsHub {
  @override
  ConsoleAgentsLease acquire(SavedConnection connection) =>
      throw const ConsoleAgentsException(
        ConsoleAgentsFailureKind.authUnsupported,
      );
}

/// Un servidor que rechaza la sesión (caducada): volver a entrar lo arregla.
class _RejectedHub extends ConsoleAgentsHub {
  @override
  ConsoleAgentsLease acquire(SavedConnection connection) =>
      throw const ConsoleAgentsException(ConsoleAgentsFailureKind.authRejected);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
    debugWorkAppLock = null;
    _asked.clear();
    _askOk = true;
  });

  group('el remoto de la carpeta', () {
    test('ssh, https y GitLab con subgrupos; lo demás no es una forja', () {
      expect(workForgeRemote('git@github.com:xpeta/hermes-console.git'), (
        source: 'github',
        repo: 'xpeta/hermes-console',
        host: 'github.com',
      ));
      expect(workForgeRemote('https://github.com/xpeta/hermes-console'), (
        source: 'github',
        repo: 'xpeta/hermes-console',
        host: 'github.com',
      ));
      expect(workForgeRemote('https://gitlab.com/demos/sub/infra.git'), (
        source: 'gitlab',
        repo: 'demos/sub/infra',
        host: 'gitlab.com',
      ));
      expect(workForgeRemote('https://bitbucket.org/a/b.git'), isNull);
      expect(workForgeRemote(''), isNull);
    });

    test('el origin de .git/config, también de una copia (gitdir)', () async {
      final files = {
        '/r/.git/config':
            '[core]\n\tbare = false\n[remote "upstream"]\n'
            '\turl = https://github.com/otro/x.git\n'
            '[remote "origin"]\n\turl = git@github.com:xpeta/hc.git\n',
        '/w/.git': 'gitdir: /r/.git/worktrees/w\n',
        '/r/.git/worktrees/w/commondir': '../..\n',
      };
      Future<String?> read(String path) async => files[path];
      expect(
        await workFolderRemoteUrl(read, '/r'),
        'git@github.com:xpeta/hc.git',
      );
      expect(
        await workFolderRemoteUrl(read, '/w'),
        'git@github.com:xpeta/hc.git',
      );
      expect(await workFolderRemoteUrl(read, '/nada'), isNull);
    });

    test(
      'gitdir relativo, url entre comillas y una subcarpeta del repo',
      () async {
        final files = {
          '/r/.git/config':
              '[remote "origin"]\n\tURL = "git@github.com:xpeta/hc.git"\n',
          '/r/.worktrees/w/.git': 'gitdir: ../../.git/worktrees/w\n',
          '/r/.git/worktrees/w/commondir': '../..\n',
        };
        Future<String?> read(String path) async => files[path];
        expect(
          await workFolderRemoteUrl(read, '/r/.worktrees/w'),
          'git@github.com:xpeta/hc.git',
        );
        expect(
          await workFolderRemoteUrl(read, '/r/lib/core'),
          'git@github.com:xpeta/hc.git',
        );
        expect(workForgeRemote('git+ssh://github.com/a/b.git'), isNull);
        expect(workForgeRemote('https://github.com/-a/b'), isNull);
      },
    );
  });

  group('1 · segmentos y selector de repo', () {
    testWidgets('«Cambios | Pull requests · 1 | Issues · 2» y el selector '
        'con el logo de GitHub, el repo del chat y «Cambiar ▾»', (
      tester,
    ) async {
      await _pump(tester);
      expect(_key('work-chat-cambios-tabs'), findsOneWidget);
      expect(find.text('Cambios'), findsWidgets);
      expect(find.text('Pull requests · 1'), findsOneWidget);
      expect(find.text('Issues · 2'), findsOneWidget);
      await _tap(tester, _key('work-chat-tab-prs'));
      final selector = _key('work-repo-selector');
      expect(selector, findsOneWidget);
      Finder inSelector(Finder f) => find.descendant(of: selector, matching: f);
      expect(inSelector(find.text('xpeta/hermes-console')), findsOneWidget);
      expect(
        inSelector(find.text('GitHub · repo de este chat')),
        findsOneWidget,
      );
      expect(inSelector(find.text('Cambiar ▾')), findsOneWidget);
      // El glifo de la marca que la app ya tiene, a la vista y sin fondo.
      final logo = inSelector(find.byType(ServiceBrandIcon));
      expect(logo, findsOneWidget);
      expect(tester.widget<ServiceBrandIcon>(logo).slug, 'github');
      expect(tester.getSize(logo).width, greaterThanOrEqualTo(20));
      expect(
        find
            .ancestor(of: logo, matching: find.byType(DecoratedBox))
            .evaluate()
            .where(
              (e) => find
                  .descendant(of: selector, matching: find.byWidget(e.widget))
                  .evaluate()
                  .isNotEmpty,
            ),
        isEmpty,
      );
      // Las filas: la PR del repo de la carpeta del chat, con «Trabajar».
      expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
      expect(_key('work-forge-work-46'), findsOneWidget);
      // Sin commit, push ni «GitHub ▾» propio de la lista.
      expect(_key('work-forge-source'), findsNothing);
      expect(_key('git-commit-bar'), findsNothing);
      await endWork(tester);
    });

    testWidgets('el selector sigue arriba en Issues', (tester) async {
      await _pump(tester);
      await _tap(tester, _key('work-chat-tab-issues'));
      expect(_key('work-repo-selector'), findsOneWidget);
      expect(find.text('Extensiones tarda en cargar'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('«Elegir repositorio»: buscador, «De este chat» y «GitHub · '
        'tus repos»; sin sesión en GitLab no sale esa sección', (tester) async {
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      final sheet = _key('work-repo-picker');
      expect(sheet, findsOneWidget);
      expect(find.text('Elegir repositorio'), findsOneWidget);
      expect(_key('work-repo-search'), findsOneWidget);
      expect(find.text('DE ESTE CHAT'), findsOneWidget);
      expect(find.text('GITHUB · TUS REPOS'), findsOneWidget);
      expect(find.text('GITLAB'), findsNothing);
      expect(_key('work-repo-row-chat'), findsOneWidget);
      expect(
        _key('work-repo-row-github-xpeta/hermes-console-push'),
        findsOneWidget,
      );
      expect(
        env.client.sent('repos.list').where((p) => p['source'] == 'gitlab'),
        isEmpty,
      );
      await tester.enterText(_key('work-repo-search'), 'hilos');
      await settle(tester);
      expect(
        _key('work-repo-row-github-xpeta/hermes-console-push'),
        findsNothing,
      );
      expect(_key('work-repo-row-github-xpeta/hilos-prueba'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('cada repo de la hoja lleva su resumen, leído solo de las '
        'filas visibles y sin un 0 falso mientras llega', (tester) async {
      final slow = Completer<Object?>();
      final env = await _pump(
        tester,
        server: (env) => _forge(
          env,
          gitlab: true,
          repos: [
            {
              'name_with_owner': 'xpeta/hermes-console-push',
              'url': 'https://github.com/xpeta/hermes-console-push',
              'description': 'Copia para empujar',
            },
            {
              'name_with_owner': 'xpeta/hilos-prueba',
              'url': 'https://github.com/xpeta/hilos-prueba',
            },
            {
              'name_with_owner': 'xpeta/lento',
              'url': 'https://github.com/xpeta/lento',
            },
            for (var i = 0; i < 60; i++)
              {
                'name_with_owner': 'xpeta/otro-$i',
                'url': 'https://github.com/xpeta/otro-$i',
              },
          ],
        ),
      );
      final list = env.client.answers['issues.list']!;
      env.client.answers['issues.list'] = (p) {
        if (p['repo'] == 'xpeta/hilos-prueba') {
          return {'items': <Object>[], 'more': false};
        }
        if (p['repo'] == 'xpeta/lento') return slow.future;
        if (p['repo'] == 'xpeta/hermes-console-push' && p['kind'] == 'issues') {
          return {
            'items': [
              for (var i = 1; i <= 25; i++) _item(i, 'Issue $i', 'issues'),
            ],
            'more': true,
          };
        }
        return list(p);
      };
      await _tap(tester, _key('work-chat-tab-prs'));
      final before = env.client.sent('issues.list').length;
      await _tap(tester, _key('work-repo-selector'));
      Finder row(String key) => _key(key);
      expect(
        find.descendant(
          of: row('work-repo-row-github-xpeta/hermes-console-push'),
          matching: find.text('25+ issues · 1 PR'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row('work-repo-row-github-xpeta/hilos-prueba'),
          matching: find.text('sin issues'),
        ),
        findsOneWidget,
      );
      // Mientras llega: la fila sin cifra, nunca un 0.
      expect(
        find.descendant(
          of: row('work-repo-row-github-xpeta/lento'),
          matching: find.textContaining(RegExp(r'\d|sin issues')),
        ),
        findsNothing,
      );
      expect(find.text('Copia para empujar'), findsNothing);
      // Por nombre, abiertas, y solo de las filas a la vista: no de las 63.
      final asked = env.client.sent('issues.list').skip(before).toList();
      expect(asked, isNotEmpty);
      for (final p in asked) {
        expect(p['repo'], isNotNull);
        expect(p['filter'], 'open');
        expect(p.containsKey('folder'), isFalse);
      }
      final repos = {for (final p in asked) p['repo']};
      expect(repos.length, lessThan(30));
      expect(repos, isNot(contains('xpeta/otro-59')));
      // GitLab: «merge requests».
      await tester.scrollUntilVisible(
        row('work-repo-row-gitlab-demos/infra'),
        200,
        scrollable: find
            .descendant(
              of: _key('work-repo-list'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(tester);
      expect(
        find.descendant(
          of: row('work-repo-row-gitlab-demos/infra'),
          matching: find.text('2 issues · 1 merge request'),
        ),
        findsOneWidget,
      );
      slow.complete({'items': <Object>[], 'more': false});
      await endWork(tester);
    });

    testWidgets('con sesión en GitLab sale su sección', (tester) async {
      await _pump(tester, server: (env) => _forge(env, gitlab: true));
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      expect(find.text('GITLAB'), findsOneWidget);
      expect(_key('work-repo-row-gitlab-demos/infra'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('elegir otro repo lo lee por nombre y se recuerda por chat', (
      tester,
    ) async {
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      await _tap(tester, _key('work-repo-row-github-xpeta/hilos-prueba'));
      expect(_key('work-repo-picker'), findsNothing);
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hilos-prueba'),
        ),
        findsOneWidget,
      );
      expect(
        env.client
            .sent('issues.list')
            .where(
              (p) =>
                  p['repo'] == 'xpeta/hilos-prueba' && p['source'] == 'github',
            ),
        isNotEmpty,
      );
      // El mismo chat, abierto otra vez: sigue en ese repo.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, reuse: env);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hilos-prueba'),
        ),
        findsOneWidget,
      );
      // Otro chat de la misma carpeta: el repo de su carpeta.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, reuse: env, chat: 'chat-2');
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('un chat nuevo: lo elegido antes de guardarse sigue al '
        'recibir su sesión guardada', (tester) async {
      final env = await _pump(tester, chat: 'movil-1', panel: 'uno');
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      await _tap(tester, _key('work-repo-row-github-xpeta/hilos-prueba'));
      // El chat se guarda: el mismo panel, ahora con su sesión guardada.
      await _pump(tester, reuse: env, chat: 'guardado-1', panel: 'uno');
      // Reabierto más tarde por su sesión guardada.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, reuse: env, chat: 'guardado-1', panel: 'dos');
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hilos-prueba'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('el id del chat cambia mientras se lee el remoto: la '
        'elección guardada pasa a la sesión nueva y la vieja se queda', (
      tester,
    ) async {
      const choice = WorkChatRepo(
        source: 'github',
        repo: 'xpeta/hilos-prueba',
        url: 'https://github.com/xpeta/hilos-prueba',
      );
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      await WorkChatRepoMemory.write(env.connection.id, 'movil-2', choice);
      final slow = Completer<String?>();
      await _pump(
        tester,
        reuse: env,
        chat: 'movil-2',
        panel: 'uno',
        readRemote: () => slow.future,
      );
      await _pump(
        tester,
        reuse: env,
        chat: 'guardado-2',
        panel: 'uno',
        readRemote: () => slow.future,
      );
      slow.complete('git@github.com:xpeta/hermes-console.git');
      await settle(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hilos-prueba'),
        ),
        findsOneWidget,
      );
      expect(
        await WorkChatRepoMemory.read(env.connection.id, 'guardado-2'),
        choice,
      );
      expect(
        await WorkChatRepoMemory.read(env.connection.id, 'movil-2'),
        choice,
      );
      await endWork(tester);
    });

    testWidgets('al cambiar el id manda lo que ya se eligió bajo el id nuevo', (
      tester,
    ) async {
      const x = WorkChatRepo(source: 'github', repo: 'xpeta/viejo');
      const y = WorkChatRepo(source: 'github', repo: 'xpeta/nuevo');
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      await WorkChatRepoMemory.write(env.connection.id, 'a-1', x);
      await WorkChatRepoMemory.write(env.connection.id, 'b-1', y);
      await _pump(tester, reuse: env, chat: 'a-1', panel: 'p');
      await _pump(tester, reuse: env, chat: 'b-1', panel: 'p');
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/nuevo'),
        ),
        findsOneWidget,
      );
      expect(await WorkChatRepoMemory.read(env.connection.id, 'b-1'), y);
      await endWork(tester);
    });

    testWidgets('volver al repo de la carpeta no se deshace al cambiar el id', (
      tester,
    ) async {
      const x = WorkChatRepo(
        source: 'github',
        repo: 'xpeta/hilos-prueba',
        url: 'https://github.com/xpeta/hilos-prueba',
      );
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      await WorkChatRepoMemory.write(env.connection.id, 'a-2', x);
      await _pump(tester, reuse: env, chat: 'a-2', panel: 'p');
      await _pump(tester, reuse: env, chat: 'b-2', panel: 'p');
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      await _tap(tester, _key('work-repo-row-chat'));
      await _pump(tester, reuse: env, chat: 'c-2', panel: 'p');
      await settle(tester);
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      // Reabierto por el id nuevo: sigue en el de la carpeta.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, reuse: env, chat: 'c-2', panel: 'q');
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('un repo de GitLab dice «Merge requests» y su logo', (
      tester,
    ) async {
      final env = await _pump(tester, remote: 'git@gitlab.com:demos/infra.git');
      expect(find.text('Merge requests · 1'), findsOneWidget);
      expect(find.text('Pull requests · 1'), findsNothing);
      expect(env.client.sent('issues.list').map((p) => p['source']).toSet(), {
        'gitlab',
      });
      await _tap(tester, _key('work-chat-tab-prs'));
      final logo = find.descendant(
        of: _key('work-repo-selector'),
        matching: find.byType(ServiceBrandIcon),
      );
      expect(tester.widget<ServiceBrandIcon>(logo).slug, 'gitlab');
      expect(find.text('GitLab · repo de este chat'), findsOneWidget);
      await endWork(tester);
    });
  });

  group('3 · «Trabajar» pide al agente del chat que cree el hilo', () {
    const noPublish = 'Nada se publica en GitHub sin que lo confirmes.';

    void expectNoSheetNorNewThread(FakeWork env) {
      expect(find.byType(WorkNewScreen), findsNothing);
      // Lo crea el agente del chat con sus herramientas: aquí nada.
      expect(env.client.sent('work.create'), isEmpty);
      expect(env.client.sent('issues.comment'), isEmpty);
    }

    testWidgets('un issue: un mensaje corto al chat, sin hoja de agentes ni '
        '«Nuevo hilo»; «Nada se publica…» sigue dicho', (tester) async {
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-issues'));
      await _tap(tester, _key('work-forge-work-51'));
      expect(_asked, [
        'Crea un hilo para trabajar en el issue #51 de xpeta/hermes-console: '
            'Extensiones tarda en cargar '
            'https://github.com/xpeta/hermes-console/issues/51\n'
            'No publiques nada en GitHub sin que lo confirme.',
      ]);
      expectNoSheetNorNewThread(env);
      expect(find.textContaining(noPublish), findsOneWidget);
      expect(find.textContaining('Pedido al agente del chat.'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('una PR también: «la PR #46»', (tester) async {
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-forge-work-46'));
      expect(_asked, [
        'Crea un hilo para trabajar en la PR #46 de xpeta/hermes-console: '
            'Cambios con GitHub dentro '
            'https://github.com/xpeta/hermes-console/pull/46\n'
            'No publiques nada en GitHub sin que lo confirme.',
      ]);
      expectNoSheetNorNewThread(env);
      await endWork(tester);
    });

    testWidgets('GitLab: «la MR #46 de demos/infra» y nada en GitLab', (
      tester,
    ) async {
      final env = await _pump(
        tester,
        remote: 'git@gitlab.com:demos/infra.git',
        server: (env) {
          _forge(env, gitlab: true);
          // Lo que `glab` da de verdad: direcciones de GitLab.
          env.client.answers['issues.list'] = (p) => {
            'items': [
              {
                ..._item(46, 'Cambios con GitHub dentro', 'prs'),
                'url': 'https://gitlab.com/demos/infra/-/merge_requests/46',
              },
            ],
            'more': false,
          };
        },
      );
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-forge-work-46'));
      expect(_asked, hasLength(1));
      expect(
        _asked.single,
        startsWith(
          'Crea un hilo para trabajar en la MR #46 de demos/infra: '
          'Cambios con GitHub dentro '
          'https://gitlab.com/demos/infra/-/merge_requests/46\n',
        ),
      );
      expect(
        _asked.single,
        endsWith('\nNo publiques nada en GitLab sin que lo confirme.'),
      );
      expectNoSheetNorNewThread(env);
      expect(
        find.textContaining('Nada se publica en GitLab sin que lo confirmes.'),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('si el chat no lo envía, no dice «Pedido» (el motivo lo da '
        'el envío del chat, sin otro aviso encima)', (tester) async {
      _askOk = false;
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-issues'));
      await _tap(tester, _key('work-forge-work-51'));
      expect(_asked, hasLength(1));
      expect(find.textContaining('Pedido al agente del chat.'), findsNothing);
      expect(find.text('No se pudo enviar al chat.'), findsNothing);
      expectNoSheetNorNewThread(env);
      await endWork(tester);
    });
  });

  testWidgets('3 · «Trabajar» en un repo elegido a mano: el mensaje nombra ese '
      'repo, no el de la carpeta', (tester) async {
    final env = await _pump(tester);
    await _tap(tester, _key('work-chat-tab-issues'));
    await _tap(tester, _key('work-repo-selector'));
    await _tap(tester, _key('work-repo-row-github-xpeta/hilos-prueba'));
    await _tap(tester, _key('work-forge-work-51'));
    expect(_asked, hasLength(1));
    expect(
      _asked.single,
      startsWith(
        'Crea un hilo para trabajar en el issue #51 de xpeta/hilos-prueba: ',
      ),
    );
    expect(find.byType(WorkNewScreen), findsNothing);
    expect(env.client.sent('work.create'), isEmpty);
    await endWork(tester);
  });

  group('4 · detalle de una PR', () {
    testWidgets('«Pedir cambios», «Aprobar» y «Trabajar en esta PR»; aprobar '
        'pide un sí y envía prs.review', (tester) async {
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-forge-item-46'));
      expect(find.byType(WorkForgeDetailScreen), findsOneWidget);
      expect(_key('work-forge-request-changes'), findsOneWidget);
      expect(_key('work-forge-approve'), findsOneWidget);
      expect(find.text('Trabajar en esta PR'), findsOneWidget);
      await _tap(tester, _key('work-forge-approve'));
      expect(env.client.sent('prs.review'), isEmpty);
      await _tap(tester, find.text('Aprobar').last);
      final sent = env.client.sent('prs.review').single;
      expect(sent['event'], 'approve');
      expect(sent['number'], 46);
      expect(sent['folder'], _folder);
      // El aviso de «aprobada» se va antes del siguiente toque.
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      await _tap(tester, _key('work-forge-work-pr'));
      // «Trabajar en esta PR»: el mismo mensaje al chat, sin hoja.
      expect(_asked, [
        'Crea un hilo para trabajar en la PR #46 de xpeta/hermes-console: '
            'Cambios con GitHub dentro '
            'https://github.com/xpeta/hermes-console/pull/46\n'
            'No publiques nada en GitHub sin que lo confirme.',
      ]);
      expect(find.byType(WorkNewScreen), findsNothing);
      expect(env.client.sent('work.create'), isEmpty);
      await endWork(tester);
    });

    testWidgets('fusionar pide el bloqueo de la app', (tester) async {
      SharedPreferences.setMockInitialValues({'app_lock_enabled': true});
      debugWorkAppLock = AppLockService(await SharedPreferences.getInstance());
      final env = await _pump(tester);
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-forge-item-46'));
      await _tap(tester, _key('work-forge-merge'));
      await _tap(tester, _key('work-merge-merge'));
      await _tap(tester, find.text('Fusionar').last);
      expect(find.byType(LockScreen), findsOneWidget);
      expect(env.client.sent('prs.merge'), isEmpty);
      debugWorkAppLock = null;
      await endWork(tester);
    });
  });

  group('5 · estados', () {
    testWidgets('sin sesión en GitHub: una línea y «Abrir Conectores»', (
      tester,
    ) async {
      await _pump(
        tester,
        server: (env) => _forge(
          env,
          failure: const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.forgeSignedOut,
            message: 'gh auth login',
          ),
        ),
      );
      expect(_key('work-chat-cambios-tabs'), findsOneWidget);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(_key('work-forge-signed-out'), findsOneWidget);
      expect(find.text('GitHub no está conectado'), findsOneWidget);
      expect(_key('work-forge-open-connectors'), findsOneWidget);
      expect(find.text('Abrir Conectores'), findsOneWidget);
      // Como la maqueta 4: el estado vacío en el centro, sin selector.
      expect(_key('work-repo-selector'), findsNothing);
      final screen = tester.getSize(find.byType(Scaffold).first);
      final line = tester.getCenter(find.text('GitHub no está conectado'));
      expect((line.dx - screen.width / 2).abs(), lessThan(2));
      await endWork(tester);
    });

    testWidgets('sin sesión en un repo elegido a mano: el selector sigue, '
        'para volver al de la carpeta', (tester) async {
      await _pump(
        tester,
        server: (env) {
          _forge(env);
          final ok = env.client.answers['issues.list']!;
          env.client.answers['issues.list'] = (p) {
            if (p['repo'] != null) {
              throw const ConsoleAgentsRpcException(
                method: 'issues.list',
                code: -32000,
                reason: ConsoleAgentsRpcReason.forgeSignedOut,
                message: 'gh auth login',
              );
            }
            return ok(p);
          };
        },
      );
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-repo-selector'));
      await _tap(tester, _key('work-repo-row-github-xpeta/hilos-prueba'));
      expect(_key('work-forge-signed-out'), findsOneWidget);
      expect(_key('work-repo-selector'), findsOneWidget);
      await _tap(tester, _key('work-repo-selector'));
      await _tap(tester, _key('work-repo-row-chat'));
      expect(_key('work-forge-signed-out'), findsNothing);
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('al volver de Conectores con sesión, se lee otra vez', (
      tester,
    ) async {
      var signedIn = false;
      await _pump(
        tester,
        server: (env) {
          _forge(env);
          final ok = env.client.answers['issues.list']!;
          env.client.answers['issues.list'] = (p) {
            if (!signedIn) {
              throw const ConsoleAgentsRpcException(
                method: 'issues.list',
                code: -32000,
                reason: ConsoleAgentsRpcReason.forgeSignedOut,
                message: '',
              );
            }
            return ok(p);
          };
        },
      );
      await _tap(tester, _key('work-chat-tab-prs'));
      await _tap(tester, _key('work-forge-open-connectors'));
      signedIn = true;
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(tester);
      expect(_key('work-forge-signed-out'), findsNothing);
      expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
      expect(find.text('Pull requests · 1'), findsOneWidget);
      await endWork(tester);
      // Lo que «Conectores» dejó en marcha (sus lecturas) termina.
      await tester.pump(const Duration(minutes: 2));
    });

    testWidgets(
      'remoto sin leer en GitLab: GitHub lo rechaza y se lee GitLab',
      (tester) async {
        final env = await _pump(
          tester,
          remote: null,
          server: (env) {
            _forge(env);
            final ok = env.client.answers['issues.list']!;
            env.client.answers['issues.list'] = (p) {
              if (p['source'] == 'github') {
                throw const ConsoleAgentsRpcException(
                  method: 'issues.list',
                  code: -32000,
                  reason: ConsoleAgentsRpcReason.refused,
                  message: "this folder's remote is on gitlab",
                );
              }
              return ok(p);
            };
          },
        );
        expect(find.text('Merge requests · 1'), findsOneWidget);
        await _tap(tester, _key('work-chat-tab-prs'));
        expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
        expect(env.client.sent('issues.list').last['source'], 'gitlab');
        await endWork(tester);
      },
    );

    testWidgets('GitHub y GitLab rechazan los dos (gh falla): sigue en '
        'GitHub, con su error y reintento', (tester) async {
      final env = await _pump(
        tester,
        remote: null,
        server: (env) => _forge(
          env,
          failure: const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.refused,
            message: 'gh timed out',
          ),
        ),
      );
      expect(find.text('Pull requests'), findsOneWidget);
      expect(find.text('Merge requests'), findsNothing);
      await _tap(tester, _key('work-chat-tab-prs'));
      final logo = find.descendant(
        of: _key('work-repo-selector'),
        matching: find.byType(ServiceBrandIcon),
      );
      expect(tester.widget<ServiceBrandIcon>(logo).slug, 'github');
      expect(_key('work-forge-error'), findsOneWidget);
      expect(env.client.sent('issues.list').last['source'], 'github');
      final before = env.client.sent('issues.list').length;
      await _tap(tester, find.text('Reintentar'));
      expect(env.client.sent('issues.list').length, greaterThan(before));
      expect(env.client.sent('issues.list').last['source'], 'github');
      await endWork(tester);
    });

    testWidgets('una carpeta de GitLab con glab caído sigue en GitLab', (
      tester,
    ) async {
      await _pump(
        tester,
        remote: null,
        server: (env) {
          _forge(env);
          env.client.answers['issues.list'] = (p) =>
              throw ConsoleAgentsRpcException(
                method: 'issues.list',
                code: -32000,
                reason: ConsoleAgentsRpcReason.refused,
                message: p['source'] == 'github'
                    ? "this folder's remote is on gitlab"
                    : 'glab timed out',
              );
        },
      );
      expect(find.text('Merge requests'), findsOneWidget);
      expect(find.text('Pull requests'), findsNothing);
      await endWork(tester);
    });

    testWidgets('una carpeta fuera de las raíces: solo «Cambios»', (
      tester,
    ) async {
      await _pump(
        tester,
        remote: null,
        server: (env) => _forge(
          env,
          failure: const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.forbiddenCwd,
            message: '',
          ),
        ),
      );
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      await endWork(tester);
    });

    testWidgets('un plugin de agentes sin forjas: solo «Cambios», sin '
        'segmentos (como sin remoto)', (tester) async {
      final env = FakeWork(
        features: [
          for (final word in FakeConsoleAgentsServer.allFeatures)
            if (word != 'issues') word,
        ],
      );
      await _pump(tester, reuse: env);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      expect(_key('work-forge-unavailable'), findsNothing);
      expect(env.client.sent('issues.list'), isEmpty);
      await endWork(tester);
    });

    testWidgets('un servidor sin plugin de agentes: lo mismo', (tester) async {
      final env = FakeWork(features: const ['needs']);
      await _pump(tester, reuse: env);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      expect(_key('work-forge-unavailable'), findsNothing);
      await endWork(tester);
    });

    testWidgets('si el plugin no responde al abrir, no dice que falta: lo '
        'dice con reintento', (tester) async {
      var up = false;
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      final hub = ConsoleAgentsHub(
        healthProbe: (_) async => up,
        healthRetry: Duration.zero,
        bearerSource: (_) => (
          bearer: ({bool forceRefresh = false}) async => 'tok',
          close: () {},
        ),
        clientFactory: (_, _, _) => env.client,
      );
      await _pump(tester, reuse: env, hub: hub);
      expect(_key('work-chat-cambios-tabs'), findsOneWidget);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.text(
          'No se pudo conectar con el plugin de agentes de este servidor.',
        ),
        findsOneWidget,
      );
      up = true;
      await _tap(tester, _key('work-forge-unavailable-retry'));
      expect(_key('work-forge-unavailable'), findsNothing);
      expect(_key('work-repo-selector'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('si el plugin no responde y el remoto de la carpeta no se '
        'puede leer (sin rutas de archivos), solo «Cambios»', (tester) async {
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      final hub = ConsoleAgentsHub(
        healthProbe: (_) async => false,
        healthRetry: Duration.zero,
        bearerSource: (_) => (
          bearer: ({bool forceRefresh = false}) async => 'tok',
          close: () {},
        ),
        clientFactory: (_, _, _) => env.client,
      );
      await _pump(tester, reuse: env, hub: hub, remote: null);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      expect(_key('work-forge-unavailable'), findsNothing);
      await endWork(tester);
    });

    testWidgets('sin respuesta del plugin, una carpeta de GitLab dice «Merge '
        'requests»; una sin remoto de forja, o sin poder leerlo, solo '
        '«Cambios»', (tester) async {
      Widget tabs(String key, String? url) => workApp(
        Scaffold(
          body: WorkForgeUnavailableTabs(
            key: ValueKey(key),
            changes: const Text('los cambios'),
            readRemote: () async => url,
          ),
        ),
      );
      await tester.pumpWidget(tabs('a', 'git@gitlab.com:demos/infra.git'));
      await settle(tester);
      expect(find.text('Merge requests'), findsOneWidget);
      expect(find.text('Pull requests'), findsNothing);
      await tester.pumpWidget(tabs('b', '/srv/git/infra.git'));
      await settle(tester);
      expect(find.text('los cambios'), findsOneWidget);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      await tester.pumpWidget(tabs('c', null));
      await settle(tester);
      expect(find.text('los cambios'), findsOneWidget);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
    });

    testWidgets(
      'sin respuesta del plugin, hasta leer el remoto solo «Cambios»; '
      'si es de forja salen los segmentos sin montar «Cambios» otra vez',
      (tester) async {
        _Counted.made = 0;
        final read = Completer<String?>();
        await tester.pumpWidget(
          workApp(
            Scaffold(
              body: WorkForgeUnavailableTabs(
                changes: const _Counted(),
                folder: '/srv/a',
                readRemote: () => read.future,
              ),
            ),
          ),
        );
        await settle(tester);
        expect(_key('work-chat-cambios-tabs'), findsNothing);
        expect(find.text('los cambios'), findsOneWidget);
        expect(_Counted.made, 1);
        read.complete('git@github.com:xpeta/hermes-console.git');
        await settle(tester);
        expect(_key('work-chat-cambios-tabs'), findsOneWidget);
        expect(_Counted.made, 1);
      },
    );

    testWidgets('una conexión que no puede usar el plugin dice por qué, sin '
        'un «Reintentar» que nunca sirve', (tester) async {
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      await _pump(tester, reuse: env, hub: _NoSignInHub());
      expect(_key('work-chat-cambios-tabs'), findsOneWidget);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.text(
          'Esta conexión no puede usar los agentes del servidor. Vuelve a '
          'entrar con el inicio de sesión de la app.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'No se pudo conectar con el plugin de agentes de este servidor.',
        ),
        findsNothing,
      );
      expect(_key('work-forge-unavailable-retry'), findsNothing);
      await endWork(tester);
    });

    testWidgets('una sesión rechazada dice por qué y deja reintentar tras '
        'volver a entrar', (tester) async {
      final env = FakeWork(
        features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
      );
      await _pump(tester, reuse: env, hub: _RejectedHub());
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(_key('work-forge-unavailable'), findsOneWidget);
      expect(_key('work-forge-unavailable-retry'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('sin respuesta del plugin, al cambiar el chat de carpeta se '
        'lee su remoto otra vez', (tester) async {
      Widget tabs(String folder, String url) => workApp(
        Scaffold(
          body: WorkForgeUnavailableTabs(
            changes: const Text('los cambios'),
            folder: folder,
            readRemote: () async => url,
          ),
        ),
      );
      await tester.pumpWidget(tabs('/srv/a', '/srv/git/infra.git'));
      await settle(tester);
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      await tester.pumpWidget(tabs('/srv/b', 'git@gitlab.com:demos/infra.git'));
      await settle(tester);
      expect(_key('work-chat-cambios-tabs'), findsOneWidget);
      expect(find.text('Merge requests'), findsOneWidget);
      await tester.pumpWidget(
        tabs('/srv/c', 'git@github.com:xpeta/hermes-console.git'),
      );
      await settle(tester);
      expect(find.text('Pull requests'), findsOneWidget);
      expect(find.text('Merge requests'), findsNothing);
    });

    testWidgets('sin remoto: solo «Cambios», sin segmentos', (tester) async {
      await _pump(
        tester,
        remote: null,
        server: (env) => _forge(
          env,
          failure: const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.notARepo,
            message: '',
          ),
        ),
      );
      expect(_key('work-chat-cambios-tabs'), findsNothing);
      expect(_key('work-repo-selector'), findsNothing);
      await endWork(tester);
    });

    testWidgets('si el .git leído no es el del servidor, manda el servidor', (
      tester,
    ) async {
      await _pump(tester, remote: 'git@github.com:xpeta/dotfiles.git');
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('sin leer el remoto, el repo sale de la URL de sus items', (
      tester,
    ) async {
      await _pump(tester, remote: null);
      expect(find.text('Pull requests · 1'), findsOneWidget);
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(
        find.descendant(
          of: _key('work-repo-selector'),
          matching: find.text('xpeta/hermes-console'),
        ),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('un error con reintento', (tester) async {
      var fail = true;
      final env = await _pump(
        tester,
        server: (env) {
          _forge(env);
          final ok = env.client.answers['issues.list']!;
          env.client.answers['issues.list'] = (p) {
            if (fail) {
              throw const ConsoleAgentsRpcException(
                method: 'issues.list',
                code: -32000,
                reason: ConsoleAgentsRpcReason.internal,
                message: '',
              );
            }
            return ok(p);
          };
        },
      );
      await _tap(tester, _key('work-chat-tab-prs'));
      expect(_key('work-forge-error'), findsOneWidget);
      fail = false;
      final before = env.client.sent('issues.list').length;
      await _tap(tester, find.text('Reintentar'));
      expect(env.client.sent('issues.list').length, greaterThan(before));
      expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
      await endWork(tester);
    });
  });
}
