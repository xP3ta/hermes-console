// Medir en el móvil qué lee cada pantalla al abrirse (el propietario, 8 dic): la línea
// `[extensiones]` de Extensiones, generalizada a todas las lecturas.
// «[lecturas] #<carga> <pantalla> <lectura> t=<ms>ms ok|fallo» en logcat,
// contado desde que se abrió la pantalla; cada lectura dice también cuándo se
// pidió («pedida»). Solo nombres de lectura y tiempos: nada de parámetros,
// ids, perfiles ni contenido.
import 'dart:async';

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/services/origin_bound_http_client.dart';
import 'package:hermes_android/core/services/screen_read_timing.dart';
import 'package:hermes_android/core/widgets/workspace/chat_workspace.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _line = RegExp(
  r'^\[lecturas\] #(\d+) ([A-Za-z][A-Za-z0-9_-]*) (.+?)( pedida)? '
  r't=(\d+)ms( ok| fallo)?$',
);

List<String> _capture() {
  ScreenReadTiming.reset();
  final lines = <String>[];
  ScreenReadTiming.log = lines.add;
  addTearDown(ScreenReadTiming.reset);
  return lines;
}

String _read(String line) => _line.firstMatch(line)!.group(3)!;

void main() {
  test('una petición REST dice cuándo se pidió y cuándo terminó su cuerpo, '
      'con la forma de la ruta: sin perfil, id ni query', () async {
    final lines = _capture();
    final body = StreamController<List<int>>();
    final client = OriginBoundHttpClient(
      MockClient.streaming(
        (request, _) async => http.StreamedResponse(body.stream, 200),
      ),
    );
    ScreenReadTiming.opened('sessions');
    final response = await client.send(
      http.Request(
        'GET',
        Uri.parse(
          'http://127.0.0.1:9119/api/profiles/infra/sessions/'
          '20261208_abc123/messages?profile=infra&q=secreto',
        ),
      ),
    );
    final read = response.stream.toList();
    await pumpEventQueue();
    // Headers are in; the body is not: the read has not arrived yet.
    expect(lines.where((l) => l.endsWith(' ok')), isEmpty);
    body.add([1, 2, 3]);
    await body.close();
    await read;

    expect(lines, everyElement(matches(_line)));
    expect(
      lines.first,
      '[lecturas] #${_load(lines.first)} sessions abierta t=0ms',
    );
    const route = 'GET /api/profiles/:id/sessions/:id/messages';
    expect(lines.where((l) => l.contains('$route pedida t=')), hasLength(1));
    expect(lines.last, matches(RegExp(r' t=\d+ms ok$')));
    expect(_read(lines.last), route);
    for (final secret in ['infra', 'abc123', '20261208', 'secreto', '9119']) {
      expect(lines.join('\n'), isNot(contains(secret)), reason: secret);
    }
  });

  test('una respuesta de error o una petición que no llega cuentan como '
      '«fallo»', () async {
    final lines = _capture();
    var fail = false;
    final client = OriginBoundHttpClient(
      MockClient((_) async {
        if (fail) throw http.ClientException('synthetic');
        return http.Response('{}', 500);
      }),
    );
    ScreenReadTiming.opened('cron');
    await client.get(Uri.parse('http://127.0.0.1:9119/api/cron/jobs'));
    fail = true;
    await expectLater(
      client.get(Uri.parse('http://127.0.0.1:9119/api/cron/jobs')),
      throwsA(isA<http.ClientException>()),
    );
    final arrivals = lines.where((l) => !l.contains(' pedida ')).skip(1);
    expect(arrivals, hasLength(2));
    expect(arrivals, everyElement(endsWith(' fallo')));
  });

  test('sin pantalla abierta, o pasada su ventana, no se escribe nada ni se '
      'toca la respuesta', () async {
    final lines = _capture();
    final client = OriginBoundHttpClient(
      MockClient((_) async => http.Response('hola', 200)),
    );
    final first = await client.get(Uri.parse('http://127.0.0.1:9119/api/x'));
    expect(first.body, 'hola');
    expect(lines, isEmpty);

    ScreenReadTiming.window = Duration.zero;
    ScreenReadTiming.opened('voice');
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final late = await client.get(Uri.parse('http://127.0.0.1:9119/api/x'));
    expect(late.body, 'hola');
    expect(lines, hasLength(1), reason: 'only «abierta»');
  });

  test('RPC: solo el nombre del método; uno raro sale «:id»', () async {
    final lines = _capture();
    ScreenReadTiming.opened('missionControl');
    final ok = Completer<Object?>();
    final ko = Completer<Object?>();
    final okRead = ScreenReadTiming.wrap(
      ScreenReadTiming.rpc('session.list'),
      ok.future,
    );
    final koRead = ScreenReadTiming.wrap(
      ScreenReadTiming.agents('work.list'),
      ko.future,
    );
    final oddRead = ScreenReadTiming.wrap(
      ScreenReadTiming.rpc('Bearer abc/../x'),
      Future<Object?>.value(),
    );
    ok.complete({'sessions': <Object>[]});
    ko.completeError(StateError('synthetic'));
    // The caller still sees its own value and its own error.
    expect(await okRead, {'sessions': <Object>[]});
    await expectLater(koRead, throwsStateError);
    await oddRead;
    await pumpEventQueue();

    expect(lines, everyElement(matches(_line)));
    final arrivals = {
      for (final l in lines.where((l) => !l.contains(' pedida ')).skip(1))
        _read(l): l.split(' ').last,
    };
    expect(arrivals, {
      'rpc session.list': 'ok',
      'rpc-agentes work.list': 'fallo',
      'rpc :id': 'ok',
    });
    expect(lines.join('\n'), isNot(contains('Bearer')));
  });

  test('un error que nadie espera sigue saliendo como no manejado: medir '
      'no lo absorbe', () async {
    _capture();
    ScreenReadTiming.opened('sessions');
    final uncaught = <Object>[];
    await runZonedGuarded(() async {
      unawaited(
        ScreenReadTiming.wrap(
          ScreenReadTiming.rpc('session.list'),
          Future<Object?>.error(StateError('synthetic')),
        ),
      );
      await pumpEventQueue();
    }, (error, _) => uncaught.add(error));
    expect(uncaught, [isA<StateError>()]);
  });

  test('un cuerpo que el lector corta, o una respuesta de error que nadie '
      'lee, dicen «fallo»; no se quedan en «pedida»', () async {
    final lines = _capture();
    final client = OriginBoundHttpClient(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('/missing')) {
          return http.StreamedResponse(const Stream.empty(), 404);
        }
        return http.StreamedResponse(
          Stream.fromIterable([
            [1],
            [2],
            [3],
          ]),
          200,
        );
      }),
    );
    ScreenReadTiming.opened('sessions');
    final cut = await client.send(
      http.Request('GET', Uri.parse('http://127.0.0.1:9119/api/sessions')),
    );
    await for (final _ in cut.stream) {
      break;
    }
    await client.send(
      http.Request('GET', Uri.parse('http://127.0.0.1:9119/api/missing')),
    );
    await pumpEventQueue();
    final arrivals = {
      for (final l in lines.where((l) => !l.contains(' pedida ')).skip(1))
        _read(l): l.split(' ').last,
    };
    expect(arrivals, {
      'GET /api/sessions': 'fallo',
      'GET /api/:id': 'fallo',
    });
  });

  test('la propia pantalla reclama la marca del menú (una carga); otra '
      'pantalla, otra', () {
    final lines = _capture();
    ScreenReadTiming.opened('cron');
    ScreenReadTiming.opened('cron', owner: Object());
    ScreenReadTiming.opened('kanban');
    expect(lines.where((l) => l.contains(' abierta ')), hasLength(2));
    expect(lines.first, contains(' cron abierta '));
    expect(lines.last, contains(' kanban abierta '));
  });

  // Coordinación (8 dic, puntos 2 y 5): la identidad es la instancia, no el
  // nombre. Cerrar y reabrir una pantalla en menos de 2 s son dos aperturas.
  test('cerrar y reabrir la misma pantalla en menos de 2 s son dos cargas, '
      'venga o no del menú', () {
    final lines = _capture();
    // From a Home card twice: two instances.
    ScreenReadTiming.opened('cron', owner: Object());
    ScreenReadTiming.opened('cron', owner: Object());
    // From the menu twice: each mark is claimed by its own instance.
    ScreenReadTiming.opened('kanban');
    ScreenReadTiming.opened('kanban', owner: Object());
    ScreenReadTiming.opened('kanban');
    ScreenReadTiming.opened('kanban', owner: Object());
    expect(lines.where((l) => l.contains(' cron abierta ')), hasLength(2));
    expect(lines.where((l) => l.contains(' kanban abierta ')), hasLength(2));
  });

  testWidgets('la hoja Cambios del chat: elegirla y montarla es una carga; '
      'restaurada sin elegirla, también una', (tester) async {
    final lines = _capture();
    final workspace = ChatWorkspaceController();
    addTearDown(workspace.dispose);
    workspace.open(ChatWorkspaceTab.git);
    await tester.pumpWidget(
      const ScreenReadMark(screen: 'cambios', child: SizedBox()),
    );
    expect(lines.where((l) => l.contains(' abierta ')), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      const ScreenReadMark(screen: 'cambios', child: SizedBox()),
    );
    expect(lines.where((l) => l.contains(' abierta ')), hasLength(2));
  });

  test('la sonda de salud de console-agents (cliente propio) también se '
      'mide', () async {
    final lines = _capture();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.statusCode = request.uri.path == '/v1/health'
          ? 200
          : 404;
      unawaited(request.response.close());
    });
    ScreenReadTiming.opened('projects');
    // A widget test earlier in this file installed flutter_test's fake
    // HttpClient (every request answers 400); this probe needs the socket.
    final up = await HttpOverrides.runWithHttpOverrides(
      () => ConsoleAgentsHub.defaultHealthProbe(
        Uri.parse('http://127.0.0.1:${server.port}/v1/health'),
      ),
      _RealHttp(),
    );
    expect(up, isTrue);
    expect(
      lines.where((l) => !l.contains(' pedida ')).skip(1).single,
      matches(RegExp(r' projects GET /v1/health t=\d+ms ok$')),
    );
  });

  test('abrir otra pantalla empieza otra carga; lo ya pedido llega con su '
      'número', () async {
    final lines = _capture();
    ScreenReadTiming.opened('kanban');
    final slow = Completer<Object?>();
    unawaited(
      ScreenReadTiming.wrap(ScreenReadTiming.rpc('kanban.board'), slow.future),
    );
    ScreenReadTiming.opened('projects');
    unawaited(
      ScreenReadTiming.wrap(
        ScreenReadTiming.rpc('profiles.list'),
        Future<Object?>.value(),
      ),
    );
    slow.complete(null);
    await pumpEventQueue();
    final kanban = _load(lines.first);
    final projects = _load(
      lines.singleWhere((l) => l.contains(' projects abierta ')),
    );
    expect(projects, isNot(kanban));
    expect(
      lines.singleWhere((l) => l.contains('kanban.board t=')),
      startsWith('[lecturas] #$kanban kanban '),
    );
    expect(
      lines.singleWhere((l) => l.contains('profiles.list t=')),
      startsWith('[lecturas] #$projects projects '),
    );
  });

  test('la pestaña Cambios del chat abre su carga; las otras pestañas no',
      () {
    final lines = _capture();
    final workspace = ChatWorkspaceController();
    addTearDown(workspace.dispose);
    workspace.open(ChatWorkspaceTab.terminal);
    expect(lines, isEmpty);
    workspace.open(ChatWorkspaceTab.git);
    expect(
      lines.single,
      matches(RegExp(r'^\[lecturas\] #\d+ cambios abierta')),
    );
    workspace.activate(ChatWorkspaceTab.terminal);
    workspace.activate(ChatWorkspaceTab.git);
    expect(lines, hasLength(2));
  });
}

String _load(String line) => _line.firstMatch(line)!.group(1)!;

/// The platform's own HttpClient, under any override a test installed.
class _RealHttp extends HttpOverrides {}
