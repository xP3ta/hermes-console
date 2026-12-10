// m1474 en el teléfono (Pixel 9 Pro, 14078): «Cambios | Pull requests · 2 |
// Issues» salía «Pull reque…». Los segmentos de «Cambios» del chat se ven
// ENTEROS a 360, 390 y 412 dp (también el Fold plegado, 360) con la letra
// del sistema a 1.0 y a 1.3: ni puntos suspensivos, ni desbordes, ni un
// segmento fuera del control ni un control que se desplace. GitLab dice
// «Merge requests», más largo. Con la Inter de la app (avances reales), no
// con la letra cuadrada de los tests.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_changes_panel.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_forge.dart';
import 'package:hermes_android/core/screens/git_hub_screen.dart';
import 'package:hermes_android/core/services/git_review_controller.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_git_hub_gateway.dart';
import '../support/fake_console_agents_server.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _folder = '/home/me/hermes-console';

Finder _key(String key) => find.byKey(ValueKey(key));

Map<String, dynamic> _item(int n, String kind) => {
  'number': n,
  'title': 'Elemento $n',
  'state': 'open',
  'url': 'https://github.com/xpeta/hermes-console/$kind/$n',
  'author': 'xpeta',
};

/// Doce pull requests y más («· 12+»), siete issues: los contadores más
/// anchos que el servidor da en la primera página.
void _forge(FakeWork env, {required bool gitlab}) {
  env.client.answers['issues.list'] = (p) => p['kind'] == 'prs'
      ? {
          'items': [for (var n = 1; n <= 12; n++) _item(n, 'pull')],
          'more': true,
        }
      : {
          'items': [for (var n = 20; n < 27; n++) _item(n, 'issues')],
          'more': false,
        };
  env.client.answers['forges.status'] = (p) => {
    'installed': true,
    'signed_in': gitlab ? p['source'] == 'gitlab' : p['source'] == 'github',
    'user': 'xpeta',
  };
  env.client.answers['repos.list'] = (_) => {
    'repos': <Object>[],
    'more': false,
  };
}

/// Cada segmento de [tabs] se lee entero y cabe dentro del control.
void _expectWhole(
  WidgetTester tester,
  String tabs,
  List<String> segments,
  String where,
) {
  expect(tester.takeException(), isNull, reason: where);
  final control = _key(tabs);
  expect(control, findsOneWidget, reason: where);
  // Un control que se desplaza deja segmentos fuera de la vista.
  expect(
    find.descendant(of: control, matching: find.byType(Scrollable)),
    findsNothing,
    reason: '$where: el control no se desplaza',
  );
  final box = tester.getRect(control);
  for (final segment in segments) {
    final finder = _key(segment);
    expect(finder, findsOneWidget, reason: '$where $segment');
    final rect = tester.getRect(finder);
    expect(
      rect.left >= box.left - 0.5 && rect.right <= box.right + 0.5,
      isTrue,
      reason: '$where: $segment $rect fuera de $box',
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: finder, matching: find.byType(RichText)),
    );
    final text = paragraph.text.toPlainText();
    expect(
      paragraph.didExceedMaxLines,
      isFalse,
      reason: '$where: «$text» cortado',
    );
    // El texto entero cabe en el ancho que tiene (ni «…» ni recorte).
    final painter = TextPainter(
      text: paragraph.text,
      textDirection: TextDirection.ltr,
      textScaler: paragraph.textScaler,
      maxLines: 1,
    )..layout();
    expect(
      painter.width <= paragraph.size.width + 0.5,
      isTrue,
      reason:
          '$where: «$text» mide ${painter.width} en ${paragraph.size.width}',
    );
    painter.dispose();
  }
}

