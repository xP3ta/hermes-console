// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:dartssh2/dartssh2.dart';
import 'package:http/http.dart' as http;

/// Errors crossing either SSH boundary carry only local codes. Remote stderr,
/// JSON parse errors, and errors from HTTP with a ticket in flight stay here.
enum SshGatewayFailure {
  unsupported,
  gatewayNotRunning,
  gatewayUnavailable,
  invalidEndpoint,
  transport,
  paused,
  unsupportedFeature,
  profileUnavailable,
}

class SshGatewayException implements Exception {
  const SshGatewayException(this.failure);

  final SshGatewayFailure failure;

  @override
  String toString() => 'SshGatewayException(${failure.name})';
}

abstract interface class SshGatewayPeer {
  Future<SSHSession> execute(String command);
  Future<SSHSocket> forward(String host, int port);
  Future<void> get done;
  void close();
}

class DartSshGatewayPeer implements SshGatewayPeer {
  DartSshGatewayPeer(this.client);

  final SSHClient client;

  @override
  Future<SSHSession> execute(String command) => client.execute(command);

  // dartssh2 opens a direct-tcpip SSH channel here. It binds no local Socket.
  @override
  Future<SSHSocket> forward(String host, int port) =>
      client.forwardLocal(host, port);

  @override
  Future<void> get done => client.done;

  @override
  void close() => client.close();
}

/// One authenticated SSH connection and its ticket command. Each HTTP request
/// or WebSocket upgrade claims one fresh SSH channel and spends one ticket on
/// it. A new transport always gets its own hello and the current remote port.
class SshGatewayTransport {
  SshGatewayTransport._(this._peer, this._command) {
    unawaited(_peer.done.then((_) => close(), onError: (Object _) => close()));
    _stdout = _lines(
      _command.stdout,
    ).listen(_receive, onDone: close, onError: (Object _) => close());
  }

  // Placeholder for the app's relative API paths. Only the HTTP adapter sees
  // this origin. The real target and Host header come from the verified hello.
  static const requestHost = 'hermes-ssh.test';
  static final requestOrigin = Uri(scheme: 'http', host: requestHost);
  static const protocol = 'hermes-gateway-v1';
  static const _ticketProtocolPrefix = 'hermes-gateway-ticket.';
  static const _ticketHeader = 'X-Hermes-Gateway-Ticket';
  static const _nativeHttp = 'native-http';
  static const _interactive = 'interactive';
  static const _create = 'native-profile-create';
  static const _registry = 'native-profile-registry';
  static const _commands = ['hermes', r'"$HOME/.local/bin/hermes"'];
  static const _commandBudget = Duration(seconds: 10);
  static const _maxReplyBytes = 64 * 1024;

  final SshGatewayPeer _peer;
  final SSHSession _command;
  final _hello = Completer<Uri>();
  late final StreamSubscription<String> _stdout;
  final _pending = <int, Completer<String>>{};
  Set<String> _purposes = const {};
  Uri? _origin;
  int _nextId = 0;
  bool _closed = false;

  bool get isClosed => _closed;

