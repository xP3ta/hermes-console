// Evidencia visual de L10 (es, claro y oscuro) a 390 y 630 dp, el caso de
// la captura del propietario (5 dic, Fold 14:10): un chat en ~/.hermes, que no es
// un repositorio, con un hilo de Claude Code trabajando en un clon y otro
// de Codex parado en otro. «Cambios» abre en el hilo que trabaja, con sus
// PR e issues; una PR abre su detalle. Escribe los PNG solo con
// L10_SHOTS_DIR; si no, es una prueba de maquetación (sin excepciones de
// layout). Datos sintéticos; GitHub es un doble.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace.dart'
    show ChatWorkspaceTab;
import 'package:hermes_android/core/widgets/workspace/chat_workspace_host.dart'
    show ChatWorkspacePaneScope, chatWorkspaceTabIcon;
import 'package:hermes_android/core/widgets/workspace/workspace_panel_frame.dart'
    show ChatWorkspacePanel, ChatWorkspacePanelHeader;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/design_shots.dart' show loadDesignFonts;
import '../../support/fake_git_hub_gateway.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';
import 't_agents_scenario.dart';

const _shotKey = ValueKey('l10-shot');
const _home = '/home/user/.hermes';
const _clone = '/home/user/hermes-console-wt/r150-l10-cambios-repo';
const _copy = '$_clone/.worktrees/l10-cambios-4f2a';
const _other = '/home/user/hermes-console-wt/r150-l6-visor';
const _chat = 'chat_hermes_home';

/// Git del servidor: ~/.hermes no es repositorio; los clones sí.
class _Server extends FakeGitHubGateway {
  _Server()
    : super(
        status: const GitRepoStatus(branch: 'hermes/1468-l10-cambios'),
        files: const [
          GitReviewFile(
            path: 'lib/core/console_agents/ui/work/work_changes_panel.dart',
            added: 212,
            removed: 18,
          ),
          GitReviewFile(
            path: 'lib/core/screens/git_cambios_parts.dart',
            added: 64,
            removed: 13,
          ),
          GitReviewFile(
            path: 'test/console_agents/hilos/l10_cambios_sigue_hilo_test.dart',
            added: 380,
            status: 'untracked',
          ),
        ],
      );

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    final status = await super.gitRepoStatus(repoPath);
    return repoPath.startsWith(_home) ? null : status;
  }
}

Map<String, dynamic> _thread(
  String id,
  String title,
  String session,
  String phase, {
  required String folder,
  required String copy,
  required String branch,
}) => tThread(id, title, session, phase)
  ..['origin'] = {'kind': 'chat', 'session': _chat}
  ..['folder'] = folder
  ..['changes'] = {'files': 3, 'dirty': 3}
  ..['worktree'] = {
    'path': copy,
    'branch': branch,
    'base': 'main',
    'repo_root': folder,
  };

List<Map<String, dynamic>> _threads() => [
  _thread(
      tStopped,
      'Visor: la imagen reserva su caja',
      tStoppedSession,
      'stopped',
      folder: _other,
      copy: '$_other/.worktrees/l6-visor-9c1d',
      branch: 'hermes/1468-l6-visor',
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
    '«Cambios» sigue al hilo activo',
    tWorkingSession,
    'working',
    folder: _clone,
    copy: _copy,
    branch: 'hermes/1468-l10-cambios',
  ),
];

void _forge(FakeWork env) {
  env.client.answers['issues.view'] = (p) => {
    'item': {
      'number': p['number'],
      'title': 'Console 1.5.0: «Cambios» sigue al hilo activo',
      'state': 'open',
      'url': 'https://github.com/acme/hermes-console/pull/${p['number']}',
      'labels': <Object>[],
      'author': 'xpeta',
      'created': 1795800500,
      'updated': 1795800600,
    },
    'body':
        'En un chat de ~/.hermes, «Cambios» sigue al hilo activo y trae '
        'sus PR e issues.',
    'comments': [
      {
        'author': 'jose',
        'body': '¿Se ve en el Fold a 390?',
        'created': 1795800700,
      },
    ],
    'checks': <Object>[],
  };
  env.client.answers['issues.list'] = (p) => p['kind'] == 'prs'
      ? {
          'items': [
            {
              'number': 1468,
              'title': 'Console 1.5.0: «Cambios» sigue al hilo activo',
              'state': 'open',
              'url': 'https://github.com/acme/hermes-console/pull/1468',
              'author': 'xpeta',
            },
            {
              'number': 1461,
              'title': 'Visor: la imagen ya vista reserva su caja',
              'state': 'open',
              'url': 'https://github.com/acme/hermes-console/pull/1461',
              'author': 'xpeta',
            },
          ],
          'more': false,
        }
      : {
          'items': [
            {
              'number': 1452,
              'title': '«Cambios» vacío en un chat de ~/.hermes',
              'state': 'open',
              'url': 'https://github.com/acme/hermes-console/issues/1452',
              'author': 'xpeta',
            },
          ],
          'more': false,
        };
}

Future<void> _pump(WidgetTester tester, double width, bool dark) async {
  await loadDesignFonts();
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  serve(env, _threads());
  _forge(env);
  final gateway = _Server();
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: dark ? AppTheme.hermesRedDark : AppTheme.hermesRedLight,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            // Dentro del panel de la pestaña, como lo monta el chat: su
            // cabecera (de L2) dice la carpeta del chat.
            child: Scaffold(
              body: SafeArea(
                child: ChatWorkspacePaneScope(
                  tab: ChatWorkspaceTab.git,
                  child: ChatWorkspacePanel(
                    header: ChatWorkspacePanelHeader(
                      icon: chatWorkspaceTabIcon(ChatWorkspaceTab.git),
                      title: _home,
                      detail: env.connection.label,
                    ),
                    child: WorkChatCambiosPanel(
                      connection: env.connection,
                      hub: env.hub,
                      folder: _home,
                      sessions: const {_chat},
                      changes: GitHubScreen(
                        gateway: gateway,
                        connectionId: env.connection.id,
                        repoPath: _home,
                        agentSaves: true,
                        findGitInit: () async => (_) async {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
}

Future<void> _save(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final dir = Platform.environment['L10_SHOTS_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary =
      tester.renderObject(find.byKey(_shotKey)) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
    debugWorkChangesGateway = (_) => _Server();
  });
  tearDown(() => debugWorkChangesGateway = null);

  for (final width in [390.0, 630.0]) {
    for (final dark in [false, true]) {
      final tag = '${dark ? 'oscuro' : 'claro'}-${width.toInt()}';
      testWidgets('L10 · $tag', (tester) async {
        await _pump(tester, width, dark);
        // Abre en el hilo que trabaja (Claude Code), no en ~/.hermes.
        expect(_key('cambios-no-git'), findsNothing);
        expect(_key('cambios-view'), findsOneWidget);
        expect(_key('git-repo-prs'), findsOneWidget);
        await _save(tester, 'L10-1-sigue-al-hilo-$tag');
        await tester.ensureVisible(_key('git-repo-prs'));
        await tester.tap(_key('git-repo-prs'));
        await settle(tester);
        await tester.ensureVisible(_key('git-repo-prs-1'));
        await settle(tester);
        await _save(tester, 'L10-2-pr-del-hilo-$tag');
        await tester.tap(_key('git-repo-prs-0'));
        await settle(tester);
        await _save(tester, 'L10-3-detalle-pr-$tag');
        await endWork(tester);
      });
    }
  }
}
