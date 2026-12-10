// Auditoría de lecturas (el propietario, 8 dic): «Cambios» pedía el estado del repo y
// solo cuando llegaba pedía sus dos listas: dos viajes en serie antes de
// pintar un fichero. Desktop abre su revisión con una sola llamada,
// `review.list` (apps/desktop/src/store/review.ts:233, `refreshReview` desde
// `openReview` :380), sin estado antes; y el servidor responde a una carpeta
// que no es repo con una lista vacía (hermes_cli/web_git.py:288-289, :308-309).
// Ahora las tres van a la vez.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/git_cambios_view.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';

import '../console_agents/support/work_fake_client.dart' show workApp;
import '../support/fake_git_hub_gateway.dart';

const _repo = '/home/me/tienda';

/// A server whose repository status answers only when told to.
class _SlowStatus extends FakeGitHubGateway {
  _SlowStatus({this.notRepo = false});

  final bool notRepo;
  final answer = Completer<void>();
  final asked = <String>[];

  @override
  Future<GitRepoStatus?> gitRepoStatus(String repoPath) async {
    asked.add('status');
    await answer.future;
    return notRepo ? null : const GitRepoStatus(branch: 'main');
  }

  @override
  Future<GitReviewList> gitReviewList(
    String repoPath, {
    GitReviewScope scope = GitReviewScope.uncommitted,
  }) async {
    asked.add('list ${scope.wire}');
    if (notRepo) throw StateError('synthetic: not a repository');
    return GitReviewList(
      files: scope == GitReviewScope.uncommitted
          ? const [GitReviewFile(path: 'lib/sesion.dart', added: 3)]
          : const [],
    );
  }
}

Widget _view(_SlowStatus git) => workApp(
  Scaffold(
    body: GitCambiosView(
      connectionId: 'c1',
      hereId: 'chat',
      sources: [GitCambiosSource(id: 'chat', repoPath: _repo, gateway: git)],
    ),
  ),
);

void main() {
  testWidgets('las listas de «Cambios» se piden a la vez que el estado, no '
      'después', (tester) async {
    final git = _SlowStatus();
    await tester.pumpWidget(_view(git));
    await tester.pump();
    await tester.pump();
    expect(git.asked, contains('status'));
    expect(
      git.asked,
      containsAll(['list uncommitted', 'list branch']),
      reason: 'the lists do not wait for the status',
    );
    git.answer.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('sesion.dart'), findsWidgets);
  });

  // Coordinación (8 dic, punto 4): la vista de cambios también vive en el
  // centro Git, en las copias de los hilos y en el panel de Hilos; solo la
  // hoja Cambios del chat (que la envuelve en `ScreenReadMark`) es la
  // pantalla auditada «cambios».
  testWidgets('la vista de cambios fuera de la hoja del chat no marca '
      '«cambios»', (tester) async {
    ScreenReadTiming.reset();
    final lines = <String>[];
    ScreenReadTiming.log = lines.add;
    addTearDown(ScreenReadTiming.reset);
    final git = _SlowStatus();
    await tester.pumpWidget(_view(git));
    expect(lines.where((l) => l.contains(' cambios abierta')), isEmpty);
    git.answer.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('una carpeta que no es repo sigue diciéndolo aunque sus listas '
      'fallen', (tester) async {
    final git = _SlowStatus(notRepo: true);
    await tester.pumpWidget(_view(git));
    await tester.pump();
    await tester.pump();
    git.answer.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('sesion.dart'), findsNothing);
  });
}
