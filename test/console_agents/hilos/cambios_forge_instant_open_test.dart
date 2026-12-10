// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). En «Cambios» del chat, los segmentos «Pull requests» e
// «Issues» no estaban en el primer frame: esperaban a leer el remoto
// (`.git/config`, hasta 5 s) y a contar con `issues.list`; y cada lista
// enseñaba su cargador hasta su `issues.list`. Ahora lo último leído de esa
// carpeta (el remoto, los conteos y los elementos abiertos), guardado en el
// teléfono por instancia y perfil del chat, se pinta al abrir y se lee
// detrás. Desktop no tiene Issues ni selector de repo; sus PR solo son datos
// de las filas de la barra lateral (apps/desktop/src/store/pull-requests.ts:19).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart'
    show WorkForgeFailure;
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _folder = '/home/me/hermes-console';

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

/// The server's `gh`: one pull request and one issue; [held] never answers
/// (the read still on the wire), [failure] fails every read. The owner's
/// repositories (`repos.list`) the same with [reposHeld] and
/// [reposFailure].
void _forge(
  FakeWork env, {
  bool held = false,
  Object? failure,
  bool reposHeld = false,
  Object? reposFailure,
}) {
  env.client.answers['repos.list'] = (p) {
    if (reposHeld) return Completer<Map<String, dynamic>>().future;
    if (reposFailure != null) {
      // Fails a moment later, as a server does.
      return Future<Map<String, dynamic>>.delayed(
        const Duration(milliseconds: 200),
        () => throw reposFailure,
      );
    }
    return {
      'repos': [
        p['source'] == 'gitlab'
            ? {
                'name_with_owner': 'demos/infra',
                'url': 'https://gitlab.com/demos/infra',
              }
            : {
                'name_with_owner': 'xpeta/hilos-prueba',
                'url': 'https://github.com/xpeta/hilos-prueba',
              },
      ],
      'more': false,
    };
  };
  env.client.answers['issues.list'] = (p) {
    if (held) return Completer<Map<String, dynamic>>().future;
    if (failure != null) throw failure;
    return p['kind'] == 'prs'
        ? {
            'items': [_item(46, 'Cambios con GitHub dentro', 'prs')],
            'more': false,
          }
        : {
            'items': [_item(51, 'Extensiones tarda en cargar', 'issues')],
            'more': false,
          };
  };
  env.client.answers['forges.status'] = (_) => {
    'installed': true,
    'signed_in': true,
    'user': 'xpeta',
  };
}

