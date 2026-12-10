// Remote STT never follows a redirect on its WebSocket upgrade: the token
// travels in the first message after the socket opens (or in the legacy
// `?token=` query), followed by microphone audio, so a followed redirect hands
// them to whatever origin the `Location` names. Production connector, real
// dart:io WebSocket and two real loopback servers, i.e. two origins.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/voice/stt_remote.dart';
import 'package:record/record.dart';

const _token = 'stt_SENTINEL_4b1d9e7a2c';
const _codes = [301, 302, 303, 307, 308];

/// The other origin: whatever reaches it is recorded; it accepts upgrades and
/// answers `ready`, as a server willing to take the token would.
class _Elsewhere {
  _Elsewhere._(this._server) {
    _server.listen((request) async {
      requests.add('${request.method} ${request.uri}');
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      socket.listen((message) {
        messages.add(message as Object);
        socket.add(jsonEncode({'type': 'ready'}));
      });
    });
  }

  final HttpServer _server;
  final List<WebSocket> _sockets = [];
  final List<String> requests = [];
  final List<Object> messages = [];

  static Future<_Elsewhere> start() async =>
      _Elsewhere._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  String get loginUrl => 'http://127.0.0.1:${_server.port}/login?rd=x';

  Future<void> close() async {
    await _server.close(force: true);
    for (final socket in _sockets) {
      unawaited(socket.close());
    }
  }
}

/// The STT server asked. [answer] decides, per connection (from 1), what to do
/// with the upgrade.
class _SttServer {
  _SttServer._(this._server, Future<void> Function(int, HttpRequest) answer) {
    _server.listen((request) {
      uris.add(request.uri);
      unawaited(answer(uris.length, request));
    });
  }

  final HttpServer _server;
  final List<Uri> uris = [];

  static Future<_SttServer> start(
    Future<void> Function(int connection, HttpRequest request) answer,
  ) async => _SttServer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    answer,
  );

  String get url => 'ws://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);
}

Future<void> _redirect(HttpRequest request, int code, String location) {
  request.response.statusCode = code;
  request.response.headers.set(HttpHeaders.locationHeader, location);
  return request.response.close();
}

/// First connection: a legacy server that does not know the auth message,
/// which is what makes the client retry with `?token=`.
Future<void> _rejectAuthMessage(HttpRequest request) async {
  final socket = await WebSocketTransformer.upgrade(request);
  socket.listen((_) {
    socket.add(
      jsonEncode({
        'type': 'error',
        'code': 'auth_message_unsupported',
        'message': 'Unknown message type auth',
      }),
    );
  });
}

class _Recorder implements ServerSttRecorder {
  int starts = 0;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    starts++;
    return const Stream<Uint8List>.empty();
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// A hung connect is a failure of its own, reported as such.
Future<bool> _ping(ServerSttEngine engine) => engine
    .ping(timeout: const Duration(seconds: 2))
    .timeout(
      const Duration(seconds: 8),
      onTimeout: () => fail('ping() never completed'),
    );

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

void _expectNothingReached(_Elsewhere elsewhere) {
  expect(
    elsewhere.messages,
    isEmpty,
    reason: 'the other origin must receive no message (token, audio)',
  );
  expect(
    elsewhere.requests,
    isEmpty,
    reason: 'the other origin must receive no request at all',
  );
}

void main() {
  late _Elsewhere elsewhere;

  setUp(() async {
    elsewhere = await _Elsewhere.start();
  });

  tearDown(() async {
    await elsewhere.close();
  });

  for (final code in _codes) {
    test('auth message: a $code to another origin sends it nothing', () async {
      final server = await _SttServer.start(
        (_, request) => _redirect(request, code, elsewhere.loginUrl),
      );
      addTearDown(server.close);
      final engine = ServerSttEngine(baseUrl: server.url, token: _token);
      addTearDown(engine.dispose);

      final ok = await _ping(engine);
      await _settle();

      _expectNothingReached(elsewhere);
      expect(ok, isFalse);
      // The server asked got the one upgrade; a failed handshake is not a
      // reason to fall back to the token in the query.
      expect(server.uris, hasLength(1));
      expect(server.uris.single.queryParameters, isNot(contains('token')));
    });

    test(
      'legacy ?token=: a $code to another origin sends it nothing',
      () async {
        final server = await _SttServer.start(
          (connection, request) => connection == 1
              ? _rejectAuthMessage(request)
              : _redirect(request, code, elsewhere.loginUrl),
        );
        addTearDown(server.close);
        final engine = ServerSttEngine(baseUrl: server.url, token: _token);
        addTearDown(engine.dispose);

        final ok = await _ping(engine);
        await _settle();

        _expectNothingReached(elsewhere);
        expect(ok, isFalse);
        expect(server.uris, hasLength(2));
        expect(server.uris.last.queryParameters['token'], _token);
      },
    );
  }

  // A redirect is now a failed handshake: it ends like any other one, with
  // the existing single retry and the public error, and the mic never opens.
  for (final code in [302, 401]) {
    test('listen(): a $code is retried once, then fails the turn', () async {
      final server = await _SttServer.start(
        (_, request) => _redirect(request, code, elsewhere.loginUrl),
      );
      addTearDown(server.close);
      final recorder = _Recorder();
      final engine = ServerSttEngine(
        baseUrl: server.url,
        token: _token,
        recorderFactory: () => recorder,
      );
      addTearDown(engine.dispose);

      final errors = <String>[];
      final done = Completer<void>();
      engine.listen().listen(
        (_) {},
        onError: (Object error) => errors.add('$error'),
        onDone: done.complete,
      );
      await done.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => fail('the turn never ended'),
      );
      await _settle();

      _expectNothingReached(elsewhere);
      expect(errors, ['Exception: Could not start server STT.']);
      expect(server.uris, hasLength(2));
      expect(recorder.starts, 0);
    });
  }

  test('a rejected upgrade without redirect makes ping() false', () async {
    final server = await _SttServer.start((_, request) async {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });
    addTearDown(server.close);
    final engine = ServerSttEngine(baseUrl: server.url, token: _token);
    addTearDown(engine.dispose);

    expect(await _ping(engine), isFalse);
    expect(server.uris, hasLength(1));
  });

  test('a refused connection makes ping() false', () async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final engine = ServerSttEngine(
      baseUrl: 'ws://127.0.0.1:$port',
      token: _token,
    );
    addTearDown(engine.dispose);

    expect(await _ping(engine), isFalse);
  });

  test('an unanswered upgrade times out and its socket is dropped', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final dropped = Completer<void>();
    final sockets = <Socket>[];
    server.listen((socket) {
      sockets.add(socket);
      socket.listen(
        (_) {},
        onError: (Object _) {},
        onDone: () {
          if (!dropped.isCompleted) dropped.complete();
        },
      );
    });
    addTearDown(() async {
      for (final socket in sockets) {
        socket.destroy();
      }
      await server.close();
    });
    final engine = ServerSttEngine(
      baseUrl: 'ws://127.0.0.1:${server.port}',
      token: _token,
    );
    addTearDown(engine.dispose);

    expect(await _ping(engine), isFalse);
    await dropped.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => fail('the client left the connection open'),
    );
    expect(sockets, hasLength(1));
  });
}
