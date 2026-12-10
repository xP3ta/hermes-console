// L10 (the owner, 5 Dec, captura del Fold 14:10): «Cambios» sigue a los hilos
// del chat aunque el chat esté en otra carpeta. Un chat en ~/.hermes (no
// es un repositorio) cuyos agentes trabajan en otros clones decía «Este
// chat aún no trabaja en ningún repositorio» y ofrecía crear uno en
// ~/.hermes: solo colgaban los hilos con `work.folder == carpeta del chat`.
// m1472 (el propietario, 6 Dec): una sola pantalla; el hilo que trabaja es «Este
// hilo» y los demás entran en «Todos los hilos», sin chip por agente.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart'
    show WorkForgeDetailScreen;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_cambios_parts.dart'
    show GitRemoteCopy;
import 'package:hermes_android/core/screens/git_cambios_view.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/l10n/app_localizations_es.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

final Strings _s = StringsEs();

/// La carpeta del chat de la captura: el hogar de Hermes, sin git.
const _home = '/home/me/.hermes';

/// El clon donde trabaja el agente del chat, y la copia de su hilo.
const _clone = '/home/me/hermes-console-wt/r150-l10';
const _copy = '/home/me/hermes-console-wt/r150-l10/.worktrees/l10-4f2a';

/// El chat de la captura y otro chat cualquiera.
const _chat = 'chat_hermes_home';
const _other = 'chat_otro';

Finder _key(String key) => find.byKey(ValueKey(key));

/// Git del servidor: el hogar de Hermes no es un repositorio; el resto sí.
class _Server extends FakeGitHubGateway {
  _Server()
    : super(
        status: const GitRepoStatus(branch: 'hermes/l10', changed: 1),
        files: const [
          GitReviewFile(path: 'lib/work_changes_panel.dart', added: 9),
        ],
      );

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    final status = await super.gitRepoStatus(repoPath);
    return repoPath == _home || repoPath.startsWith('$_home/') ? null : status;
  }
}

/// Un hilo nacido en [session], que trabaja en [folder] con su [copy].
Map<String, dynamic> _thread(
  String id,
  String title,
  String agentSession,
  String phase, {
  required String session,
  String folder = _clone,
  String? copy = _copy,
}) => tThread(id, title, agentSession, phase)
  ..['origin'] = {'kind': 'chat', 'session': session}
  ..['folder'] = folder
  ..['changes'] = {'files': 1, 'dirty': 1}
  ..['worktree'] = copy == null
      ? null
      : {
          'path': copy,
          'branch': 'hermes/l10',
          'base': 'main',
          'repo_root': folder,
        };

