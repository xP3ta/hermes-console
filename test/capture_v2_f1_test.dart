// Barrido visual F1 (solo captura): el compositor del hilo y del chat de un
// agente, y la sección «Chat» de Ajustes. SEGUNDO_NIVEL_DIR=<carpeta> escribe
// PNG; SEGUNDO_NIVEL_THEME=light para el tema claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_busy_input.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';
import 'package:hermes_android/core/settings/settings_sections.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart'
    show ConsoleSendButton;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'console_agents/support/work_fake_client.dart';
import 'support/nav_harness.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

const _claude = 'cas_C0deAAAAAAAAAAAAAAAAAA';

Work _work({String? busy = _claude}) {
  final raw = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final json = FakeConsoleAgentsServer.copy(raw.cast<String, dynamic>());
  for (final agent in (json['agents'] as List).cast<Map<String, dynamic>>()) {
    agent['turn'] = agent['session'] == busy ? 'running' : 'idle';
  }
  return Work.fromJson(json)!;
}

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

void _view(WidgetTester tester, [Size size = const Size(412, 915)]) {
  tester.view.physicalSize = size;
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
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Widget _box(WorkFeed feed, Work work, {String? fixed}) => Scaffold(
  body: Align(
    alignment: Alignment.bottomCenter,
    child: WorkComposer(
      work: work,
      feed: feed,
      fixedTarget: fixed,
      onStop: fixed == null ? null : () {},
      onSend: (text, {required session, required now, attachments}) async =>
          now ? WorkDelivery.now : WorkDelivery.queued,
      onBot: (_, _) async {},
    ),
  ),
);

Future<WorkFeed> _feed() async {
  final env = FakeWork();
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  return feed;
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(WorkBusyInputPrefs.debugReset);

  testWidgets('F1 hilo: trabajando', (tester) async {
    _view(tester);
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work())));
    await settle(tester);
    await _shot(tester, 'F1-hilo-trabajando');
    await endWork(tester);
  });

  testWidgets('F1 hilo: parado', (tester) async {
    _view(tester);
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work(busy: null))));
    await settle(tester);
    await _shot(tester, 'F1-hilo-parado');
    await endWork(tester);
  });

  testWidgets('F1 hilo: escribiendo', (tester) async {
    _view(tester);
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work())));
    await settle(tester);
    await tester.enterText(
      find.byType(EditableText).first,
      'Usa los tokens del tema, no hex',
    );
    await settle(tester);
    await _shot(tester, 'F1-hilo-escribiendo');
    await endWork(tester);
  });

  testWidgets('F1 hilo: destinatario', (tester) async {
    _view(tester);
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work())));
    await settle(tester);
    // The thin box draws the recipient only while writing (v29).
    await tester.tap(find.byType(EditableText).first);
    await settle(tester);
    var chooser = find.byKey(const ValueKey('work-recipient'));
    if (chooser.evaluate().isEmpty) {
      chooser = find.byKey(const ValueKey('work-target'));
    }
    if (chooser.evaluate().isNotEmpty) {
      await tester.tap(chooser);
      await settle(tester);
    }
    expect(find.byKey(const ValueKey('work-targets')), findsOneWidget);
    await _shot(tester, 'F1-hilo-destinatario');
    await endWork(tester);
  });

  testWidgets('F1 chat de agente: trabajando', (tester) async {
    _view(tester);
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work(), fixed: _claude)));
    await settle(tester);
    await _shot(tester, 'F1-agente-trabajando');
    await endWork(tester);
  });

  testWidgets('F1 hilo: modo cola con mensaje en cola', (tester) async {
    _view(tester);
    SharedPreferences.setMockInitialValues({'work_busy_input_v1': 'queue'});
    final feed = await _feed();
    await tester.pumpWidget(_frame(_box(feed, _work())));
    await settle(tester);
    await tester.enterText(
      find.byType(EditableText).first,
      'Usa los tokens del tema, no hex',
    );
    await settle(tester);
    var send = find.byKey(const ValueKey('work-send'));
    if (send.evaluate().isEmpty) send = find.byType(ConsoleSendButton);
    if (send.evaluate().isNotEmpty) await tester.tap(send);
    await settle(tester);
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(tester);
    await _shot(tester, 'F1-hilo-cola');
    await endWork(tester);
  });

  testWidgets('F1 ajustes: chat', (tester) async {
    _view(tester, const Size(412, 1400));
    final manager = await navManager();
    await tester.pumpWidget(
      RepaintBoundary(
        key: _key,
        child: MaterialApp(
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          locale: const Locale('es'),
          theme: _light ? AppTheme.hermesRedLight : AppTheme.hermesRedDark,
          home: SettingsSectionScreen(
            section: SettingsSection.chat,
            connection: navConnection(),
            connManager: manager,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _shot(tester, 'F1-ajustes-chat');
  });
}
