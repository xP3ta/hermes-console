// M6 · los hilos que lanza el bot coordinador, en Conversaciones.
//
// Un hilo de creador `bot` trae siempre `origin.session` (el chat del bot:
// el plugin lo fija en `bots.py` y en el `work_create` materializado), así
// que la proyección de la lista nunca lo pinta como fila propia en «Chats»:
// con su chat listado queda plegado en la línea de recuento de esa tarjeta
// (v34) y, sin él, solo existe en «Todo». Estos tests piden que, además de
// lo que ya se ve (que no cambia), cada hilo del bot tenga su fila, en un
// estante propio marcado con el bot que los dirige: plegado al pie, tras
// «Terminados», como él (la lista pide su página siguiente al acercarse al
// pie, y cien filas abiertas ahí la retrasarían).
//
// M6_SHOTS_DIR=<carpeta> escribe las capturas (390 y 630 dp, oscuro y
// claro); sin ella son solo pruebas de maquetación. Datos sintéticos.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_directory.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_clock.dart';
import 'package:hermes_android/core/models/desktop_control_center.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/services/shared_gateway_pool.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_api_client.dart';
import '../support/hilos_redesign_support.dart';
import '../support/work_fake_client.dart';

const _connectionId = 'c1';
const _now = 1795800170;

/// The coordinator's own chat (a Desktop chat of the main profile, as on
/// the real server) and the threads it launched.
const _coordChat = '20261204_170647_7797ce';
const _coordTitle = 'Coordinar Console 1.5.0';
const _humanTitle = 'Efecto cristal en Android vs Apple';
const _botWorking = 'wrk_B0tW0rkingAAAAAAAAAAAA';
const _botWorkingTitle = 'Arreglar el inicio de sesión';
const _botDone = 'wrk_B0tD0neAAAAAAAAAAAAAA';
const _botDoneTitle = 'Subir la versión 1.5.0';
const _botElsewhere = 'wrk_B0tElsewhereAAAAAAAAA';
const _botElsewhereTitle = 'Revisar capturas de L11';
const _ownerWork = 'wrk_0wnerAAAAAAAAAAAAAAAA';
const _ownerTitle = 'Exportar pedidos a Excel';

final _shotsDir = Platform.environment['M6_SHOTS_DIR'];

SavedConnection _connection() => SavedConnection(
  id: _connectionId,
  label: 'Mi servidor',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'gateway-key',
  dashboardUrl: 'http://127.0.0.1:9119',
  agentsUrl: 'http://127.0.0.1:9',
  kind: InstanceKind.vps,
);

final class _Gateway extends TuiGatewayClient {
  _Gateway(super.connection);

  @override
  Future<ProjectTreeSnapshot> projectTree({String? profile}) async =>
      ProjectTreeSnapshot.fromJson(const {'projects': <Object>[]});

  @override
  Future<void> close() async {}
}

Map<String, dynamic> _chat(
  String id,
  String title, {
  required String source,
  required int lastActive,
}) => {
  'id': id,
  '_lineage_root_id': id,
  'title': title,
  'preview': '',
  'model': 'model-a',
  'source': source,
  'message_count': 4,
  'is_active': false,
  'started_at': lastActive - 200,
  'ended_at': lastActive,
  'last_active': lastActive,
  'archived': false,
  'profile': 'default',
  'input_tokens': 0,
};

/// The human chat (newest) over the coordinator's chat.
List<Map<String, dynamic>> _sessions() => [
  _chat('human-1', _humanTitle, source: 'mobile', lastActive: _now - 70),
  _chat(_coordChat, _coordTitle, source: 'desktop', lastActive: _now - 900),
];

/// [row] launched by the main profile's bot from [chat], as the plugin
/// stores it (`created_by.kind == 'bot'`, `origin.session` its chat).
Map<String, dynamic> _byBot(
  Map<String, dynamic> row, {
  required String id,
  required String title,
  String chat = _coordChat,
  double? at,
}) => row
  ..['id'] = id
  ..['title'] = title
  ..['created_by'] = {
    'kind': 'bot',
    'profile': 'default',
    'label': 'Hermes',
    'session': chat,
    'client': null,
  }
  ..['origin'] = {
    'kind': 'chat',
    'session': chat,
    'url': null,
    'ref': null,
    'title': null,
  }
  ..['created_at'] = (at ?? 1795800000.0) - 100
  ..['updated_at'] = at ?? 1795800000.0;