void main() {
  late MemoryColdStartStorage disk;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
    disk = MemoryColdStartStorage();
  });
  tearDown(() => ScreenSnapshots.store = null);

  /// Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<void> open(
    WidgetTester tester,
    FakeWork env, {
    String profile = 'default',
    bool remoteHeld = false,
    String panel = 'a',
    SavedConnection? connection,
    SavedConnection? snapshot,
    bool noRemote = false,
    Future<bool> Function(String text)? askChat,
  }) async {
    final server = connection ?? env.connection;
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      workApp(
        Scaffold(
          body: WorkChatCambiosPanel(
            key: ValueKey('panel-$panel'),
            connection: server,
            hub: env.hub,
            folder: _folder,
            chatId: 'chat-1',
            askChat: askChat,
            readRemote: () => remoteHeld
                ? Completer<String?>().future
                : Future.value(
                    noRemote ? null : 'git@github.com:xpeta/hermes-console.git',
                  ),
            changes: GitHubScreen(
              gateway: FakeGitHubGateway(),
              connectionId: server.id,
              repoPath: _folder,
              agentSaves: true,
              snapshotConnection: snapshot ?? server,
              snapshotProfile: profile,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(_key(key));
    await tester.tap(_key(key));
    await tester.pump();
  }

  /// The sheet «Elegir repositorio» from the pull requests' selector.
  Future<void> pickRepo(WidgetTester tester) async {
    await tap(tester, 'work-chat-tab-prs');
    await tap(tester, 'work-repo-selector');
  }

  /// A relaunch of the store over the same disk, warmed as launch does
  /// unless [warm] is false.
  Future<void> relaunch(
    WidgetTester tester,
    FakeWork env, {
    String profile = 'default',
    bool warm = true,
  }) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    launch();
    if (warm) {
      unawaited(
        ScreenSnapshots.store!.warmScreens(
          connectionId: env.connection.id,
          profile: profile,
        ),
      );
    }
    await settle(tester);
  }

  /// An opening whose reads landed (both lists seen, and the repositories'
  /// sheet with [picker]), then a [relaunch]. The agents feed stays warm:
  /// the chat's band holds it.
  Future<FakeWork> readThenRelaunch(
    WidgetTester tester, {
    String profile = 'default',
    bool warm = true,
    bool picker = false,
  }) async {
    launch();
    final env = FakeWork(
      // `repos`: the server reads the owner's repositories by name.
      features: [...FakeConsoleAgentsServer.allFeatures, if (picker) 'repos'],
    );
    serve(env, const []);
    _forge(env);
    await open(tester, env, profile: profile);
    await settle(tester);
    expect(find.text('Pull requests · 1'), findsOneWidget);
    await tap(tester, 'work-chat-tab-prs');
    await settle(tester);
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    if (picker) {
      await tap(tester, 'work-repo-selector');
      await settle(tester);
      expect(_key('work-repo-row-github-xpeta/hilos-prueba'), findsOneWidget);
    }
    await relaunch(tester, env, profile: profile, warm: warm);
    return env;
  }

  Finder inPicker(Finder finder) =>
      find.descendant(of: _key('work-repo-picker'), matching: finder);

  testWidgets('tras arrancar, el primer frame ya tiene los segmentos con sus '
      'conteos, y la lista de PR sus filas, con todo aún por leer', (
    tester,
  ) async {
    final env = await readThenRelaunch(tester);
    _forge(env, held: true);
    await open(tester, env, remoteHeld: true, panel: 'b');
    expect(_key('work-chat-cambios-tabs'), findsOneWidget);
    expect(find.text('Pull requests · 1'), findsOneWidget);
    await tap(tester, 'work-chat-tab-prs');
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    // The held remote read gives up after its 5 s.
    await tester.pump(const Duration(seconds: 6));
    await endWork(tester);
  });

  testWidgets('si la primera lectura de la lista falla, se ve como antes: '
      'lo guardado no prueba que la forja responda', (tester) async {
    final env = await readThenRelaunch(tester);
    _forge(env, failure: StateError('synthetic: gh down'));
    await open(tester, env, panel: 'b');
    await tap(tester, 'work-chat-tab-prs');
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    await settle(tester);
    expect(find.text('Cambios con GitHub dentro'), findsNothing);
    expect(find.byType(WorkForgeFailure), findsOneWidget);
    expect(find.byKey(const ValueKey('work-forge-stale')), findsNothing);
    await endWork(tester);
  });

  testWidgets('un refresco fallido tras una lectura buena conserva las filas '
      'y lo dice en una línea', (tester) async {
    launch();
    final env = FakeWork(features: [...FakeConsoleAgentsServer.allFeatures]);
    serve(env, const []);
    _forge(env);
    await open(tester, env);
    await settle(tester);
    await tap(tester, 'work-chat-tab-prs');
    await settle(tester);
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    _forge(env, failure: StateError('synthetic: gh down'));
    unawaited(
      tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator).last)
          .show(),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    expect(_key('work-forge-stale'), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('no cruza: lo guardado con otro perfil no se pinta', (
    tester,
  ) async {
    final env = await readThenRelaunch(tester, profile: 'research');
    _forge(env, held: true);
    await open(tester, env, remoteHeld: true, panel: 'b');
    expect(find.text('Pull requests · 1'), findsNothing);
    expect(find.text('Cambios con GitHub dentro'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await endWork(tester);
  });

  testWidgets('no cruza: lo guardado de otra instancia no se pinta', (
    tester,
  ) async {
    final env = await readThenRelaunch(tester);
    final other = SavedConnection(
      id: 'c2',
      label: 'Otro servidor',
      host: '127.0.0.1',
      port: 8642,
      apiKey: '',
      agentsUrl: 'http://127.0.0.1:9',
    );
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: 'c2',
        profile: 'default',
      ),
    );
    await settle(tester);
    _forge(env, held: true);
    await open(tester, env, remoteHeld: true, panel: 'b', connection: other);
    expect(find.text('Pull requests · 1'), findsNothing);
    expect(find.text('Cambios con GitHub dentro'), findsNothing);
    // The other instance's reads start once its feed is up.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 6));
    }
    await endWork(tester);
  });

  testWidgets('si la primera lectura de la carpeta falla, la cabecera se ve '
      'como antes: ni el remoto ni los conteos guardados', (tester) async {
    final env = await readThenRelaunch(tester);
    _forge(env, failure: StateError('synthetic: gh down'));
    await open(tester, env, noRemote: true, panel: 'b');
    expect(find.text('Pull requests · 1'), findsOneWidget);
    await settle(tester);
    expect(find.text('Pull requests · 1'), findsNothing);
    await tap(tester, 'work-chat-tab-prs');
    await settle(tester);
    final selector = _key('work-repo-selector');
    expect(
      find.descendant(of: selector, matching: find.text('hermes-console')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: selector,
        matching: find.text('xpeta/hermes-console'),
      ),
      findsNothing,
    );
    await endWork(tester);
  });

  testWidgets('lo guardado de GitHub no impide leer GitLab cuando GitHub '
      'dice que la carpeta es de GitLab', (tester) async {
    final env = await readThenRelaunch(tester);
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
    await open(tester, env, noRemote: true, panel: 'b');
    await settle(tester);
    expect(find.text('Merge requests · 1'), findsOneWidget);
    expect(find.text('Pull requests · 1'), findsNothing);
    await endWork(tester);
  });

  testWidgets('sin calentar aún, lo guardado se lee del almacén y se pinta '
      'mientras la forja no contesta', (tester) async {
    final env = await readThenRelaunch(tester, warm: false);
    _forge(env, held: true);
    await open(tester, env, remoteHeld: true, panel: 'b');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_key('work-chat-cambios-tabs'), findsOneWidget);
    expect(find.text('Pull requests · 1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await endWork(tester);
  });

  testWidgets('una carpeta que la forja dice que no es repo olvida lo '
      'guardado: la apertura siguiente no pinta sus segmentos', (tester) async {
    final env = await readThenRelaunch(tester);
    _forge(
      env,
      failure: const ConsoleAgentsRpcException(
        method: 'issues.list',
        code: -32000,
        reason: ConsoleAgentsRpcReason.notARepo,
        message: '',
      ),
    );
    await open(tester, env, panel: 'b');
    await settle(tester);
    expect(_key('work-chat-cambios-tabs'), findsNothing);
    await relaunch(tester, env);
    _forge(env, held: true);
    await open(tester, env, remoteHeld: true, panel: 'c');
    expect(_key('work-chat-cambios-tabs'), findsNothing);
    expect(find.text('Pull requests · 1'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await endWork(tester);
  });

  testWidgets('«Elegir repositorio» pinta los repos guardados al abrir, sin '
      'cargador, con repos.list aún por contestar', (tester) async {
    final env = await readThenRelaunch(tester, picker: true);
    _forge(env, reposHeld: true);
    await open(tester, env, panel: 'b');
    await settle(tester);
    await pickRepo(tester);
    await tester.pump();
    expect(
      inPicker(_key('work-repo-row-github-xpeta/hilos-prueba')),
      findsOneWidget,
    );
    expect(inPicker(_key('work-repo-row-gitlab-demos/infra')), findsOneWidget);
    expect(inPicker(find.byType(ConsoleLoader)), findsNothing);
    await endWork(tester);
  });

  testWidgets('si la primera lectura de repos falla, la hoja se ve como '
      'antes: lo guardado no prueba que la forja responda', (tester) async {
    final env = await readThenRelaunch(tester, picker: true);
    _forge(env, reposFailure: StateError('synthetic: gh down'));
    await open(tester, env, panel: 'b');
    await settle(tester);
    await pickRepo(tester);
    await tester.pump();
    expect(
      inPicker(_key('work-repo-row-github-xpeta/hilos-prueba')),
      findsOneWidget,
    );
    await settle(tester);
    expect(
      inPicker(_key('work-repo-row-github-xpeta/hilos-prueba')),
      findsNothing,
    );
    expect(inPicker(find.text('No se pudieron leer tus repos.')), findsWidgets);
    await endWork(tester);
  });

  testWidgets('no cruza: los repos guardados con otro perfil no se pintan', (
    tester,
  ) async {
    final env = await readThenRelaunch(
      tester,
      profile: 'research',
      picker: true,
    );
    _forge(env, reposHeld: true);
    await open(tester, env, panel: 'b');
    await settle(tester);
    await pickRepo(tester);
    await settle(tester);
    expect(
      inPicker(_key('work-repo-row-github-xpeta/hilos-prueba')),
      findsNothing,
    );
    expect(inPicker(find.byType(ConsoleLoader)), findsWidgets);
    await endWork(tester);
  });

  testWidgets('no cruza: los repos guardados de otra instancia no se pintan', (
    tester,
  ) async {
    final env = await readThenRelaunch(tester, picker: true);
    final other = SavedConnection(
      id: 'c2',
      label: 'Otro servidor',
      host: '127.0.0.1',
      port: 8642,
      apiKey: '',
      agentsUrl: 'http://127.0.0.1:9',
    );
    _forge(env, reposHeld: true);
    // The same agents server read, kept under the other instance.
    await open(tester, env, panel: 'b', snapshot: other);
    await settle(tester);
    await pickRepo(tester);
    await settle(tester);
    expect(
      inPicker(_key('work-repo-row-github-xpeta/hilos-prueba')),
      findsNothing,
    );
    expect(inPicker(find.byType(ConsoleLoader)), findsWidgets);
    await endWork(tester);
  });

  testWidgets('una fila guardada no ofrece «Trabajar» hasta que la lectura '
      'la confirma: puede estar ya cerrada', (tester) async {
    Future<bool> ask(String _) async => true;
    final env = await readThenRelaunch(tester);
    _forge(env, held: true);
    await open(tester, env, panel: 'b', askChat: ask);
    await tap(tester, 'work-chat-tab-prs');
    expect(find.text('Cambios con GitHub dentro'), findsOneWidget);
    expect(_key('work-forge-work-46'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await endWork(tester);

    // Read: the same row offers it.
    _forge(env);
    await open(tester, env, panel: 'c', askChat: ask);
    await settle(tester);
    await tap(tester, 'work-chat-tab-prs');
    await settle(tester);
    expect(_key('work-forge-work-46'), findsOneWidget);
    await endWork(tester);
  });
}
