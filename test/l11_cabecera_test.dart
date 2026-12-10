// L11 · 2 (el propietario, 05-dic: calcar T3, v73 móvil 3): bajo el título del chat,
// una línea pequeña «carpeta · rama», SOLO si la carpeta es un repositorio
// git; tocarla abre la pestaña «Cambios» que ya existe. Sin repositorio no
// se pinta nada y no se ofrece «Crear repositorio». La carpeta y la rama
// salen de lo que el cliente ya lee para «Cambios» (la carpeta del chat y
// `GitStatusCache`), nunca de un dato nuevo.
//
// Decisión del propietario (revisión de L11, opción 1, como v73): con conexión y
// repositorio la línea es SOLO «carpeta · rama»; «En línea» (o el estado)
// solo sale sin repositorio o con la conexión mal. Si no cabe, cede antes
// la carpeta; la rama se ve entera o recortada por el final.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'support/l11_hilo_support.dart';

const _place = ValueKey('chat-header-place');
const _folder = ValueKey('chat-header-place-folder');
const _branch = ValueKey('chat-header-place-branch');
const _status = ValueKey('chat-header-status');

/// What the line says, as written (before any ellipsis).
String _placeText(WidgetTester tester) {
  if (find.byKey(_folder).evaluate().isEmpty) {
    return tester
        .widget<Text>(find.byKey(_place))
        .textSpan!
        .toPlainText(includePlaceholders: false);
  }
  return [
    tester.widget<Text>(find.byKey(_folder)).data!,
    if (find.byKey(_branch).evaluate().isNotEmpty)
      tester.widget<Text>(find.byKey(_branch)).data!,
  ].join(' · ');
}

RenderParagraph _paragraph(WidgetTester tester, Key key) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: find.byKey(key), matching: find.byType(RichText)),
    );