/// Two threads of the coordinator (one at work, one done to save), one of
/// the bot from a chat the list does not have, and one of the owner.
List<Map<String, dynamic>> _works() => [
  _byBot(
    workingRow(),
    id: _botWorking,
    title: _botWorkingTitle,
    at: 1795800125.0,
  ),
  _byBot(toSaveRow(), id: _botDone, title: _botDoneTitle, at: 1795800100.0),
  _byBot(
    toSaveRow(),
    id: _botElsewhere,
    title: _botElsewhereTitle,
    chat: 'not-listed',
    at: 1795800050.0,
  ),
  toSaveRow()
    ..['id'] = _ownerWork
    ..['title'] = _ownerTitle
    ..['origin'] = {'kind': 'none'}
    ..['created_by'] = {'kind': 'owner'},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secure = <String, String>{};

  setUpAll(() async {
    if (_shotsDir?.isNotEmpty ?? false) await loadAppFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedGatewayPool.debugDefaultLinger = Duration.zero;
    debugWorkNow = () => DateTime.fromMillisecondsSinceEpoch(_now * 1000);
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = call.arguments is Map
                ? Map<Object?, Object?>.from(call.arguments as Map)
                : const <Object?, Object?>{};
            switch (call.method) {
              case 'write':
                secure[args['key'] as String] = args['value'] as String;
                return null;
              case 'read':
                return secure[args['key']];
              case 'readAll':
                return Map<String, String>.of(secure);
              case 'delete':
                secure.remove(args['key']);
                return null;
            }
            return null;
          },
        );
  });

  tearDown(() {
    debugWorkNow = DateTime.now;
    SharedGatewayPool.debugDefaultLinger = null;
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          null,
        );
  });

  /// Conversations of [env]'s server over [sessions], [width] wide.
  Future<void> pumpList(
    WidgetTester tester,
    FakeWork env, {
    double width = 390,
    String themeId = 'console',
    List<Map<String, dynamic>>? sessions,
    List<String>? opened,
  }) async {
    final rows = sessions ?? _sessions();
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    String page() => jsonEncode({
      'sessions': rows,
      'data': rows,
      'total': rows.length,
      'limit': 100,
      'offset': 0,
    });
    final dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/sessions') {
          return http.Response(page(), 200);
        }
        return http.Response('{}', 404);
      }),
    );
    final api = testApiClient(
      baseUrl: 'http://127.0.0.1:8642',
      connectionId: _connectionId,
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/sessions')) {
          return http.Response(page(), 200);
        }
        if (request.url.path == '/api/status') {
          return http.Response('{}', 200);
        }
        return http.Response('{}', 404);
      }),
    );
    final repository = SessionRepository(dashboard, api);
    addTearDown(() {
      repository.close();
      dashboard.close();
    });
    final connection = _connection();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId(themeId),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: RepaintBoundary(
          child: SessionListScreen(
            connection: connection,
            connManager: manager,
            clientOverride: api,
            repositoryOverride: repository,
            agentsDirectory: ConsoleAgentsDirectory(hub: env.hub),
            gatewayFactory: (_) => _Gateway(connection),
            clockOverride: () => DateTime.fromMillisecondsSinceEpoch(
              _now * 1000,
            ),
            chatScreenBuilderOverride: opened == null
                ? null
                : (session) {
                    opened.add(session.id);
                    return Scaffold(
                      key: const ValueKey('stand-in-chat'),
                      body: Center(child: Text(session.title)),
                    );
                  },
          ),
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      if (find.byKey(const ValueKey('session-filter-all')).evaluate().isEmpty) {
        continue;
      }
      if (rows.isEmpty ||
          find.text(rows.first['title'] as String).evaluate().isNotEmpty) {
        break;
      }
    }
    await settle(tester);
  }

  double topOf(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  /// The bot's shelf, folded at first at the foot of the list.
  final botShelf = find.byKey(const ValueKey('session-bot-shelf'));
  final settledShelf = find.byKey(const ValueKey('session-settled-shelf'));

  /// [_sessions] and two closed more than a week ago (they fold into
  /// «Terminados»).
  List<Map<String, dynamic>> withSettled() => [
    ..._sessions(),
    _chat('old-1', 'Notas', source: 'mobile', lastActive: _now - 12 * 86400),
    _chat('old-2', 'Huerto', source: 'mobile', lastActive: _now - 17 * 86400),
  ];

  testWidgets('«Chats»: cada hilo del bot tiene su fila, en el estante '
      '«Dirige Hermes», y lo que ya se veía sigue igual', (tester) async {
    final env = FakeWork();
    serve(env, _works());
    final opened = <String>[];
    await pumpList(tester, env, opened: opened);

    // Lo de hoy, intacto: los dos chats, en su orden, y la tarjeta del
    // coordinador con su línea de hilos (v34).
    expect(find.text(_humanTitle), findsOneWidget);
    expect(find.text(_coordTitle), findsOneWidget);
    expect(topOf(tester, _humanTitle), lessThan(topOf(tester, _coordTitle)));
    expect(
      find.byKey(const ValueKey('session-threads-line-$_coordChat')),
      findsOneWidget,
    );
    // El hilo del dueño sin chat sigue siendo solo de «Todo».
    expect(find.text(_ownerTitle), findsNothing);
    expect(find.byKey(const ValueKey('work-orphan-$_ownerWork')), findsNothing);

    // Lo nuevo: un estante al pie, marcado con el bot que los dirige y
    // cuántos son (también el de un chat que la lista no tiene); plegado.
    expect(botShelf, findsOneWidget);
    expect(find.text('Dirige Hermes · 3 hilos'), findsOneWidget);
    expect(
      tester.getTopLeft(botShelf).dy,
      greaterThan(topOf(tester, _coordTitle)),
    );
    expect(find.text(_botWorkingTitle), findsNothing);

    // Abierto: cada hilo del bot, con su fila, el más reciente primero.
    await tester.tap(botShelf);
    await settle(tester);
    for (final (id, title) in const [
      (_botWorking, _botWorkingTitle),
      (_botDone, _botDoneTitle),
      (_botElsewhere, _botElsewhereTitle),
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
      expect(find.byKey(ValueKey('work-bot-$id')), findsOneWidget);
      // Ni plegados en la tarjeta ni como huérfanos: su propia sección.
      expect(find.byKey(ValueKey('work-orphan-$id')), findsNothing);
      expect(
        topOf(tester, title),
        greaterThan(tester.getTopLeft(botShelf).dy),
      );
    }
    expect(
      topOf(tester, _botWorkingTitle),
      lessThan(topOf(tester, _botDoneTitle)),
    );
    // Abrirlo no mueve las conversaciones.
    expect(topOf(tester, _humanTitle), lessThan(topOf(tester, _coordTitle)));

    // Una fila abre lo que abre un hilo de la lista: su chat.
    await tester.tap(find.byKey(const ValueKey('work-bot-$_botWorking')));
    await settle(tester);
    expect(opened, [_coordChat]);
    await endWork(tester);
  });

  testWidgets('«Terminados» queda donde estaba: el estante del bot va '
      'después', (tester) async {
    // Los mismos hilos, pero del dueño: la tarjeta del coordinador lleva la
    // misma línea y no hay estante del bot. Dónde está «Terminados».
    var env = FakeWork();
    serve(env, [
      for (final work in _works()) work..['created_by'] = {'kind': 'owner'},
    ]);
    await pumpList(tester, env, sessions: withSettled());
    expect(settledShelf, findsOneWidget);
    final alone = tester.getTopLeft(settledShelf).dy;
    await endWork(tester);

    // Con ellos, en el mismo sitio.
    env = FakeWork();
    serve(env, _works());
    await pumpList(tester, env, sessions: withSettled());
    expect(settledShelf, findsOneWidget);
    expect(tester.getTopLeft(settledShelf).dy, alone);
    final bot = botShelf.evaluate().isEmpty
        ? null
        : tester.getTopLeft(botShelf).dy;
    if (bot != null) expect(bot, greaterThan(alone));
    await endWork(tester);
  });

  testWidgets('«Todo»: el hilo del bot cuyo chat no está sale una vez, '
      'como huérfano; los del coordinador, en el estante del bot', (
    tester,
  ) async {
    final env = FakeWork();
    serve(env, _works());
    await pumpList(tester, env);
    await tester.tap(find.byKey(const ValueKey('session-filter-everything')));
    await settle(tester);

    // Lo de hoy en «Todo», intacto: los huérfanos (el del bot y el del
    // dueño) son filas `work-orphan-`.
    expect(
      find.byKey(const ValueKey('work-orphan-$_botElsewhere')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('work-orphan-$_ownerWork')),
      findsOneWidget,
    );
    // Sin repetirse en el estante del bot: los del coordinador.
    expect(find.text('Dirige Hermes · 2 hilos'), findsOneWidget);
    await tester.tap(botShelf);
    await settle(tester);
    expect(find.byKey(const ValueKey('work-bot-$_botElsewhere')), findsNothing);
    expect(find.text(_botElsewhereTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('work-bot-$_botWorking')), findsOneWidget);
    expect(find.byKey(const ValueKey('work-bot-$_botDone')), findsOneWidget);
    await endWork(tester);
  });

  testWidgets('sin hilos del bot no hay estante', (tester) async {
    final env = FakeWork();
    serve(env, [_works().last]);
    await pumpList(tester, env);
    expect(botShelf, findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('work-bot-'),
      ),
      findsNothing,
    );
    await endWork(tester);
  });

  Future<void> save(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull);
    final dir = _shotsDir;
    if (dir == null || dir.isEmpty) return;
    await tester.runAsync(() async {
      var object = tester.renderObject(find.byType(SessionListScreen));
      while (object is! RenderRepaintBoundary) {
        object = object.parent!;
      }
      final image = await object.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      Directory(dir).createSync(recursive: true);
      File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  group('capturas', () {
    const themes = {'console': 'oscuro', 'console-light': 'claro'};
    for (final width in const [390.0, 630.0]) {
      for (final MapEntry(key: themeId, value: tema) in themes.entries) {
        final tag = '${width.toInt()}-$tema';
        testWidgets('conversaciones con hilos del bot $tag', (tester) async {
          final env = FakeWork();
          serve(env, _works());
          await pumpList(
            tester,
            env,
            width: width,
            themeId: themeId,
            sessions: withSettled(),
          );
          await save(tester, 'conversaciones-bot-$tag');
          // The bot's shelf opened, where it exists.
          if (botShelf.evaluate().isNotEmpty) {
            await tester.tap(botShelf);
            await settle(tester);
            await save(tester, 'conversaciones-bot-abierto-$tag');
          }
          await endWork(tester);
        });
      }
    }
  });
}