Future<FakeWork> _pumpChat(
  WidgetTester tester,
  List<Map<String, dynamic>> threads, {
  Size size = const Size(412, 915),
  void Function(FakeWork env)? server,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, threads);
  server?.call(env);
  final gateway = _Server();
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: WorkChatCambiosPanel(
          connection: env.connection,
          hub: env.hub,
          folder: _home,
          sessions: const {_chat},
          changes: GitHubScreen(
            gateway: gateway,
            connectionId: env.connection.id,
            repoPath: _home,
            agentSaves: true,
            // Este servidor sabría hacer `git init` por SSH.
            findGitInit: () async => (_) async {},
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

/// El `gh` del servidor (doble): una PR y una issue del repositorio que
/// se lea, o [failure] al leerlas.
void _forge(FakeWork env, {Object? failure}) {
  env.client.answers['issues.list'] = (p) {
    if (failure != null) throw failure;
    return p['kind'] == 'prs'
        ? {
            'items': [
              {
                'number': 42,
                'title': 'Arreglar caducidad',
                'state': 'open',
                'url': 'https://github.com/acme/tienda/pull/42',
                'author': 'me',
              },
            ],
            'more': false,
          }
        : {
            'items': [
              {
                'number': 41,
                'title': 'La sesión caduca a las 2 horas',
                'state': 'open',
                'url': 'https://github.com/acme/tienda/issues/41',
                'author': 'ana',
              },
            ],
            'more': false,
          };
  };
}

/// The one «Cambios» on screen.
GitCambiosView _view(WidgetTester tester) =>
    tester.widget<GitCambiosView>(find.byType(GitCambiosView));

/// The folders it reads («Todos los hilos»).
List<String> _paths(WidgetTester tester) => [
  for (final source in _view(tester).sources) source.repoPath,
];

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
    debugWorkChangesGateway = (_) => _Server();
  });
  tearDown(() => debugWorkChangesGateway = null);

  group('A · chat en ~/.hermes, su hilo trabaja en otro clon', () {
    testWidgets('«Cambios» enseña la copia del hilo del chat, con su agente, '
        'y no ofrece crear un repositorio en ~/.hermes', (tester) async {
      await _pumpChat(tester, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
      ]);
      int count(Finder finder) => finder.evaluate().length;
      // Todo a la vez, para que el rojo diga cada cifra.
      expect(
        {
          'copia del hilo': _paths(tester).contains(_copy),
          'este hilo': _view(tester).hereId,
          'filtro': count(_key('cambios-filter')),
          'chips': count(_key('work-changes-chips')),
          'sin git': count(_key('cambios-no-git')),
          'crear repositorio': count(_key('git-no-repo-create')),
        },
        {
          'copia del hilo': true,
          'este hilo': tWorking,
          'filtro': 1,
          'chips': 0,
          'sin git': 0,
          'crear repositorio': 0,
        },
      );
      await endWork(tester);
    });

    testWidgets('el hilo de otro chat, en otro clon, no entra', (tester) async {
      await _pumpChat(tester, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _other,
        ),
      ]);
      expect(_paths(tester), isNot(contains(_copy)));
      expect(_key('work-changes-chips'), findsNothing);
      // Sin hilos, el chat: «Esta carpeta no usa git», sin filtro ni
      // «Crear repositorio» en ~/.hermes.
      expect(_key('cambios-no-git'), findsOneWidget);
      expect(_key('cambios-filter'), findsNothing);
      expect(_key('git-no-repo-create'), findsNothing);
      await endWork(tester);
    });
  });

  group('B · el origen: el hilo activo del chat', () {
    testWidgets('dos agentes: «Este hilo» es el que trabaja ahora; el otro '
        'entra en «Todos los hilos»', (tester) async {
      final env = await _pumpChat(tester, [
        // El primero del feed (tocado después) es de Codex y está
        // parado; el de Claude Code trabaja.
        _thread(
            tStopped,
            tStoppedTitle,
            tStoppedSession,
            'stopped',
            session: _chat,
            folder: '/home/me/otro-clon',
            copy: '/home/me/otro-clon/.worktrees/parado',
          )
          ..['updated_at'] = 1795900000
          ..['agents'] = [
            {
              ...((tThread(tStopped, '', tStoppedSession, 'stopped')['agents']
                          as List)
                      .first
                  as Map<String, dynamic>),
              'agent': 'codex',
              'label': 'Codex',
              'mark': 'codex-color.svg',
            },
          ],
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
      ]);
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      expect(feed.works.first.id, tStopped);
      expect(_key('work-changes-chips'), findsNothing);
      expect(_view(tester).hereId, tWorking);
      expect(find.text(_s.hilBranchUnsaved('hermes/l10', 0)), findsOneWidget);
      expect(find.textContaining(tWorkingTitle), findsNothing);
      expect(_paths(tester), [
        _home,
        '/home/me/otro-clon/.worktrees/parado',
        _copy,
      ]);
      await endWork(tester);
    });

    testWidgets('chat que sí es repositorio: «Todos los hilos» lleva también '
        'la copia del hilo que trabaja en otro clon', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      serve(env, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
      ]);
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkChatCambiosPanel(
              connection: env.connection,
              hub: env.hub,
              folder: '/home/me/tienda',
              sessions: const {_chat},
              changes: GitHubScreen(
                gateway: _Server(),
                connectionId: env.connection.id,
                repoPath: '/home/me/tienda',
                agentSaves: true,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(_key('work-changes-chips'), findsNothing);
      expect(_paths(tester), ['/home/me/tienda', _copy]);
      expect(_view(tester).hereId, tWorking);
      await tester.tap(find.text(_s.cmbAllThreads));
      await settle(tester);
      expect(
        _key('cambios-file-chat-lib/work_changes_panel.dart'),
        findsOneWidget,
      );
      expect(
        _key('cambios-file-$tWorking-lib/work_changes_panel.dart'),
        findsOneWidget,
      );
      await endWork(tester);
    });

    testWidgets('un hilo del chat en otro ordenador (SSH) se lee por '
        'work.git, nunca con el Git de este servidor', (tester) async {
      final local = <String>[];
      final env = await _pumpChat(
        tester,
        [
          _thread(
            tWorking,
            tWorkingTitle,
            tWorkingSession,
            'working',
            session: _chat,
          )..['host'] = {'id': 'fold', 'kind': 'ssh', 'label': 'Fold'},
        ],
        server: (env) => env.client.answers['work.git'] = (p) =>
            p['op'] == 'list'
            ? FakeConsoleAgentsServer.resultOf('work.git')
            : {},
      );
      // Lo que leería el Git de este servidor sobre la ruta del otro.
      for (final source in _view(tester).sources) {
        if (source.gateway is! GitRemoteCopy) local.add(source.repoPath);
      }
      int count(Finder finder) => finder.evaluate().length;
      expect(
        {
          'copia leída con el Git local': local.contains(_copy),
          'llamadas work.git': env.client.sent('work.git').isNotEmpty,
          'copia del hilo': _paths(tester).contains(_copy),
          'sin git': count(_key('cambios-no-git')),
        },
        {
          'copia leída con el Git local': false,
          'llamadas work.git': true,
          'copia del hilo': true,
          'sin git': 0,
        },
      );
      await endWork(tester);
    });

    testWidgets('el ⋯ cuenta lo mismo que el panel', (tester) async {
      final env = FakeWork();
      serve(env, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
        _thread(
          tAsking,
          tAskingTitle,
          tAskingSession,
          'asking',
          session: _other,
          folder: '/home/me/ajeno',
          copy: '/home/me/ajeno/.worktrees/x',
        ),
      ]);
      await tester.pumpWidget(const SizedBox());
      final feed = WorkFeed.acquire(env.connection, hub: env.hub);
      addTearDown(feed.release);
      await settle(tester);
      expect(feed.works, hasLength(2));
      // Sin las sesiones del chat, como hasta ahora: nada.
      expect(workCambiosCount(null, feed.works, _home), isNull);
      expect(
        workCambiosCount(null, feed.works, _home, sessions: const {_chat}),
        1,
      );
      await endWork(tester);
    });
  });

  group('C · PR e issues revisables desde «Cambios»', () {
    testWidgets('el hilo de otro clon trae las PR e issues de su repositorio; '
        'una fila abre el detalle y se comenta (con el doble, nunca GitHub)', (
      tester,
    ) async {
      final env = await _pumpChat(tester, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
      ], server: _forge);
      int count(Finder finder) => finder.evaluate().length;
      expect(
        {
          'fila PR': count(_key('git-repo-prs')),
          'fila issues': count(_key('git-repo-issues')),
        },
        {'fila PR': 1, 'fila issues': 1},
      );
      // Leídas del repositorio del hilo, no de ~/.hermes.
      expect(
        env.client
            .sent('issues.list')
            .where((p) => p['work'] == tWorking)
            .map((p) => p['kind'])
            .toSet(),
        {'prs', 'issues'},
      );
      await tester.tap(_key('git-repo-prs'));
      await settle(tester);
      await tester.tap(_key('git-repo-prs-0'));
      await settle(tester);
      final detail = find.byType(WorkForgeDetailScreen);
      expect(detail, findsOneWidget);
      expect(tester.widget<WorkForgeDetailScreen>(detail).item.number, 42);
      expect(tester.widget<WorkForgeDetailScreen>(detail).workId, tWorking);
      // Comentar: la ruta de escritura que Console ya usa, contra el doble.
      await tester.tap(_key('work-forge-comment'));
      await settle(tester);
      await tester.enterText(_key('work-text-field'), 'Revisado desde Cambios');
      await tester.pump();
      await tester.tap(_key('work-text-confirm'));
      await settle(tester);
      final sent = env.client.sent('issues.comment').single;
      expect(sent['work'], tWorking);
      expect(sent['number'], 42);
      expect(sent['kind'], 'prs');
      expect(sent['body'], 'Revisado desde Cambios');
      await endWork(tester);
    });

    testWidgets('los títulos de PR e issues pasan por gitSafeText, como las '
        'PR del Dashboard', (tester) async {
      await _pumpChat(
        tester,
        [
          _thread(
            tWorking,
            tWorkingTitle,
            tWorkingSession,
            'working',
            session: _chat,
          ),
        ],
        server: (env) => env.client.answers['issues.list'] = (p) => {
          'items': [
            {
              'number': 7,
              'title': 'Clonar https://user:s3cr3tpass@github.com/o/r.git',
              'state': 'open',
            },
          ],
          'more': false,
        },
      );
      await tester.tap(_key('git-repo-prs'));
      await tester.tap(_key('git-repo-issues'));
      await settle(tester);
      bool leaks(String id) => find
          .descendant(
            of: _key('git-repo-$id-0'),
            matching: find.textContaining('s3cr3tpass'),
          )
          .evaluate()
          .isNotEmpty;
      expect(
        {'PR': leaks('prs'), 'issue': leaks('issues')},
        {'PR': false, 'issue': false},
      );
      await endWork(tester);
    });

    testWidgets('una issue del hilo abre su detalle', (tester) async {
      await _pumpChat(tester, [
        _thread(
          tWorking,
          tWorkingTitle,
          tWorkingSession,
          'working',
          session: _chat,
        ),
      ], server: _forge);
      await tester.tap(_key('git-repo-issues'));
      await settle(tester);
      await tester.tap(_key('git-repo-issues-0'));
      await settle(tester);
      final detail = find.byType(WorkForgeDetailScreen);
      expect(detail, findsOneWidget);
      expect(tester.widget<WorkForgeDetailScreen>(detail).kind, 'issues');
      expect(tester.widget<WorkForgeDetailScreen>(detail).item.number, 41);
      await endWork(tester);
    });

    testWidgets('sin sesión en GitHub: una fila lleva a Conexiones', (
      tester,
    ) async {
      await _pumpChat(
        tester,
        [
          _thread(
            tWorking,
            tWorkingTitle,
            tWorkingSession,
            'working',
            session: _chat,
          ),
        ],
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
      expect(_key('git-repo-prs'), findsNothing);
      expect(_key('git-repo-forge'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('un fallo de un momento no manda a Conexiones', (tester) async {
      await _pumpChat(
        tester,
        [
          _thread(
            tWorking,
            tWorkingTitle,
            tWorkingSession,
            'working',
            session: _chat,
          ),
        ],
        server: (env) => _forge(
          env,
          failure: const ConsoleAgentsRpcException(
            method: 'issues.list',
            code: -32000,
            reason: ConsoleAgentsRpcReason.rateLimited,
            message: 'API rate limit exceeded',
          ),
        ),
      );
      expect(_paths(tester), contains(_copy));
      expect(_key('git-repo-forge'), findsNothing);
      expect(_key('git-repo-prs'), findsNothing);
      await endWork(tester);
    });

    testWidgets('chat que es repositorio: su PR (m1474: en el segmento «Pull '
        'requests», no como fila) abre el detalle', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      serve(env, const []);
      _forge(env);
      final gateway = _Server();
      await tester.pumpWidget(
        workApp(
          Scaffold(
            body: WorkChatCambiosPanel(
              connection: env.connection,
              hub: env.hub,
              folder: '/home/me/tienda',
              sessions: const {_chat},
              changes: GitHubScreen(
                gateway: gateway,
                connectionId: env.connection.id,
                repoPath: '/home/me/tienda',
                agentSaves: true,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      // La carpeta del chat ya no lleva sus PR como filas plegadas.
      expect(_key('git-repo-prs'), findsNothing);
      await tester.tap(_key('work-chat-tab-prs'));
      await settle(tester);
      await tester.tap(_key('work-forge-item-42'));
      await settle(tester);
      final detail = find.byType(WorkForgeDetailScreen);
      expect(detail, findsOneWidget);
      expect(tester.widget<WorkForgeDetailScreen>(detail).item.number, 42);
      expect(
        env.client.sent('issues.view').single['folder'],
        '/home/me/tienda',
      );
      await endWork(tester);
    });
  });

  group('A · «Crear repositorio» nunca en el hogar de Hermes', () {
    Future<void> pumpGit(WidgetTester tester, String folder) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        workApp(
          GitHubScreen(
            gateway: FakeGitHubGateway(status: null),
            connectionId: 'c1',
            repoPath: folder,
            agentSaves: true,
            onChooseFolder: () {},
            findGitInit: () async => (_) async {},
          ),
        ),
      );
      await settle(tester);
    }

    for (final folder in [_home, '$_home/', '$_home/plugin-data/notas']) {
      testWidgets('$folder: sin botón de crear, con «Elegir carpeta»', (
        tester,
      ) async {
        await pumpGit(tester, folder);
        expect(_key('cambios-no-git'), findsOneWidget);
        expect(_key('git-no-repo-create'), findsNothing);
        expect(_key('git-no-repo-folder-pick'), findsOneWidget);
      });
    }

    testWidgets('otra carpeta sin git sí lo ofrece', (tester) async {
      await pumpGit(tester, '/home/me/notas');
      expect(_key('git-no-repo-create'), findsOneWidget);
    });
  });
}