  static Future<SshGatewayTransport> open(SshGatewayPeer peer) async {
    try {
      // 0.23.4 hermes_cli/gateway_runtime_tickets.py:122–163 and
      // hermes_cli/subcommands/gateway.py:151–171. Both verbs only inspect
      // the running gateway. The executable chosen by probe also runs serve.
      for (final executable in _commands) {
        final probe = await _exec(
          peer,
          '$executable gateway tickets --probe --json',
        );
        try {
          final replies = await _lines(
            probe.stdout,
          ).take(2).toList().timeout(_commandBudget);
          await probe.done.timeout(_commandBudget);
          final reply = replies.length == 1 ? _object(replies.single) : null;
          final purposes = reply?['purposes'];
          if (probe.exitCode != 0 ||
              reply?['protocol'] != 1 ||
              purposes is! List ||
              !purposes.contains(_nativeHttp) ||
              !purposes.contains(_interactive)) {
            continue;
          }
          final command = await _exec(
            peer,
            '$executable gateway tickets --serve --json',
          );
          final transport = SshGatewayTransport._(peer, command)
            .._purposes = purposes.whereType<String>().toSet();
          try {
            await transport._hello.future.timeout(_commandBudget);
            if (transport.isClosed) {
              throw const SshGatewayException(SshGatewayFailure.transport);
            }
            return transport;
          } catch (_) {
            transport.close();
            rethrow;
          }
        } finally {
          probe.close();
        }
      }
      throw const SshGatewayException(SshGatewayFailure.unsupported);
    } catch (error) {
      peer.close();
      if (error is SshGatewayException) rethrow;
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
  }

  static Future<SSHSession> _exec(SshGatewayPeer peer, String command) async {
    final session = await peer.execute(command).timeout(_commandBudget);
    // Both streams share the SSH channel's flow control. Discard stderr
    // without decoding it, including during the long-lived ticket command.
    unawaited(session.stderr.drain<void>().catchError((Object _) {}));
    unawaited(session.done.catchError((Object _) {}));
    return session;
  }

  static Stream<String> _lines(Stream<List<int>> bytes) async* {
    final line = BytesBuilder(copy: false);
    await for (final chunk in bytes) {
      var start = 0;
      for (var i = 0; i <= chunk.length; i++) {
        if (i < chunk.length && chunk[i] != 10) continue;
        if (line.length + i - start > _maxReplyBytes) {
          throw const SshGatewayException(SshGatewayFailure.transport);
        }
        if (i > start) line.add(chunk.sublist(start, i));
        if (i < chunk.length) {
          final text = utf8
              .decode(line.takeBytes(), allowMalformed: true)
              .trim();
          if (text.isNotEmpty) yield text;
        }
        start = i + 1;
      }
    }
    if (line.isNotEmpty) {
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
  }

  static Map<String, dynamic>? _object(String line) {
    try {
      final value = jsonDecode(line);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  static final _bareLoopback = RegExp(
    r'^http://(127\.0\.0\.1|\[::1\]):([0-9]{1,5})/?$',
  );
  static final _ticketPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

  void _receive(String line) {
    if (_closed) return;
    final reply = _object(line);
    if (_origin == null) {
      _receiveHello(reply);
      return;
    }
    final id = reply?['id'];
    final result = id is int ? _pending.remove(id) : null;
    if (result == null) {
      close();
      return;
    }
    // gateway_runtime_tickets.py:77–119; gateway/runtime_bootstrap.py:25–76.
    final ticket = reply?['ticket'];
    if (reply?['ok'] == true &&
        reply?['expires_in'] == 30 &&
        ticket is String &&
        _ticketPattern.hasMatch(ticket)) {
      result.complete(ticket);
      return;
    }
    final error = reply?['error'];
    if (reply?['ok'] == false &&
        error is Map &&
        (error['code'] == 'profile_not_served' ||
            error['code'] == 'unknown_profile')) {
      result.completeError(
        const SshGatewayException(SshGatewayFailure.profileUnavailable),
      );
      return;
    }
    // A refusal of this one request (its id answered): a profile name or a
    // purpose the command does not take says nothing about the gateway, so
    // the shared connection and a running chat stay up.
    if (reply?['ok'] == false &&
        error is Map &&
        (error['code'] == 'invalid_request' ||
            error['code'] == 'unsupported_purpose')) {
      result.completeError(
        const SshGatewayException(SshGatewayFailure.unsupportedFeature),
      );
      return;
    }
    // There may be a different gateway at a new port. Nothing is retried
    // here. A subsequent request opens --serve again and uses its new hello.
    result.completeError(
      const SshGatewayException(SshGatewayFailure.gatewayUnavailable),
    );
    close();
  }

  void _receiveHello(Map<String, dynamic>? reply) {
    final error = reply?['error'];
    if (reply?['type'] == 'error' && error is Map) {
      close(
        error['code'] == 'absent'
            ? SshGatewayFailure.gatewayNotRunning
            : SshGatewayFailure.gatewayUnavailable,
      );
      return;
    }
    final endpoint = reply?['endpoint'];
    final origin = endpoint is Map ? endpoint['api_origin'] : null;
    final match = origin is String ? _bareLoopback.firstMatch(origin) : null;
    final port = int.tryParse(match?.group(2) ?? '');
    // gateway/webapp_listener.py:240–243 emits plain HTTP; Desktop checks
    // the numeric loopback origin and authority in local-gateway.ts:172–181.
    if (reply?['type'] != 'hello' ||
        reply?['protocol'] != 1 ||
        endpoint is! Map ||
        endpoint['runtime_protocol'] != 1 ||
        endpoint['instance_id'] is! String ||
        (endpoint['instance_id'] as String).isEmpty ||
        endpoint['profile_id'] is! String ||
        (endpoint['profile_id'] as String).isEmpty ||
        endpoint['capabilities'] is! List ||
        !(endpoint['capabilities'] as List).contains('session-authority-v1') ||
        port == null ||
        port < 1 ||
        port > 65535) {
      close(SshGatewayFailure.invalidEndpoint);
      return;
    }
    _origin = Uri(scheme: 'http', host: match!.group(1), port: port);
    _hello.complete(_origin);
  }

  Future<String> _mint(String purpose, String? profile) async {
    _requireOpen();
    if (!_purposes.contains(purpose)) {
      throw const SshGatewayException(SshGatewayFailure.unsupportedFeature);
    }
    final id = ++_nextId;
    final answer = Completer<String>();
    _pending[id] = answer;
    // Install the waiter before writing. A channel closing between these two
    // operations also settles the answer via close().
    final waiting = answer.future.timeout(
      _commandBudget,
      onTimeout: () {
        close();
        throw const SshGatewayException(SshGatewayFailure.transport);
      },
    );
    try {
      _command.write(
        utf8.encode(
          '${jsonEncode({'id': id, 'purpose': purpose, 'profile': ?profile})}\n',
        ),
      );
    } catch (_) {
      close();
    }
    return waiting;
  }

  void _requireOpen() {
    if (_closed) throw const SshGatewayException(SshGatewayFailure.transport);
  }

  Future<_GatewaySocket> _forward() async {
    _requireOpen();
    final origin = _origin!;
    try {
      final socket = await _peer
          .forward(origin.host, origin.port)
          .timeout(_commandBudget);
      if (_closed) {
        socket.destroy();
        _requireOpen();
      }
      return _GatewaySocket(socket, origin);
    } catch (_) {
      close();
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
  }

  void close([SshGatewayFailure failure = SshGatewayFailure.transport]) {
    if (_closed) return;
    _closed = true;
    final error = SshGatewayException(failure);
    if (!_hello.isCompleted) _hello.completeError(error);
    for (final result in _pending.values) {
      result.completeError(error);
    }
    _pending.clear();
    unawaited(_stdout.cancel());
    _command.close();
    _peer.close();
  }

  /// The only WebSocket route this version admits. No cookie, Origin,
  /// redirect, compression negotiation or credential in a query parameter.
  Future<WebSocket> webSocket() async {
    final socket = await _forward();
    final client = _httpOn(socket);
    try {
      final uri = _origin!.replace(path: '/api/ws');
      final request = await _openUrl(client, 'GET', uri);
      final random = Random.secure();
      final key = base64Encode(
        List<int>.generate(16, (_) => random.nextInt(256)),
      );
      const guid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
      final accept = base64Encode(
        sha1.convert(ascii.encode('$key$guid')).bytes,
      );
      // hermes_cli/gateway_client.py:39–45; gateway/run_api.py:512–544, 573–590.
      final ticket = await _mint(_interactive, null);
      _requireOpen();
      request.headers
        ..set('Connection', 'Upgrade')
        ..set('Upgrade', 'websocket')
        ..set('Sec-WebSocket-Version', '13')
        ..set('Sec-WebSocket-Key', key)
        ..set(
          'Sec-WebSocket-Protocol',
          '$protocol, $_ticketProtocolPrefix$ticket',
        );
      final response = await request.close().timeout(_commandBudget);
      if (response.statusCode != HttpStatus.switchingProtocols ||
          !_hasHeaderToken(response.headers, 'connection', 'upgrade') ||
          !_hasHeaderToken(response.headers, 'upgrade', 'websocket') ||
          response.headers.value('sec-websocket-accept') != accept ||
          response.headers.value('sec-websocket-protocol') != protocol ||
          response.headers.value('sec-websocket-extensions') != null) {
        throw const SshGatewayException(SshGatewayFailure.gatewayUnavailable);
      }
      _requireOpen();
      final upgraded = await response.detachSocket().timeout(_commandBudget);
      _requireOpen();
      return WebSocket.fromUpgradedSocket(
        upgraded,
        serverSide: false,
        protocol: protocol,
        compression: CompressionOptions.compressionOff,
      )..pingInterval = const Duration(seconds: 20);
    } catch (error) {
      socket.destroy();
      if (error is SshGatewayException) rethrow;
      throw const SshGatewayException(SshGatewayFailure.transport);
    } finally {
      client.close(force: true); // A detached socket belongs to the WebSocket.
    }
  }

  static bool _hasHeaderToken(HttpHeaders headers, String name, String token) =>
      (headers[name] ?? const <String>[])
          .expand((value) => value.split(','))
          .any((value) => value.trim().toLowerCase() == token);

  HttpClient _httpOn(_GatewaySocket socket) {
    final origin = _origin!;
    var claimed = false;
    return _DirectHttpOverrides().createHttpClient(null)
      ..findProxy = null
      ..connectionFactory = (uri, proxyHost, proxyPort) async {
        if (claimed || proxyHost != null || uri.origin != origin.origin) {
          throw const SshGatewayException(SshGatewayFailure.transport);
        }
        claimed = true;
        return ConnectionTask.fromSocket(
          Future<Socket>.value(socket),
          socket.destroy,
        );
      };
  }

  static Future<HttpClientRequest> _openUrl(
    HttpClient client,
    String method,
    Uri uri,
  ) {
    // dart:io snapshots this flag synchronously in openUrl. Do not let the
    // network profiler retain the ticket header/subprotocol or response.
    final logging = HttpClient.enableTimelineLogging;
    if (logging) HttpClient.enableTimelineLogging = false;
    try {
      return client
          .openUrl(method, uri)
          .then((request) {
            // The SSH channel may close while a ticket is being minted.
            unawaited(request.done.then<void>((_) {}, onError: (Object _) {}));
            return request
              ..followRedirects = false
              ..maxRedirects = 0;
          })
          .timeout(_commandBudget);
    } finally {
      if (logging) HttpClient.enableTimelineLogging = true;
    }
  }
}

/// Bypass ambient HTTP factories. This client must use its SSH connection
/// factory even when another part of the app installs an HTTP override.
class _DirectHttpOverrides extends HttpOverrides {}

/// HTTP adapter for the shared Dashboard client. The application cannot give
/// it a dial address, supply credentials, upgrade a socket, or use a proxy.
class SshGatewayHttpClient extends http.BaseClient {
  SshGatewayHttpClient(this._connect, {this.authorizeWrite});

  final Future<SshGatewayTransport> Function() _connect;
  final void Function()? authorizeWrite;
  final _requests = <_GatewayHttpRequest>{};
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed) throw const SshGatewayException(SshGatewayFailure.transport);
    final uri = request.url;
    final segments = uri.pathSegments;
    if (uri.scheme != 'http' ||
        uri.authority != SshGatewayTransport.requestOrigin.authority ||
        uri.hasFragment ||
        segments.length < 2 ||
        segments.first != 'api' ||
        !_methods.contains(request.method) ||
        _unavailableSurfaces.contains(segments[1]) ||
        segments.any(
          (part) => part.contains('/') || part.contains('\\') || part == '..',
        )) {
      throw const SshGatewayException(SshGatewayFailure.unsupportedFeature);
    }

    final scope = _ticketScope(request, segments);
    final body = request.finalize(); // Multipart establishes Content-Type here.
    final exchange = _GatewayHttpRequest();
    _requests.add(exchange);
    if (request is http.Abortable) {
      final abort = request.abortTrigger;
      if (abort != null) unawaited(abort.then((_) => exchange.abort()));
    }

    void finish() {
      _requests.remove(exchange);
      exchange.close();
    }

    Object? writeRejection;
    try {
      final transport = await exchange.wait(_connect());
      final socket = await exchange.wait(
        transport._forward().then((socket) {
          if (exchange.closed) socket.destroy();
          return socket;
        }),
      );
      final client = exchange.client = transport._httpOn(socket);
      exchange.socket = socket;
      final target = transport._origin!.replace(
        path: uri.path,
        query: uri.hasQuery ? uri.query : null,
      );
      final wire = await exchange.wait(
        SshGatewayTransport._openUrl(client, request.method, target),
      );
      wire
        ..persistentConnection = false
        ..contentLength = request.contentLength ?? -1;
      for (final entry in request.headers.entries) {
        if (_forwardedHeaders.contains(entry.key.toLowerCase())) {
          wire.headers.set(entry.key, entry.value);
        }
      }
      final ticket = await exchange.wait(
        transport._mint(scope.purpose, scope.profile),
      );
      transport._requireOpen();
      if (request.method != 'GET' && request.method != 'HEAD') {
        try {
          authorizeWrite?.call();
        } catch (error) {
          writeRejection = error;
          rethrow;
        }
      }
      wire.headers.set(SshGatewayTransport._ticketHeader, ticket);
      final response =
          await exchange.wait(body.pipe(wire)) as HttpClientResponse;
      return _response(response, exchange, finish, ticket);
    } catch (error) {
      finish();
      if (error is SshGatewayException ||
          error is http.RequestAbortedException ||
          identical(writeRejection, error)) {
        rethrow;
      }
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
  }

  static const _methods = {'GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE'};

  static const _forwardedHeaders = {
    'accept',
    'content-type',
    'if-match',
    'if-none-match',
    'range',
  };
  static const _unavailableSurfaces = {
    'audio',
    'plugins',
    'peer',
    'display',
    'console',
    'pty',
    'host-terminal',
    'webapp',
    'webhooks',
    'mobile-bridge',
    'pairing',
    'ws',
  };

  static http.StreamedResponse _response(
    HttpClientResponse response,
    _GatewayHttpRequest exchange,
    void Function() finish,
    String ticket,
  ) {
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      // Credentials and redirects never leave the adapter as metadata.
      if (name == 'set-cookie' ||
          name == 'location' ||
          name == SshGatewayTransport._ticketHeader.toLowerCase()) {
        return;
      }
      final value = values.join(', ');
      if (!value.contains(ticket)) headers[name] = value;
    });
    late final StreamController<List<int>> body;
    StreamSubscription<List<int>>? subscription;
    body = StreamController<List<int>>(
      onListen: () {
        if (exchange.aborted) {
          body.addError(http.RequestAbortedException());
          unawaited(body.close());
          finish();
          return;
        }
        subscription = response.listen(
          body.add,
          onError: (Object _) {
            body.addError(
              exchange.aborted
                  ? http.RequestAbortedException()
                  : const SshGatewayException(SshGatewayFailure.transport),
            );
            unawaited(body.close());
            finish();
          },
          onDone: () {
            unawaited(body.close());
            finish();
          },
          cancelOnError: true,
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () async {
        finish();
        await subscription?.cancel();
      },
    );
    return http.StreamedResponse(
      body.stream,
      response.statusCode,
      contentLength: response.contentLength < 0 ? null : response.contentLength,
      headers: headers,
      isRedirect: response.isRedirect,
    );
  }

  // Desktop local-gateway.ts:425–445, 490–525 and the server's
  // dashboard_auth/native_http.py:62–121, 164–177. The explicit route
  // selector takes precedence; the server checks every selector independently.
  static ({String purpose, String? profile}) _ticketScope(
    http.BaseRequest request,
    List<String> segments,
  ) {
    final query = request.url.queryParametersAll;
    final path = segments.skip(2).where((part) => part.isNotEmpty).join('/');
    final verb = request.method;
    if (segments[1] == 'profiles') {
      if (path.isEmpty && verb == 'POST') {
        return (purpose: SshGatewayTransport._create, profile: null);
      }
      final collection = _profileCollections[path]?.contains(verb) ?? false;
      if (path.isNotEmpty && !collection) {
        final name = path.split('/').first;
        final registry =
            !path.contains('/') && (verb == 'PATCH' || verb == 'DELETE');
        return (
          purpose: registry
              ? SshGatewayTransport._registry
              : SshGatewayTransport._nativeHttp,
          profile: name,
        );
      }
    }
    final selector = segments[1] == 'profiles' && path == 'sessions/sidebar'
        ? 'recents_profile'
        : 'profile';
    var profile = query[selector]?.first.trim();
    if ((profile == null || profile.isEmpty) &&
        request is http.Request &&
        request.bodyBytes.isNotEmpty) {
      final contentType = request.headers['content-type']
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (contentType == null ||
          contentType == 'application/json' ||
          (contentType.startsWith('application/') &&
              contentType.endsWith('+json'))) {
        final value = SshGatewayTransport._object(
          utf8.decode(request.bodyBytes, allowMalformed: true),
        );
        final bodyProfile = value?['profile'];
        if (bodyProfile is String) profile = bodyProfile.trim();
      }
    }
    // Aggregate 'all' is a route selector, not a ticket profile. Leave the
    // request intact; the server may refuse it with profile_scope_mismatch.
    final apiPath = request.url.path;
    final explicitOwner =
        apiPath.startsWith('/api/profiles/') ||
        apiPath.startsWith('/api/cron/jobs') ||
        apiPath.startsWith('/api/sessions') ||
        apiPath.startsWith('/api/fs/download') ||
        apiPath.startsWith('/api/fs/read-data-url');
    final aggregate =
        apiPath.startsWith('/api/profiles/') ||
        apiPath.startsWith('/api/cron/jobs');
    if (profile == null ||
        profile.isEmpty ||
        (!explicitOwner && profile.toLowerCase() == 'current') ||
        (aggregate && profile == 'all')) {
      profile = null;
    }
    return (purpose: SshGatewayTransport._nativeHttp, profile: profile);
  }

  static const _profileCollections = {
    'active': {'GET', 'POST'},
    'import': {'POST'},
    'projects/tree': {'GET'},
    'sessions': {'GET'},
    'sessions/pull-requests': {'POST'},
    'sessions/sidebar': {'GET'},
  };

  @override
  void close() {
    _closed = true;
    for (final exchange in _requests.toList()) {
      exchange.abort();
    }
    _requests.clear();
  }
}

class _GatewayHttpRequest {
  HttpClient? client;
  _GatewaySocket? socket;
  final _aborted = Completer<void>();
  bool closed = false;
  bool get aborted => _aborted.isCompleted;

  Future<T> wait<T>(Future<T> future) => Future.any([
    future,
    _aborted.future.then<T>((_) => throw http.RequestAbortedException()),
  ]);

  void abort() {
    if (closed) return;
    _aborted.complete();
    close();
  }

  void close() {
    if (closed) return;
    closed = true;
    client?.close(force: true);
    socket?.destroy();
  }
}

/// A Socket-shaped view of an SSH direct-tcpip byte stream for dart:io's
/// HTTP parser and WebSocket codec. No method dials or binds a TCP socket.
class _GatewaySocket extends StreamView<Uint8List> implements Socket {
  _GatewaySocket(this._channel, Uri origin)
    : remotePort = origin.port,
      remoteAddress = InternetAddress(origin.host),
      _sink = IOSink(_ChannelConsumer(_channel.sink)),
      super(_channel.stream);

  final SSHSocket _channel;
  final IOSink _sink;

  @override
  final InternetAddress remoteAddress;
  @override
  final int remotePort;
  @override
  InternetAddress get address => remoteAddress;
  @override
  int get port => 0;

  @override
  Encoding get encoding => _sink.encoding;
  @override
  set encoding(Encoding value) => _sink.encoding = value;
  @override
  void add(List<int> data) => _sink.add(data);
  @override
  Future<void> addStream(Stream<List<int>> stream) async =>
      _sink.addStream(stream);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _sink.addError(error, stackTrace);
  @override
  void write(Object? object) => _sink.write(object);
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _sink.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _sink.writeCharCode(charCode);
  @override
  void writeln([Object? object = '']) => _sink.writeln(object);
  @override
  Future<void> flush() async => _sink.flush();
  @override
  Future<void> close() async => _sink.close();
  @override
  Future<void> get done => _channel.done;
  @override
  void destroy() => _channel.destroy();
  @override
  bool setOption(SocketOption option, bool enabled) => false;
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      throw UnsupportedError('SSH channel socket option');
  @override
  void setRawOption(RawSocketOption option) =>
      throw UnsupportedError('SSH channel socket option');
}

class _ChannelConsumer implements StreamConsumer<List<int>> {
  _ChannelConsumer(this._sink);

  final StreamSink<List<int>> _sink;

  @override
  Future<void> addStream(Stream<List<int>> stream) async =>
      _sink.addStream(stream);
  @override
  Future<void> close() async => _sink.close();
}
