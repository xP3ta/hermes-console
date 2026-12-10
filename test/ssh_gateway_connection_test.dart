// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/onboarding/manual_connect_page.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/ssh_gateway_connector.dart';
import 'package:hermes_android/core/services/ssh_gateway_transport.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_tunnel_connector.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/onboarding_fakes.dart';
import 'support/ssh_gateway_fake.dart';

const _config = SshConfig(
  host: 'gateway.example',
  port: 2222,
  username: 'hermes',
  method: SshAuthMethod.password,
);
const _credentials = SshCredentials(password: 'fixture-password');

class _SshFixture extends SshManager {
  _SshFixture(ConnectionManager connections, this.makePeer)
    : super(SecureStorage(), connections);

  final FakeSshGatewayPeer Function() makePeer;
  final peers = <FakeSshGatewayPeer>[];
  String fingerprint = 'SHA256:fixture-key';

  @override
  Future<SSHClient> connectWith(
    SshConfig cfg,
    SshCredentials credentials, {
    required List<String> hostKeyScopes,
    required Future<bool> Function(SshHostKeyPrompt) onHostKey,
    List<String> replaceScopes = const [],
  }) async {
    expect(cfg.target, _config.target);
    expect(credentials.password, _credentials.password);
    final peer = makePeer();
    peers.add(peer);
    final authenticated = () async {
      if (!await verifyHostKey(
        hostKeyScopes,
        'ssh-ed25519',
        utf8.encode(fingerprint),
        onHostKey,
      )) {
        throw const SshConfigException(SshFailure.hostKeyRejected);
      }
    }();
    return _Client(peer, authenticated);
  }
}

class _Client implements SSHClient {
  _Client(this.peer, this.authenticated);
  final FakeSshGatewayPeer peer;

  @override
  final Future<void> authenticated;
  @override
  Future<void> get done => peer.done;
  @override
  void close() => peer.close();
  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) {
    expect(pty, isNull);
    return peer.execute(command);
  }

  @override
  Future<SSHForwardChannel> forwardLocal(
    String remoteHost,
    int remotePort, {
    String localHost = 'localhost',
    int localPort = 0,
  }) async => _Forward(await peer.forward(remoteHost, remotePort));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Forward implements SSHForwardChannel {
  _Forward(this.socket);
  final SSHSocket socket;
  @override
  Stream<Uint8List> get stream => socket.stream;
  @override
  StreamSink<List<int>> get sink => socket.sink;
  @override
  Future<void> get done => socket.done;
  @override
  Future<void> close() => socket.close();
  @override
  void destroy() => socket.destroy();
}

class _OldHost extends SshGatewayConnector {
  _OldHost(ConnectionManager manager)
    : super(SshManager(SecureStorage(), manager), manager);
  int adds = 0;

  @override
  Future<List<SshGatewaySavedLogin>> savedLogins() async => const [];

  @override
  Future<SavedConnection> add({
    required String name,
    required bool remember,
    required SshGatewayHostKeyDecision onHostKey,
    required bool Function() stillCurrent,
    SshConfig? config,
    SshCredentials? credentials,
    String? savedLoginId,
  }) async {
    adds++;
    throw const SshGatewayException(SshGatewayFailure.unsupported);
  }
}

class _LegacyTunnel implements SshTunnelOpener {
  int opens = 0;
  @override
  Future<int> open(
    SshTunnelRequest request,
    SshGatewayHostKeyDecision onHostKey,
  ) async {
    opens++;
    return 51234;
  }

  @override
  Future<void> persist(String id, {required bool remember}) async {}

  @override
  Future<void> discard(String id) async {}

