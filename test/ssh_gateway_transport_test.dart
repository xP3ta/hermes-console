// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/ssh_gateway_transport.dart';
import 'package:http/http.dart' as http;

import 'support/ssh_gateway_fake.dart';

Uri _route(String path, [String? query]) =>
    SshGatewayTransport.requestOrigin.replace(path: '/api/$path', query: query);

Matcher _failure(SshGatewayFailure failure) => isA<SshGatewayException>()
    .having((error) => error.failure, 'failure', failure);

void main() {
  test(
    'probes PATH, uses the supported executable for serve, and never starts',
    () async {
      final server = await fakeGatewayServer([]);
      addTearDown(() => server.close(force: true));
      final ssh = FakeSshGatewayPeer(server, onlyLocalBin: true);
      final gateway = await SshGatewayTransport.open(ssh);
      addTearDown(gateway.close);
      expect(ssh.commands, [
        'hermes gateway tickets --probe --json',
        r'"$HOME/.local/bin/hermes" gateway tickets --probe --json',
        r'"$HOME/.local/bin/hermes" gateway tickets --serve --json',
      ]);
      expect(ssh.channels, isEmpty);
    },
  );

  test('distinguishes missing tickets from a stopped gateway', () async {
    final server = await fakeGatewayServer([]);
    addTearDown(() => server.close(force: true));
    final old = FakeSshGatewayPeer(server, legacy: true);
    await expectLater(
      SshGatewayTransport.open(old),
      throwsA(_failure(SshGatewayFailure.unsupported)),
    );
    expect(old.commands, hasLength(2));
    expect(old.commands.every((cmd) => cmd.endsWith('--probe --json')), isTrue);
    expect(old.channels, isEmpty);
    final stopped = FakeSshGatewayPeer(server, serveError: 'absent');
    await expectLater(
      SshGatewayTransport.open(stopped),
      throwsA(_failure(SshGatewayFailure.gatewayNotRunning)),
    );
    expect(stopped.commands, hasLength(2));
    expect(stopped.channels, isEmpty);
  });

  for (final origin in [
    'http://192.0.2.4:22441',
    'http://localhost:22441',
    'http://127.1:22441',
    'http://127.0.0.1:22441/api',
    'http://127.0.0.1:22441?secret=x',
    'http://user@127.0.0.1:22441',
    'http://127.0.0.1',
    'http://127.0.0.1:99999',
  ]) {
    test('refuses an invalid hello origin $origin before dialing', () async {
      final server = await fakeGatewayServer([]);
      addTearDown(() => server.close(force: true));
      final ssh = FakeSshGatewayPeer(server, apiOrigin: origin);
      await expectLater(
        SshGatewayTransport.open(ssh),
        throwsA(_failure(SshGatewayFailure.invalidEndpoint)),
      );
      expect(ssh.channels, isEmpty);
      expect(ssh.requests, isEmpty);
    });
  }

  test(
    'one ticket per request, with selectors from query, JSON and path',
    () async {
      final observed = <FakeGatewayRequest>[];
      final server = await fakeGatewayServer(observed);
      addTearDown(() => server.close(force: true));
      final ssh = FakeSshGatewayPeer(server, apiOrigin: 'http://[::1]:25137');
      final gateway = await SshGatewayTransport.open(ssh);
      addTearDown(gateway.close);
      final httpClient = SshGatewayHttpClient(() async => gateway);
      addTearDown(httpClient.close);

      final responses = await Future.wait([
        httpClient.get(
          _route('sessions', 'profile=alpha'),
          headers: {
            'Authorization': 'Bearer caller-secret',
            'X-Hermes-Gateway-Ticket': 'caller-ticket',
            'X-Hermes-Session-Token': 'caller-token',
            'Origin': 'http://not-the-gateway.example',
            'Cookie': 'caller=cookie',
          },
        ),
        httpClient.patch(
          _route('sessions/session%20id'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'profile': 'beta', 'title': 'A new title'}),
        ),
        httpClient.delete(_route('profiles/retired')),
        httpClient.post(
          _route('profiles'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'name': 'new-profile'}),
        ),
        httpClient.get(
          _route('profiles/sessions/sidebar', 'recents_profile=default'),
        ),
      ]);
      expect(responses.map((r) => r.statusCode), everyElement(200));
      expect(
        ssh.requests.map((r) => (r['purpose'], r['profile'])),
        unorderedEquals([
          ('native-http', 'alpha'),
          ('native-http', 'beta'),
          ('native-profile-registry', 'retired'),
          ('native-profile-create', null),
          ('native-http', 'default'),
        ]),
      );
      expect(ssh.channels, List.filled(5, ('::1', 25137)));
      expect(ssh.minted.toSet(), hasLength(5));
      expect(
        observed.map((r) => r.headers['x-hermes-gateway-ticket']?.single),
        unorderedEquals(ssh.minted),
      );
      for (final request in observed) {
        expect(request.headers['authorization'], isNull);
        expect(request.headers['origin'], isNull);
        expect(request.headers['cookie'], isNull);
        expect(request.headers['x-hermes-session-token'], isNull);
        expect(request.headers['host'], ['[::1]:25137']);
      }
      expect(
        observed.singleWhere((r) => r.method == 'PATCH').uri.path,
        '/api/sessions/session%20id',
      );
      expect(
        jsonDecode(observed.singleWhere((r) => r.method == 'PATCH').body),
        {'profile': 'beta', 'title': 'A new title'},
      );
    },
  );

  test(
    'upgrades with a host-scope ticket beside the public subprotocol',
    () async {
      final observed = <FakeGatewayRequest>[];
      final server = await fakeGatewayServer(observed);
      addTearDown(() => server.close(force: true));
      final ssh = FakeSshGatewayPeer(server);
      final gateway = await SshGatewayTransport.open(ssh);
      addTearDown(gateway.close);

      final socket = await gateway.webSocket();
      expect(socket.protocol, 'hermes-gateway-v1');
      final frame = await socket.first as String;
      expect(jsonDecode(frame)['params']['type'], 'gateway.ready');
      await socket.close();
      final wire = observed.single;
      expect(wire.uri.path, '/api/ws');
      expect(wire.uri.hasQuery, isFalse);
      expect(wire.headers['origin'], isNull);
      expect(wire.headers['authorization'], isNull);
      expect(wire.headers['x-hermes-gateway-ticket'], isNull);
      expect(wire.headers['sec-websocket-protocol'], [
        'hermes-gateway-v1, hermes-gateway-ticket.${ssh.minted.single}',
      ]);
      expect(ssh.requests.single['purpose'], 'interactive');
      expect(ssh.requests.single, isNot(contains('profile')));
    },
  );

  test('rejects a server echo of the ticket subprotocol', () async {
    final server = await fakeGatewayServer(
      [],
      protocolSelector: (offered) => offered.last,
    );
    addTearDown(() => server.close(force: true));
    final ssh = FakeSshGatewayPeer(server);
    final gateway = await SshGatewayTransport.open(ssh);
    addTearDown(gateway.close);
    await expectLater(
      gateway.webSocket(),
      throwsA(
        isA<SshGatewayException>().having(
          (error) => error.toString(),
          'safe error',
          isNot(contains('fake-')),
        ),
      ),
    );
    expect(ssh.channels, hasLength(1));
    expect(ssh.minted, hasLength(1));
  });

  test('HTTP and WebSocket redirects stop at the original request', () async {
    final observed = <FakeGatewayRequest>[];
    final server = await fakeGatewayServer(observed, redirect: true);
    addTearDown(() => server.close(force: true));
    final ssh = FakeSshGatewayPeer(server);
    final gateway = await SshGatewayTransport.open(ssh);
    addTearDown(gateway.close);
    final httpClient = SshGatewayHttpClient(() async => gateway);
    addTearDown(httpClient.close);

    final response = await httpClient.get(_route('status'));
    expect(response.statusCode, 307);
    expect(response.headers, isNot(contains('location')));
    await expectLater(
      gateway.webSocket(),
      throwsA(_failure(SshGatewayFailure.gatewayUnavailable)),
    );
    expect(observed.map((r) => r.uri.path), ['/api/status', '/api/ws']);
    expect(ssh.channels, hasLength(2));
    expect(ssh.minted.toSet(), hasLength(2));
  });

  test('out-of-scope requests and revoked writes never reach HTTP', () async {
    final observed = <FakeGatewayRequest>[];
    final server = await fakeGatewayServer(observed);
    addTearDown(() => server.close(force: true));
    final ssh = FakeSshGatewayPeer(server);
    final gateway = await SshGatewayTransport.open(ssh);
    addTearDown(gateway.close);
    final revoked = StateError('write revoked');
    final httpClient = SshGatewayHttpClient(
      () async => gateway,
      authorizeWrite: () => throw revoked,
    );
    addTearDown(httpClient.close);

    for (final target in [
      Uri.parse('http://127.0.0.1:${server.port}/api/status'),
      _route('audio/transcribe'),
      _route('plugins/console-agents'),
      _route('ws/'),
      _route('peer/status'),
    ]) {
      await expectLater(
        httpClient.get(target),
        throwsA(_failure(SshGatewayFailure.unsupportedFeature)),
      );
    }
    expect(ssh.channels, isEmpty);
    await expectLater(
      httpClient.post(_route('sessions')),
      throwsA(same(revoked)),
    );
    expect(observed, isEmpty);
  });

  test('aborted ticket wait cannot send a late request', () async {
    final observed = <FakeGatewayRequest>[];
    final server = await fakeGatewayServer(observed);
    addTearDown(() => server.close(force: true));
    final ssh = FakeSshGatewayPeer(server)..holdMint = Completer<void>();
    final gateway = await SshGatewayTransport.open(ssh);
    addTearDown(gateway.close);
    final httpClient = SshGatewayHttpClient(() async => gateway);
    addTearDown(httpClient.close);
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      _route('status'),
      abortTrigger: abort.future,
    );

    final result = expectLater(
      httpClient.send(request),
      throwsA(isA<http.RequestAbortedException>()),
    );
    await ssh.mintSeen.future;
    abort.complete();
    await result;
    ssh.holdMint!.complete();
    expect(observed, isEmpty);
  });

  test('a refusal of one request keeps the shared connection, a gateway '
      'refusal closes it', () async {
    final observed = <FakeGatewayRequest>[];
    final server = await fakeGatewayServer(observed);
    addTearDown(() => server.close(force: true));
    final ssh = FakeSshGatewayPeer(server);
    final gateway = await SshGatewayTransport.open(ssh);
    addTearDown(gateway.close);
    final httpClient = SshGatewayHttpClient(() async => gateway);
    addTearDown(httpClient.close);

    for (final code in ['invalid_request', 'unsupported_purpose']) {
      ssh.mintError = code;
      await expectLater(
        httpClient.get(_route('sessions', 'profile=Not A Name')),
        throwsA(_failure(SshGatewayFailure.unsupportedFeature)),
        reason: code,
      );
      expect(gateway.isClosed, isFalse, reason: code);
    }
    ssh.mintError = null;
    final ok = await httpClient.get(_route('status'));
    expect(ok.statusCode, 200);
    expect(ssh.minted, hasLength(1));

    ssh.mintError = 'ticket_unavailable';
    await expectLater(
      httpClient.get(_route('status')),
      throwsA(_failure(SshGatewayFailure.gatewayUnavailable)),
    );
    expect(gateway.isClosed, isTrue);
    expect(observed, hasLength(1));
  });
}