void main() {
  setUpAll(() async {
    // La letra de la app, con sus avances de verdad.
    await (FontLoader(
      'Inter',
    )..addFont(rootBundle.load('assets/fonts/Inter.ttf'))).load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GitStatusCache.instance.clear();
  });

  const widths = <(String, double)>[
    ('360 dp (Fold plegado)', 360),
    ('390 dp', 390),
    ('412 dp (Pixel 9 Pro)', 412),
  ];
  const scales = [1.0, 1.3];

  for (final gitlab in [false, true]) {
    final forge = gitlab ? 'GitLab' : 'GitHub';
    final remote = gitlab
        ? 'git@gitlab.com:demos/infra.git'
        : 'git@github.com:xpeta/hermes-console.git';
    for (final (name, width) in widths) {
      for (final scale in scales) {
        testWidgets('$forge a $name, letra ×$scale: los tres segmentos '
            'enteros', (tester) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final env = FakeWork(
            features: [...FakeConsoleAgentsServer.allFeatures, 'repos'],
          );
          serve(env, const []);
          _forge(env, gitlab: gitlab);
          await tester.pumpWidget(
            workApp(
              Scaffold(
                body: WorkChatCambiosPanel(
                  connection: env.connection,
                  hub: env.hub,
                  folder: _folder,
                  chatId: 'chat-1',
                  readRemote: () async => remote,
                  changes: GitHubScreen(
                    gateway: FakeGitHubGateway(),
                    connectionId: env.connection.id,
                    repoPath: _folder,
                    agentSaves: true,
                  ),
                ),
              ),
              textScale: scale,
            ),
          );
          await settle(tester);
          // Las cuentas llegan con la primera página de cada lista.
          await tester.tap(_key('work-chat-tab-prs'));
          await settle(tester);
          await tester.tap(_key('work-chat-tab-issues'));
          await settle(tester);
          String shown(String key) => tester
              .renderObject<RenderParagraph>(
                find.descendant(of: _key(key), matching: find.byType(RichText)),
              )
              .text
              .toPlainText();
          final words = gitlab ? 'Merge requests' : 'Pull requests';
          // Los contadores llegaron: la etiqueta entera los lleva (es la
          // que oye el lector de pantalla).
          final control = tester.widget(
            _key('work-chat-cambios-tabs'),
          ) as HermesSegmentedControl;
          expect(control.segments[1].label, '$words · 12+');
          expect(control.segments[2].label, 'Issues · 7');
          if (scale == 1.0) {
            // Con la letra normal caben con su contador, a todo ancho.
            expect(shown('work-chat-tab-prs'), '$words · 12+');
            expect(shown('work-chat-tab-issues'), 'Issues · 7');
          } else {
            // Con la grande, como mucho sin el contador.
            expect(shown('work-chat-tab-prs'), startsWith(words));
            expect(shown('work-chat-tab-issues'), startsWith('Issues'));
            if (!gitlab && width == 390) {
              // Solo pierde la cuenta el que no cabe con ella.
              expect(shown('work-chat-tab-prs'), words);
              expect(shown('work-chat-tab-issues'), 'Issues · 7');
            }
          }
          _expectWhole(tester, 'work-chat-cambios-tabs', const [
            'work-chat-tab-changes',
            'work-chat-tab-prs',
            'work-chat-tab-issues',
          ], '$forge $name ×$scale');
          await endWork(tester);
        });
      }
    }
  }

  for (final (name, width) in widths) {
    for (final scale in scales) {
      testWidgets('sin el plugin, GitLab a $name, letra ×$scale: «Merge '
          'requests» entero', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          workApp(
            Scaffold(
              body: WorkForgeUnavailableTabs(
                changes: const Text('los cambios'),
                readRemote: () async => 'git@gitlab.com:demos/infra.git',
              ),
            ),
            textScale: scale,
          ),
        );
        await settle(tester);
        expect(find.text('Merge requests'), findsOneWidget);
        _expectWhole(tester, 'work-chat-cambios-tabs', const [
          'work-chat-tab-changes',
          'work-chat-tab-prs',
          'work-chat-tab-issues',
        ], 'sin plugin $name ×$scale');
      });
    }
  }

  testWidgets('si ni la forma corta cabe, los segmentos se desplazan '
      'enteros (nunca «…»); sin fitLabels, el control de siempre', (
    tester,
  ) async {
    Widget control({required bool fit}) => workApp(
      Scaffold(
        body: Center(
          child: SizedBox(
            width: 200,
            child: HermesSegmentedControl<int>(
              key: const ValueKey('tabs'),
              fitLabels: fit,
              value: 0,
              onChanged: (_) {},
              segments: const [
                HermesSegment(
                  key: ValueKey('a'),
                  value: 0,
                  label: 'Cambios del chat',
                ),
                HermesSegment(
                  key: ValueKey('b'),
                  value: 1,
                  label: 'Merge requests · 12+',
                  compactLabel: 'Merge requests',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(control(fit: true));
    expect(
      find.descendant(
        of: _key('tabs'),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    for (final key in ['a', 'b']) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: _key(key), matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse, reason: key);
    }
    // Desplazándose, la etiqueta es la entera (con su cuenta).
    expect(find.text('Merge requests · 12+'), findsOneWidget);
    await tester.pumpWidget(control(fit: false));
    expect(
      find.descendant(
        of: _key('tabs'),
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    expect(find.text('Merge requests · 12+'), findsOneWidget);
  });
}