void main() {
  setUpAll(loadAppFonts);
  tearDown(GitStatusCache.instance.clear);

  testWidgets('en un repositorio: «carpeta · rama» bajo el título', (
    tester,
  ) async {
    await l11PumpChat(tester, gateway: L11GitGateway(status: l11RepoStatus));
    expect(find.byKey(_place), findsOneWidget);
    // Con conexión y repositorio, SOLO «carpeta · rama» (v73): sin «En línea».
    expect(find.byKey(_status), findsNothing);
    expect(_placeText(tester), 'console-150 · $l11Branch');
    final title = tester.getRect(
      find.byKey(const ValueKey('chat-header-title')),
    );
    final place = tester.getRect(find.byKey(_place));
    expect(place.top, greaterThanOrEqualTo(title.bottom - 1));
    expect(place.left, moreOrLessEquals(title.left, epsilon: 0.5));
    // La letra pequeña de la línea de estado (L2), no una pieza nueva.
    final folder = tester.widget<Text>(find.byKey(_folder)).style;
    expect(folder?.fontSize, ChatHeaderTitleRow.statusFontSize);
    expect(tester.widget<Text>(find.byKey(_branch)).style, folder);
    await l11Unmount(tester);
  });

  testWidgets('a 390 dp una rama larga real se ve entera: cede la carpeta', (
    tester,
  ) async {
    const branch = 'hermes/1468-l11-hilo';
    await l11PumpChat(
      tester,
      width: 390,
      gateway: L11GitGateway(
        status: const GitRepoStatus(branch: branch, changed: 2),
      ),
      folder: '/home/demo/hermes-console-wt/r150-l11-hilo-repo',
    );
    expect(_placeText(tester), 'r150-l11-hilo-repo · $branch');
    expect(find.byKey(_status), findsNothing);
    // La rama, entera; la carpeta cede por su final para dejarle sitio.
    expect(find.byKey(_branch), findsOneWidget);
    expect(_paragraph(tester, _folder).didExceedMaxLines, isTrue);
    expect(_paragraph(tester, _branch).didExceedMaxLines, isFalse);
    final line = tester.getRect(find.byKey(_place));
    final shown = tester.getRect(find.byKey(_branch));
    expect(shown.left, greaterThanOrEqualTo(line.left));
    expect(shown.right, lessThanOrEqualTo(line.right + 0.5));
    // Dentro del hueco del título, sin pisar la cápsula de la derecha.
    final end = tester.getRect(
      find.byKey(const ValueKey('floating-header-capsule-end')),
    );
    expect(shown.right, lessThanOrEqualTo(end.left));
    await l11Unmount(tester);
  });

  testWidgets('una rama que no cabe ni sola se recorta por el final', (
    tester,
  ) async {
    const branch =
        'hermes/1468-l11-hilo-con-un-nombre-larguisimo-que-no-cabe-nunca';
    await l11PumpChat(
      tester,
      width: 390,
      gateway: L11GitGateway(
        status: const GitRepoStatus(branch: branch, changed: 2),
      ),
    );
    expect(find.byKey(_branch), findsOneWidget);
    final paragraph = _paragraph(tester, _branch);
    // Recortada (no cabe), pero por el final: el principio se pinta.
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(tester.widget<Text>(find.byKey(_branch)).overflow,
        TextOverflow.ellipsis);
    final line = tester.getRect(find.byKey(_place));
    final shown = tester.getRect(find.byKey(_branch));
    expect(shown.left, greaterThanOrEqualTo(line.left));
    expect(shown.width, greaterThan(0));
    final start = paragraph.getOffsetForCaret(
      const TextPosition(offset: 0),
      Rect.zero,
    );
    final prefixEnd = paragraph.getOffsetForCaret(
      const TextPosition(offset: 7), // 'hermes/'
      Rect.zero,
    );
    expect(start.dx, moreOrLessEquals(0, epsilon: 1));
    expect(prefixEnd.dx, greaterThan(start.dx));
    expect(prefixEnd.dx, lessThan(shown.width));
    // La carpeta cede del todo antes que la rama.
    expect(
      tester.getSize(find.byKey(_folder)).width,
      lessThan(shown.width),
    );
    final end = tester.getRect(
      find.byKey(const ValueKey('floating-header-capsule-end')),
    );
    expect(shown.right, lessThanOrEqualTo(end.left));
    await l11Unmount(tester);
  });

  testWidgets('con la conexión mal y repositorio: el estado, no la carpeta', (
    tester,
  ) async {
    for (final state in [
      ChatHeaderConnection.offline,
      ChatHeaderConnection.reconnecting,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 390,
              child: ChatHeaderTitleRow(
                title: 'Console 1.5.0',
                status: state,
                place: ChatHeaderPlace(
                  folder: 'console-150',
                  branch: l11Branch,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      final s = Strings.of(tester.element(find.byKey(_status)));
      expect(
        tester.widget<Text>(find.byKey(_status)).data,
        chatHeaderConnectionWord(s, state),
        reason: state.name,
      );
      expect(find.byKey(_place), findsNothing, reason: state.name);
    }
  });

  testWidgets('la carpeta es la de la lista: la raíz del repositorio', (
    tester,
  ) async {
    // El chat trabaja en una subcarpeta del repositorio: la cabecera dice
    // el mismo nombre que su fila en Conversaciones (gitRepoRoot ?? cwd).
    await l11PumpChat(
      tester,
      gateway: L11GitGateway(status: l11RepoStatus),
      folder: '$l11Repo/lib/core',
      gitRepoRoot: l11Repo,
    );
    final headerFolder = find.byKey(_folder).evaluate().isNotEmpty
        ? tester.widget<Text>(find.byKey(_folder)).data
        : _placeText(tester).split(' · ').first;
    expect(headerFolder, 'console-150');
    await l11Unmount(tester);

    await l11PumpList(
      tester,
      working: const {},
      sessions: [
        l11Row(
          'l11-sub',
          'Trabajo en subcarpeta',
          const Duration(minutes: 5),
          cwd: '$l11Repo/lib/core',
          gitRepoRoot: l11Repo,
        ),
      ],
    );
    final listFolder = tester
        .widget<Text>(find.byKey(const ValueKey('session-folder-l11-sub')))
        .data;
    expect(listFolder, headerFolder);
    await l11Unmount(tester);
  });

  testWidgets('tocar la línea abre «Cambios», con 48 dp de toque', (
    tester,
  ) async {
    await l11PumpChat(tester, gateway: L11GitGateway(status: l11RepoStatus));
    expect(find.byKey(_place), findsOneWidget);
    final target = find.byKey(const ValueKey('chat-header-title-target'));
    expect(find.ancestor(of: find.byKey(_place), matching: target), findsOne);
    expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
    expect(find.byType(GitHubScreen, skipOffstage: false), findsNothing);
    await tester.tap(find.byKey(_place));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(GitHubScreen, skipOffstage: false), findsOneWidget);
    expect(
      tester.widget<GitHubScreen>(find.byType(GitHubScreen)).repoPath,
      l11Repo,
    );
    await l11Unmount(tester);
  });

  testWidgets('sin repositorio (~/.hermes): nada, ni «Crear repositorio»', (
    tester,
  ) async {
    await l11PumpChat(
      tester,
      gateway: L11GitGateway(),
      folder: '/home/demo/.hermes',
    );
    final strings = Strings.of(tester.element(find.byType(ChatScreen)));
    expect(find.byKey(_place), findsNothing);
    // El chat sigue diciendo su conexión, como hoy.
    expect(find.byKey(_status), findsOneWidget);
    expect(find.text(strings.hilGitCreateRepo), findsNothing);
    await l11Unmount(tester);
  });

  testWidgets('sin leer aún la carpeta no se pinta; al llegar la lectura, sí', (
    tester,
  ) async {
    final gateway = L11GitGateway(status: l11RepoStatus);
    final gate = Completer<void>();
    gateway.git.statusGate = gate;
    await l11PumpChat(tester, gateway: gateway);
    expect(find.byKey(_place), findsNothing);
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_place), findsOneWidget);
    expect(_placeText(tester), 'console-150 · $l11Branch');
    await l11Unmount(tester);
  });

  testWidgets('HEAD separado: solo la carpeta, sin inventar rama', (
    tester,
  ) async {
    await l11PumpChat(
      tester,
      gateway: L11GitGateway(
        status: const GitRepoStatus(detached: true, changed: 1),
      ),
    );
    expect(_placeText(tester), 'console-150');
    await l11Unmount(tester);
  });

  test('otra rama con los mismos cambios avisa a quien escucha la caché', () {
    final cache = GitStatusCache.instance;
    var calls = 0;
    void listener() => calls++;
    cache.addListener(listener);
    addTearDown(() => cache.removeListener(listener));
    cache.record('c', '/r', const GitRepoStatus(branch: 'main', changed: 2));
    expect(calls, 1);
    cache.record('c', '/r', const GitRepoStatus(branch: 'integ3', changed: 2));
    expect(calls, 2);
    expect(cache.statusOf('c', '/r')?.branch, 'integ3');
  });
}
