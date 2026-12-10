// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:hermes_android/core/services/ssh_gateway_transport.dart';

class FakeGatewayRequest {
  FakeGatewayRequest(this.method, this.uri, this.headers, this.body);

  final String method;
  final Uri uri;
  final Map<String, List<String>> headers;
  final String body;
}

/// The test server stands in for remote loopback. The production client sees
/// only SSHSocket byte streams returned by forward(), even in this fixture.
class FakeSshGatewayPeer implements SshGatewayPeer {
  FakeSshGatewayPeer(
    this.server, {
    this.apiOrigin,
    this.legacy = false,
    this.onlyLocalBin = false,
    this.serveError,
  });

  final HttpServer server;
  final String? apiOrigin;
  final bool legacy;
  final bool onlyLocalBin;
  final String? serveError;
  final commands = <String>[];
  final channels = <(String, int)>[];
  final requests = <Map<String, dynamic>>[];
  final minted = <String>[];
  final mintSeen = Completer<void>();
  Completer<void>? holdMint;
  String? mintError;
  final _streams = <SSHSocket>[];
  final _execs = <FakeTicketCommand>[];
  final _done = Completer<void>();

  @override
  Future<void> get done => _done.future;

  @override
  Future<SSHSocket> forward(String host, int port) async {
    channels.add((host, port));
    final socket = await SSHSocket.connect('127.0.0.1', server.port);
    if (_done.isCompleted) socket.destroy();
    _streams.add(socket);
    return socket;
  }

  @override
  Future<SSHSession> execute(String command) async {
    commands.add(command);
    final session = FakeTicketCommand();
    _execs.add(session);
    if (command.endsWith('--probe --json')) {
      if (legacy || (onlyLocalBin && command.startsWith('hermes '))) {
        session.exitCode = 127;
        session.close();
      } else {
        session.reply({
          'protocol': 1,
          'purposes': [
            'native-http',
            'interactive',
            'native-profile-create',
            'native-profile-registry',
          ],
          'windows_service_session': false,
        });
        session.close();
      }
    } else if (command.endsWith('--serve --json')) {
      if (serveError != null) {
        session.reply({
          'type': 'error',
          'error': {'code': serveError},
        });
        session.exitCode = 5;
        session.close();
      } else {
        session.reply({
          'type': 'hello',
          'protocol': 1,
          'endpoint': {
            'api_origin': apiOrigin ?? 'http://127.0.0.1:${server.port}',
            'runtime_protocol': 1,
            'instance_id': 'test-gateway',
            'profile_id': '/fake/hermes',
            'capabilities': ['session-authority-v1'],
          },
        });
        session.onWrite = (line) async {
          final message = jsonDecode(line) as Map<String, dynamic>;
          requests.add(message);
          if (!mintSeen.isCompleted) mintSeen.complete();
          await holdMint?.future;
          if (session.isClosed) return;
          final error = mintError;
          if (error != null) {
            session.reply({
              'id': message['id'],
              'ok': false,
              'error': {'code': error},
            });
            return;
          }
          final ticket = 'fake-${requests.length}-${message['id']}'.padRight(
            43,
            'x',
          );
          minted.add(ticket);
          session.reply({
            'id': message['id'],
            'ok': true,
            'ticket': ticket,
            'expires_in': 30,
          });
        };
      }
    } else {
      throw StateError('Unexpected SSH command');
    }
    return session;
  }

  @override
  void close() {
    if (_done.isCompleted) return;
    for (final session in _execs) {
      session.close();
    }
    for (final stream in _streams) {
      stream.destroy();
    }
    _done.complete();
  }
}

class FakeTicketCommand implements SSHSession {
  final _stdout = StreamController<Uint8List>();
  final _stderr = StreamController<Uint8List>();
  final _done = Completer<void>();
  Future<void> Function(String)? onWrite;

  bool get isClosed => _done.isCompleted;

  @override
  int? exitCode = 0;

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => _stderr.stream;

  @override
  Future<void> get done => _done.future;

  @override
  void write(Uint8List data) {
    unawaited(onWrite!(utf8.decode(data)));
  }

  void reply(Map<String, Object?> message) {
    final line = utf8.encode('${jsonEncode(message)}\n');
    // Split across SSH packets, including inside quoted JSON strings.
    _stdout.add(Uint8List.sublistView(line, 0, 7));
    _stdout.add(Uint8List.sublistView(line, 7));
  }

  @override
  void close() {
    if (isClosed) return;
    _done.complete();
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<HttpServer> fakeGatewayServer(
  List<FakeGatewayRequest> requests, {
  String Function(List<String>)? protocolSelector,
  bool redirect = false,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final headers = <String, List<String>>{};
    request.headers.forEach((name, values) => headers[name] = values);
    final body = await utf8.decoder.bind(request).join();
    requests.add(
      FakeGatewayRequest(request.method, request.uri, headers, body),
    );

    if (redirect) {
      request.response
        ..statusCode = HttpStatus.temporaryRedirect
        ..headers.set('Location', '/api/redirected');
      await request.response.close();
    } else if (request.uri.path == '/api/ws') {
      final socket = await WebSocketTransformer.upgrade(
        request,
        protocolSelector:
            protocolSelector ?? (_) => SshGatewayTransport.protocol,
      );
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {'type': 'gateway.ready', 'payload': <String, dynamic>{}},
        }),
      );
      socket.listen((frame) {
        final message = jsonDecode(frame as String) as Map;
        if (message.containsKey('id')) {
          socket.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': message['id'],
              'result': <String, dynamic>{},
            }),
          );
        }
      }, onError: (Object _) {});
    } else {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({'profiles': [], 'sessions': [], 'version': '0.23.4'}),
      );
      await request.response.close();
    }
  });
  return server;
}