  @override
  VoidCallback hold(String id) => () {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'saved SSH login pins the key, uses app clients, and redials on resume',
    () async {
      final firstWire = <FakeGatewayRequest>[];
      final nextWire = <FakeGatewayRequest>[];
      final first = await fakeGatewayServer(firstWire);
      final next = await fakeGatewayServer(nextWire);
      addTearDown(() async {
        await first.close(force: true);
        await next.close(force: true);
      });
      var remapped = false;
      final manager = await onboardingManager();
      final ssh = _SshFixture(
        manager,
        () => FakeSshGatewayPeer(remapped ? next : first),
      );
      final connector = SshGatewayConnector(ssh, manager)..start();
      SshGatewayConnector.current = connector;
      connector.didChangeAppLifecycleState(AppLifecycleState.resumed);
      addTearDown(() {
        connector.stop();
        SshGatewayConnector.current = null;
      });

      final legacy = SavedConnection(
        id: 'legacy',
        label: 'Existing Dashboard',
        host: _config.host,
        port: 9119,
        apiKey: '',
        useHttps: true,
      );
      await manager.upsertConnection(legacy);
      await ssh.saveConfig(
        legacy.id,
        host: _config.host,
        port: _config.port,
        username: _config.username,
        method: _config.method,
        password: _credentials.password,
      );
      await ssh.saveFingerprint(legacy.id, ssh.fingerprint);
      expect((await connector.savedLogins()).single.id, legacy.id);

      final conn = await connector.add(
        name: 'Gateway',
        remember: false,
        savedLoginId: legacy.id,
        onHostKey: (_) async =>
            throw StateError('Existing key was already verified'),
        stillCurrent: () => true,
      );
      expect(manager.resolveActiveConnectionId(), conn.id);
      final saved = manager.getConnections().firstWhere((c) => c.id == conn.id);
      expect(saved.sshGateway, isTrue);
      expect(saved.baseUrl, 'ssh://gateway.example:2222');
      expect(saved.effectiveAgentsUrl, isNull);
      expect(saved.apiKey, isEmpty);
      expect(saved.toMap()['dashboard_url'], isNull);
      expect(
        manager.getConnections().firstWhere((c) => c.id == legacy.id).toMap(),
        legacy.toMap(),
      );
      expect(await ssh.knownFingerprint(saved.id), ssh.fingerprint);
      expect((await ssh.loadCredentials(saved.id)).password, isNull);

      final rest = ApiClient.forConnection(saved);
      final gateway = TuiGatewayClient(
        saved,
        channelFactory: (_, _) =>
            throw StateError('Legacy WebSocket transport was called'),
      );
      addTearDown(rest.close);
      addTearDown(gateway.close);
      await gateway.connect();
      expect(gateway.isConnected, isTrue);
      expect(await rest.getSessions(profile: 'default', maxPages: 1), isEmpty);
      expect(firstWire.last.uri.queryParameters['profile'], 'default');
      expect(ssh.peers, hasLength(1));
      expect(
        ssh.peers.single.minted.toSet().length,
        ssh.peers.single.minted.length,
      );

      connector.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await ssh.peers.single.done;
      final dashboard = DashboardClient.lazy(saved);
      addTearDown(dashboard.close);
      await expectLater(
        dashboard.getProfiles(),
        throwsA(
          isA<SshGatewayException>().having(
            (error) => error.failure,
            'reason',
            SshGatewayFailure.paused,
          ),
        ),
      );
      expect(ssh.peers, hasLength(1));

      remapped = true;
      connector.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(await dashboard.getProfiles(), isEmpty);
      expect(nextWire.single.uri.path, '/api/profiles');
      expect(ssh.peers.last.channels, [('127.0.0.1', next.port)]);

      connector.didChangeAppLifecycleState(AppLifecycleState.paused);
      ssh.fingerprint = 'SHA256:changed-host-key';
      connector.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await expectLater(
        SshGatewayConnector.transportFor(saved),
        throwsA(
          isA<SshConfigException>().having(
            (error) => error.failure,
            'reason',
            SshFailure.hostKeyRejected,
          ),
        ),
      );
      expect(ssh.peers.last.commands, isEmpty);
      expect(await ssh.knownFingerprint(saved.id), 'SHA256:fixture-key');
      expect(await ssh.knownFingerprint(legacy.id), 'SHA256:fixture-key');
    },
  );

  test('direct metadata cannot derive a Console Agents endpoint', () {
    final connection = SavedConnection(
      id: 'gateway',
      label: 'Gateway',
      host: '198.51.100.3',
      port: 2222,
      apiKey: '',
      sshGateway: true,
      agentsUrl: 'https://agents.example',
    );
    final restored = SavedConnection.fromMap(connection.toMap()).copyWith();
    expect(restored.sshGateway, isTrue);
    expect(restored.effectiveAgentsUrl, isNull);
    expect(restored.dashboardUri, isNull);
    expect(restored.effectiveDashboardUrl, 'ssh://198.51.100.3:2222');
    final legacy = SavedConnection.fromMap(
      {...connection.toMap()}..remove('ssh_gateway'),
    );
    expect(legacy.sshGateway, isFalse);
    expect(legacy.effectiveAgentsUrl, 'https://agents.example');
  });

  testWidgets(
    'old Hermes leaves Dashboard tunnel selectable with the same login',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1150);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final manager = await onboardingManager();
      final old = _OldHost(manager);
      SshGatewayConnector.current = old;
      addTearDown(() => SshGatewayConnector.current = null);
      final tunnel = _LegacyTunnel();
      final draft = ConnectDraft()
        ..orient(ConnectWay.ssh)
        ..sshHost.text = _config.host
        ..sshUser.text = _config.username
        ..sshPort.text = '${_config.port}'
        ..sshSecret.text = _credentials.password!
        ..user.text = 'dashboard-user'
        ..pass.text = 'dashboard-password';
      addTearDown(draft.dispose);
      ConnectRequest? legacyRequest;

      await tester.pumpWidget(
        onboardingHost(
          ManualConnectPage(
            draft: draft,
            way: ConnectWay.ssh,
            tunnels: tunnel,
            onGatewayConnected: (_) => fail('The unsupported probe was saved'),
            onHelp: () {},
            onScan: () {},
            connect: (request) async {
              legacyRequest = request;
              return null;
            },
          ),
          language: 'en',
        ),
      );
      await tester.pumpAndSettle();
      await tapOnboarding(tester, 'cnx-ssh-gateway');
      final s = Strings.of(tester.element(find.byType(ManualConnectPage)));
      expect(find.text(s.sshGatewayForeground), findsOneWidget);
      expect(find.byKey(const ValueKey('cnx-dash-port')), findsNothing);
      await tapOnboarding(tester, 'manual-connect');
      expect(old.adds, 1);
      expect(tunnel.opens, 0);
      expect(find.text(s.sshGatewayUnsupported), findsOneWidget);

      await tapOnboarding(tester, 'cnx-ssh-dashboard');
      expect(find.byKey(const ValueKey('cnx-dash-port')), findsOneWidget);
      expect(draft.sshSecret.text, _credentials.password);
      await tapOnboarding(tester, 'manual-connect');
      expect(tunnel.opens, 1);
      expect(legacyRequest?.url, 'http://127.0.0.1:51234');
    },
  );
}
