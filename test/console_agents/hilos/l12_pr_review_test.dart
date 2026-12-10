// L12: aprobar o pedir cambios en una PR desde su detalle (el que abre
// «Cambios»), con la ruta `prs.review` del plugin. Todo contra el doble de
// transporte (`FakeWorkClient`): nunca se escribe en GitHub.
//
// - «Aprobar» pide un sí antes de enviar; «Pedir cambios» pide un texto
//   obligatorio (el diálogo, con la nota de publicación, es la
//   confirmación). «Comentar» es el de siempre (`issues.comment`).
// - GitLab no tiene «pedir cambios» en glab: el botón no sale.
// - Un rechazo del servidor se dice claro; un plugin sin `prs.review`
//   (-32601, el doble lo da para todo método sin fixture) también, y la
//   pantalla sigue entera.
// - Sin recargar: tras revisar no se vuelve a pedir `issues.view`.
// - Una sola acción primaria (FilledButton) en la barra.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _folder = '/home/me/work/tienda';

Finder _key(String key) => find.byKey(ValueKey(key));

/// [text] dentro del diálogo de confirmación (el botón de la barra puede
/// decir lo mismo).
Finder _inConfirm(String text) => find.descendant(
  of: _key('hermes-confirm-dialog'),
  matching: find.text(text),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

Map<String, dynamic> _view({String state = 'open'}) {
  final view = FakeConsoleAgentsServer.resultOf('issues.view');
  (view['item'] as Map<String, dynamic>)['state'] = state;
  return view;
}

/// El detalle de la PR #42 del fixture, en [source].
Future<FakeWork> _open(
  WidgetTester tester, {
  String source = 'github',
  bool readOnly = false,
  String state = 'open',
  void Function(FakeWork env)? server,
}) async {
  final env = FakeWork(readOnly: readOnly);
  env.client.answers['issues.view'] = (_) => _view(state: state);
  server?.call(env);
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  expect(feed.state, WorkFeedState.ready);
  final item = ForgeDetail.fromJson(_view(state: state))!.item;
  await tester.pumpWidget(
    workApp(
      WorkForgeDetailScreen(
        connection: env.connection,
        feed: feed,
        hub: env.hub,
        folder: _folder,
        source: source,
        kind: 'prs',
        item: item,
      ),
    ),
  );
  await settle(tester);
  return env;
}

/// Lo que se ve de la revisión: los botones y el aviso.
Map<String, int> _seen(List<String> keys) => {
  for (final key in keys) key: _key(key).evaluate().length,
};

/// Git del servidor para el caso de «Cambios»: ~/.hermes no es repositorio.
class _Server extends FakeGitHubGateway {
  _Server()
    : super(
        status: const GitRepoStatus(branch: 'hermes/l12', changed: 1),
        files: const [GitReviewFile(path: 'lib/a.dart', added: 1)],
      );

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    final status = await super.gitRepoStatus(repoPath);
    return repoPath.startsWith('/home/me/.hermes') ? null : status;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });

  group('Aprobar', () {
    testWidgets('pide un sí; cancelar no envía y confirmar envía '
        'prs.review approve con confirm', (tester) async {
      final env = await _open(
        tester,
        server: (env) =>
            env.client.answers['prs.review'] = (_) => {'reviewed': 'approve'},
      );
      expect(_key('work-forge-approve'), findsOneWidget);
      await _tap(tester, _key('work-forge-approve'));
      expect(_key('hermes-confirm-dialog'), findsOneWidget);
      await _tap(tester, _inConfirm('Cancelar'));
      expect(env.client.sent('prs.review'), isEmpty);

      final views = env.client.sent('issues.view').length;
      await _tap(tester, _key('work-forge-approve'));
      await _tap(tester, _inConfirm('Aprobar'));
      expect(env.client.sent('prs.review'), [
        {
          'folder': _folder,
          'source': 'github',
          'number': 42,
          'event': 'approve',
          'confirm': true,
        },
      ]);
      expect(find.text('Aprobada.'), findsOneWidget);
      // Sin recargar la pantalla: ni otra lectura ni el cargador.
      expect(env.client.sent('issues.view').length, views);
      expect(find.text('Arreglar caducidad'), findsOneWidget);
      await endWork(tester);
    });
  });

  group('Pedir cambios', () {
    testWidgets('el texto es obligatorio y se envía como request_changes', (
      tester,
    ) async {
      final env = await _open(
        tester,
        server: (env) => env.client.answers['prs.review'] = (_) => {
          'reviewed': 'request_changes',
        },
      );
      await _tap(tester, _key('work-forge-request-changes'));
      // Vacío: «Publicar» no se puede pulsar.
      await _tap(tester, _key('work-text-confirm'));
      expect(env.client.sent('prs.review'), isEmpty);
      expect(_key('work-text-field'), findsOneWidget);

      await tester.enterText(_key('work-text-field'), 'Falta la prueba');
      await tester.pump();
      await _tap(tester, _key('work-text-confirm'));
      expect(env.client.sent('prs.review'), [
        {
          'folder': _folder,
          'source': 'github',
          'number': 42,
          'event': 'request_changes',
          'body': 'Falta la prueba',
          'confirm': true,
        },
      ]);
      expect(find.text('Cambios pedidos.'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('GitLab: hay «Aprobar» y no «Pedir cambios»', (tester) async {
      await _open(tester, source: 'gitlab');
      expect(
        _seen(['work-forge-approve', 'work-forge-request-changes']),
        {'work-forge-approve': 1, 'work-forge-request-changes': 0},
      );
      await endWork(tester);
    });
  });

  group('errores', () {
    testWidgets('un rechazo del servidor se dice claro y la pantalla sigue', (
      tester,
    ) async {
      final env = await _open(
        tester,
        server: (env) => env.client.answers['prs.review'] = (_) =>
            throw const ConsoleAgentsRpcException(
              method: 'prs.review',
              code: -32000,
              reason: ConsoleAgentsRpcReason.refused,
              message: 'Can not approve your own pull request',
            ),
      );
      await _tap(tester, _key('work-forge-approve'));
      await _tap(tester, _inConfirm('Aprobar'));
      expect(env.client.sent('prs.review'), hasLength(1));
      expect(
        find.text(
          'GitHub no ha aceptado la revisión: '
          'Can not approve your own pull request',
        ),
        findsOneWidget,
      );
      expect(find.text('Arreglar caducidad'), findsOneWidget);
      expect(_key('work-forge-approve'), findsOneWidget);
      await endWork(tester);
    });

    testWidgets('un plugin sin prs.review (-32601) lo dice y no rompe', (
      tester,
    ) async {
      // El doble responde -32601 a todo método sin fixture ni respuesta.
      final env = await _open(tester);
      await _tap(tester, _key('work-forge-approve'));
      await _tap(tester, _inConfirm('Aprobar'));
      expect(env.client.sent('prs.review'), hasLength(1));
      expect(
        find.text(
          'Este servidor aún no sabe aprobar ni pedir cambios. '
          'Actualiza el plugin Console Agents.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Arreglar caducidad'), findsOneWidget);
      // Fusionar y comentar siguen; la revisión ya no se ofrece.
      expect(
        _seen([
          'work-forge-merge',
          'work-forge-comment',
          'work-forge-approve',
          'work-forge-request-changes',
        ]),
        {
          'work-forge-merge': 1,
          'work-forge-comment': 1,
          'work-forge-approve': 0,
          'work-forge-request-changes': 0,
        },
      );
      await endWork(tester);
    });
  });

  group('barra', () {
    testWidgets('una sola acción primaria y botones de 48 dp', (tester) async {
      await _open(tester);
      final bar = <String>[
        'work-forge-comment',
        'work-forge-request-changes',
        'work-forge-approve',
        'work-forge-review',
        'work-forge-merge',
      ];
      expect(_seen(bar), {for (final key in bar) key: 1});
      expect(find.byType(FilledButton), findsOneWidget);
      for (final key in bar) {
        final size = tester.getSize(_key(key));
        expect(
          size.height >= 48 && size.width >= 48,
          isTrue,
          reason: '$key: $size',
        );
      }
      await endWork(tester);
    });

    testWidgets('PR cerrada o conexión de solo lectura: sin revisión', (
      tester,
    ) async {
      await _open(tester, state: 'closed');
      expect(
        _seen(['work-forge-approve', 'work-forge-request-changes']),
        {'work-forge-approve': 0, 'work-forge-request-changes': 0},
      );
      await endWork(tester);
      await _open(tester, readOnly: true);
      expect(
        _seen(['work-forge-approve', 'work-forge-request-changes']),
        {'work-forge-approve': 0, 'work-forge-request-changes': 0},
      );
      await endWork(tester);
    });
  });

  testWidgets('desde «Cambios»: la PR del hilo se aprueba donde trabaja el '
      'hilo (work), con el doble', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugWorkChangesGateway = (_) => _Server();
    addTearDown(() => debugWorkChangesGateway = null);
    final env = FakeWork();
    serve(env, [
      tThread(tWorking, tWorkingTitle, tWorkingSession, 'working')
        ..['origin'] = {'kind': 'chat', 'session': 'chat_l12'}
        ..['folder'] = '/home/me/clon'
        ..['changes'] = {'files': 1, 'dirty': 1}
        ..['worktree'] = {
          'path': '/home/me/clon/.worktrees/l12',
          'branch': 'hermes/l12',
          'base': 'main',
          'repo_root': '/home/me/clon',
        },
    ]);
    env.client.answers['issues.list'] = (p) => {
      'items': [
        if (p['kind'] == 'prs')
          {
            'number': 42,
            'title': 'Arreglar caducidad',
            'state': 'open',
            'url': 'https://github.com/acme/tienda/pull/42',
            'author': 'me',
          },
      ],
      'more': false,
    };
    env.client.answers['prs.review'] = (_) => {'reviewed': 'approve'};
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChatCambiosPanel(
            connection: env.connection,
            hub: env.hub,
            folder: '/home/me/.hermes',
            sessions: const {'chat_l12'},
            changes: GitHubScreen(
              gateway: _Server(),
              connectionId: env.connection.id,
              repoPath: '/home/me/.hermes',
              agentSaves: true,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await _tap(tester, _key('git-repo-prs'));
    await _tap(tester, _key('git-repo-prs-0'));
    expect(find.byType(WorkForgeDetailScreen), findsOneWidget);
    await _tap(tester, _key('work-forge-approve'));
    await _tap(tester, _inConfirm('Aprobar'));
    final sent = env.client.sent('prs.review').single;
    expect(sent['work'], tWorking);
    expect(sent['number'], 42);
    expect(sent['event'], 'approve');
    expect(sent['confirm'], isTrue);
    await endWork(tester);
  });
}
