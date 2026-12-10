// Barrido visual de la familia F2 (solo captura, sin afirmaciones): la
// píldora única sobre el input (chat del perfil y hilo), su hoja «Agentes»,
// el estado «con cambios» y la píldora de permiso, cerrada y abierta.
// SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG; SEGUNDO_NIVEL_THEME=light, claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_chat_band.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart';
import 'console_agents/support/work_fake_client.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_dir == null) return;
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    final boundary =
        _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/F2-$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// A stand-in for the chat's input under the band.
class _Input extends StatelessWidget {
  const _Input();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Container(
        key: const ValueKey('f2-input'),
        height: 46,
        alignment: AlignmentDirectional.centerStart,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: ShapeDecoration(
          color: colors.surface,
          shape: StadiumBorder(side: BorderSide(color: colors.divider)),
        ),
        child: Text(
          'Escribe a Claude Code…',
          style: TextStyle(color: colors.textSecondary),
        ),
      ),
    );
  }
}

Future<FakeWork> _chat(
  WidgetTester tester,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
}) async {
  final env = FakeWork();
  serve(env, works, needs: needs);
  final turns = ValueNotifier(0);
  addTearDown(turns.dispose);
  await tester.pumpWidget(
    _frame(
      Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              const Spacer(),
              WorkChatBand(
                connection: env.connection,
                hub: env.hub,
                sessions: const {chatSession},
                session: chatSession,
                profile: 'atlas',
                finishedTurns: turns,
              ),
              const _Input(),
            ],
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

Future<void> _tapIf(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) return;
  await tester.tap(finder.first, warnIfMissed: false);
  await settle(tester);
}

void main() {
  setUpAll(() async => loadAppFonts());
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(1795800170 * 1000);
  });
  tearDown(() => debugWorkNow = DateTime.now);

  testWidgets('chat: trabajando y su hoja', (tester) async {
    _view(tester);
    await _chat(tester, [workingRow()]);
    await _shot(tester, 'chat-1-trabajando');
    await _tapIf(tester, find.byKey(const ValueKey('work-agents-pill')));
    await _shot(tester, 'chat-2-hoja');
    await endWork(tester);
  });

  testWidgets('chat: con cambios', (tester) async {
    _view(tester);
    await _chat(tester, [toSaveRow()]);
    await _shot(tester, 'chat-3-con-cambios');
    await endWork(tester);
  });

  testWidgets('chat: permiso cerrado y abierto', (tester) async {
    _view(tester);
    await _chat(tester, [runningRow()], needs: [fileNeed()]);
    await _shot(tester, 'chat-4-permiso');
    await _tapIf(tester, find.textContaining('pide permiso'));
    await _shot(tester, 'chat-5-permiso-abierto');
    await endWork(tester);
  });

  testWidgets('hilo: trabajando y su hoja', (tester) async {
    _view(tester);
    final env = FakeWork();
    serve(env, [workingRow()]);
    await tester.pumpWidget(
      _frame(
        WorkScreen(
          connection: env.connection,
          workId: runningWork,
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, 'hilo-1-trabajando');
    await _tapIf(tester, find.byKey(const ValueKey('work-agents-pill')));
    await _shot(tester, 'hilo-2-hoja');
    await endWork(tester);
  });

  testWidgets('hilo: permiso cerrado y abierto', (tester) async {
    _view(tester);
    final env = FakeWork();
    serve(env, [runningRow()]);
    env.client.answers['session.resume'] = (p) => {
      'session': {'id': p['session'], 'agent': 'claude', 'state': 'running'},
      'events': <Object>[],
      'more': false,
      'open_approvals': [
        {
          'request_id': 'acp-1',
          'title': 'Run this command?',
          'command': 'git rev-parse --git-common-dir',
          'choices': ['deny', 'once'],
          'cwd': '/home/me/work/tienda',
        },
      ],
      'running': true,
    };
    await tester.pumpWidget(
      _frame(
        WorkScreen(
          connection: env.connection,
          workId: runningWork,
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, 'hilo-3-permiso');
    await _tapIf(tester, find.textContaining('pide permiso'));
    await _shot(tester, 'hilo-4-permiso-abierto');
    await endWork(tester);
  });

  testWidgets('hilo: propuesta en solo lectura', (tester) async {
    _view(tester);
    final env = FakeWork(readOnly: true);
    final list = FakeConsoleAgentsServer.resultOf('work.list');
    final row = (list['works'] as List).cast<Map<String, dynamic>>().firstWhere(
      (w) => w['id'] == proposedWork,
    );
    serve(env, [row]);
    await tester.pumpWidget(
      _frame(
        WorkScreen(
          connection: env.connection,
          workId: proposedWork,
          hub: env.hub,
        ),
      ),
    );
    await settle(tester);
    await _shot(tester, 'hilo-5-propuesta-solo-lectura');
    await endWork(tester);
    WorkFeed.disposeShared();
  });
}
