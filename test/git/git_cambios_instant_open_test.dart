// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). La hoja «Cambios» del chat enseñaba su cargador en cada
// apertura hasta que llegaban el estado del repo y sus dos listas, aunque ya
// los hubiera leído (también tras cerrar la pestaña o la app). Ahora pinta en
// su primer frame lo último leído de esa carpeta, instancia y perfil
// (ScreenSnapshots, sellado en disco) y refresca detrás. Desktop pinta sus
// átomos de revisión y solo enseña el esqueleto sin ficheros
// (apps/desktop/src/app/right-sidebar/review/index.tsx:73).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_cambios_view.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/widgets/console_loader.dart';

import '../console_agents/support/work_fake_client.dart' show workApp;
import '../cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import '../support/fake_git_hub_gateway.dart';

const _repo = '/home/me/tienda';
const _fileKey = ValueKey('cambios-file-chat-lib/sesion.dart');

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: id,
  host: 'hermes.local',
  port: 8642,
  apiKey: 'key',
  useHttps: true,
);

/// A server whose status answers when [answer] completes (at once when
/// [held] is false), or fails while [down].
class _Server extends FakeGitHubGateway {
  _Server({this.held = false});

  final bool held;
  bool down = false;
  final answer = Completer<void>();

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    if (held) await answer.future;
    if (down) throw StateError('synthetic: server down');
    return const GitRepoStatus(branch: 'rama-tienda', changed: 1);
  }

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    if (down) throw StateError('synthetic: server down');
    return GitReviewList(
      files: scope == GitReviewScope.uncommitted
          ? const [GitReviewFile(path: 'lib/sesion.dart', added: 3)]
          : const [],
    );
  }
}

Widget _view(
  _Server git, {
  String connection = 'c1',
  String profile = 'default',
  String repo = _repo,
}) => workApp(
  Scaffold(
    body: GitCambiosView(
      connectionId: connection,
      hereId: 'chat',
      sources: [GitCambiosSource(id: 'chat', repoPath: repo, gateway: git)],
      snapshotConnection: _connection(connection),
      snapshotProfile: profile,
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late MemoryColdStartStorage disk;

  // The store is made inside each test: its queue then runs in the test's
  // (fake) zone, which every pump drains.
  setUp(() => disk = MemoryColdStartStorage());
  tearDown(() => ScreenSnapshots.store = null);

  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  /// A read that landed, in an earlier opening.
  Future<void> readOnce(
    WidgetTester tester, {
    String profile = 'default',
  }) async {
    await tester.pumpWidget(_view(_Server(), profile: profile));
    await _settle(tester);
    expect(find.byKey(_fileKey), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    // The save runs on the store's queue, in this test's (fake) zone.
    await _settle(tester);
  }

  /// A relaunch: a new store over the same disk, warmed as launch does.
  Future<void> relaunch(
    WidgetTester tester, {
    String profile = 'default',
  }) async {
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(connectionId: 'c1', profile: profile),
    );
    await _settle(tester);
  }

  testWidgets('tras arrancar otra vez, el primer frame enseña los ficheros '
      'leídos la última vez, sin cargador, con la lectura pendiente', (
    tester,
  ) async {
    launch();
    await readOnce(tester);
    await relaunch(tester);
    final server = _Server(held: true);
    await tester.pumpWidget(_view(server));
    expect(find.byKey(_fileKey), findsOneWidget);
    expect(find.byType(ConsoleLoader), findsNothing);
    server.answer.complete();
    await _settle(tester);
    expect(find.byKey(_fileKey), findsOneWidget);
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    launch();
    await readOnce(tester);
    final server = _Server()..down = true;
    await tester.pumpWidget(_view(server));
    expect(find.byKey(_fileKey), findsOneWidget);
    await _settle(tester);
    expect(find.byKey(const ValueKey('cambios-failed')), findsOneWidget);
    expect(find.byKey(_fileKey), findsNothing);
    // Nor the branch it kept: nothing of it is shown as read.
    expect(find.textContaining('rama-tienda'), findsNothing);
  });

  testWidgets('un refresco fallido tras una lectura buena conserva los '
      'ficheros y lo dice en una línea', (tester) async {
    launch();
    final server = _Server();
    await tester.pumpWidget(_view(server));
    await _settle(tester);
    expect(find.byKey(_fileKey), findsOneWidget);
    server.down = true;
    await tester.fling(
      find.byKey(const ValueKey('cambios-view')),
      const Offset(0, 400),
      1000,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    expect(find.byKey(_fileKey), findsOneWidget);
    expect(find.byKey(const ValueKey('cambios-stale')), findsOneWidget);
    expect(find.byKey(const ValueKey('cambios-failed')), findsNothing);
  });

  testWidgets('no cruza: lo guardado de otro perfil, otra instancia u otra '
      'carpeta no se pinta', (tester) async {
    launch();
    await readOnce(tester, profile: 'research');
    for (final view in [
      _view(_Server(held: true)),
      _view(_Server(held: true), connection: 'c2', profile: 'research'),
      _view(_Server(held: true), profile: 'research', repo: '/home/me/otra'),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(view);
      await _settle(tester);
      expect(find.byKey(_fileKey), findsNothing);
      expect(
        find.byKey(const ValueKey('cambios-file-chat-lib/sesion.dart')),
        findsNothing,
      );
      expect(find.byType(ConsoleLoader), findsOneWidget);
    }
  });
}
