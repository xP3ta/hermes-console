// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileCopyrightText: Copyright (c) 2026 XPeta Lab

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'connection_manager.dart';
import 'ssh_gateway_transport.dart';
import 'ssh_manager.dart';

typedef SshGatewayHostKeyDecision = Future<bool> Function(SshHostKeyPrompt);

/// A reusable login can be selected by label. Its secret is read into the
/// connector only at connect time, and never displayed in the form.
class SshGatewaySavedLogin {
  const SshGatewaySavedLogin(this.id, this.label, this.target);

  final String id;
  final String label;
  final String target;
}

/// Owns all gateway SSH transports in the UI isolate. An inactive window can
/// still be visible (e.g. a system dialog); hidden/paused/detached close all
/// ticket commands and direct-tcpip channels immediately.
class SshGatewayConnector with WidgetsBindingObserver {
  SshGatewayConnector(this._manager, this._connections);

  static SshGatewayConnector? current;

  final SshManager _manager;
  final ConnectionManager _connections;
  final _flights = <String, _GatewayFlight>{};
  final _editing = <String>{};
  final _sessionCredentials = <String, SshCredentials>{};
  bool _foreground = true;

  Future<List<SshGatewaySavedLogin>> savedLogins() async {
    final logins = <SshGatewaySavedLogin>[];
    for (final connection in _connections.getConnections()) {
      final config = await _manager.loadConfig(connection.id);
      if (config == null) continue;
      final credentials = await _credentials(connection.id);
      if (_usable(config, credentials)) {
        logins.add(
          SshGatewaySavedLogin(connection.id, connection.label, config.target),
        );
      }
    }
    return logins;
  }

  Future<SshCredentials> _credentials(String id) async =>
      _sessionCredentials[id] ?? await _manager.loadCredentials(id);

  static bool _usable(SshConfig config, SshCredentials credentials) {
    if (config.method == SshAuthMethod.password) {
      return credentials.password?.isNotEmpty == true;
    }
    final key = credentials.privateKeyPem;
    return key != null &&
        key.isNotEmpty &&
        (!SshManager.isEncryptedKey(key) ||
            credentials.passphrase?.isNotEmpty == true);
  }

  Future<SavedConnection> add({
    required String name,
    required bool remember,
    required SshGatewayHostKeyDecision onHostKey,
    required bool Function() stillCurrent,
    SshConfig? config,
    SshCredentials? credentials,
    String? savedLoginId,
  }) async {
    final cfg = savedLoginId == null
        ? config
        : await _manager.loadConfig(savedLoginId);
    final creds = savedLoginId == null
        ? credentials
        : await _credentials(savedLoginId);
    if (cfg == null || creds == null || !_usable(cfg, creds)) {
      throw const SshConfigException(SshFailure.notConfigured);
    }
    final connection = SavedConnection(
      id: const Uuid().v4(),
      label: name.isEmpty ? cfg.host : name,
      host: cfg.host,
      port: cfg.port,
      apiKey: '',
      kind: suggestInstanceKind(cfg.host),
      gatewayAuthMode: AuthMode.none,
      dashboardAuthMode: AuthMode.none,
      sshGateway: true,
    );

    _requireForeground();
    void requireCurrent() {
      _requireForeground();
      if (!stillCurrent()) {
        throw const SshGatewayException(SshGatewayFailure.transport);
      }
    }

    requireCurrent();
    final id = connection.id;
    var saved = false;
    try {
      final flight = _begin(
        id,
        (flight) => _dial(
          flight,
          id,
          cfg,
          creds,
          onHostKey,
          useExistingPin: true,
          savedLoginId: savedLoginId,
        ),
      );
      await _verify(await flight.future);
      flight.requireOpen();
      requireCurrent();
      final key = cfg.method == SshAuthMethod.key;
      await _manager.saveConfig(
        id,
        host: cfg.host,
        port: cfg.port,
        username: cfg.username,
        method: cfg.method,
        privateKeyPem: key ? creds.privateKeyPem : null,
        password: !key && remember ? creds.password : null,
        passphrase: key && remember ? creds.passphrase : null,
      );
      flight.requireOpen();
      requireCurrent();
      await _connections.upsertConnection(connection);
      saved = true;
      if (!remember) _sessionCredentials[id] = creds;
      await _connections.setActiveConnection(id);
      return connection;
    } finally {
      if (!saved) {
        forget(id);
        await _manager.clear(id);
      }
    }
  }

  /// An explicit connection test may ask to verify a new or changed key.
  /// Automatic request and socket reconnects use the stored pin only.
  Future<void> test(
    SavedConnection connection,
    SshGatewayHostKeyDecision onHostKey,
  ) async {
    _requireForeground();
    final id = connection.id;
    _flights.remove(id)?.close();
    await _verify(await _openSaved(connection, onHostKey));
  }

  static Future<void> _verify(SshGatewayTransport transport) async {
    final httpClient = SshGatewayHttpClient(() async => transport);
    try {
      final request = http.Request(
        'GET',
        SshGatewayTransport.requestOrigin.replace(path: '/api/profiles'),
      );
      final response = await httpClient
          .send(request)
          .timeout(const Duration(seconds: 12));
      await response.stream.listen(null).cancel();
      if (response.statusCode != 200) {
        throw const SshGatewayException(SshGatewayFailure.gatewayUnavailable);
      }
      final socket = await transport.webSocket();
      // The upgrade proved the same gateway admitted an interactive grant.
      // TuiGatewayClient owns gateway.ready and everything after the upgrade.
      unawaited(socket.drain<void>().catchError((Object _) {}));
      unawaited(socket.close().then<void>((_) {}, onError: (Object _) {}));
    } finally {
      httpClient.close();
    }
  }

  static Future<SshGatewayTransport> transportFor(
    SavedConnection connection,
  ) async {
    final connector = current;
    if (connector == null) {
      throw const SshGatewayException(SshGatewayFailure.paused);
    }
    return connector._openSaved(connection, (_) async => false);
  }

  Future<SshGatewayTransport> _openSaved(
    SavedConnection connection,
    SshGatewayHostKeyDecision onHostKey,
  ) {
    _requireForeground();
    final id = connection.id;
    if (_editing.contains(id)) {
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
    // Fence stale clients after deletion or a change of transport/target.
    final current = _connections
        .getConnections()
        .where((item) => item.id == id)
        .firstOrNull;
    if (current == null ||
        !current.sshGateway ||
        current.baseUrl != connection.baseUrl) {
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
    final existing = _flights[id];
    if (existing != null && existing.isOpen) return existing.future;
    return (_begin(id, (flight) async {
      final cfg = await _manager.loadConfig(id);
      final creds = await _credentials(id);
      if (cfg == null ||
          cfg.host != current.host ||
          cfg.port != current.port ||
          !_usable(cfg, creds)) {
        throw const SshConfigException(SshFailure.notConfigured);
      }
      return _dial(flight, id, cfg, creds, onHostKey);
    })..isSaved = true).future;
  }

  _GatewayFlight _begin(
    String id,
    Future<SshGatewayTransport> Function(_GatewayFlight) open,
  ) {
    final flight = _GatewayFlight();
    _flights[id] = flight;
    flight.future = open(flight).then(
      (transport) {
        flight.transport = transport;
        return transport;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_flights[id], flight)) _flights.remove(id);
        flight.close();
        Error.throwWithStackTrace(error, stack);
      },
    );
    return flight;
  }

  Future<SshGatewayTransport> _dial(
    _GatewayFlight flight,
    String id,
    SshConfig cfg,
    SshCredentials creds,
    SshGatewayHostKeyDecision onHostKey, {
    bool useExistingPin = false,
    String? savedLoginId,
  }) async {
    _requireForeground();
    flight.requireOpen();
    final client = await _manager.connectWith(
      cfg,
      creds,
      hostKeyScopes: [id],
      onHostKey: (prompt) async {
        if (!flight.isOpen || !_foreground) return false;
        if (useExistingPin && prompt.isNew) {
          // Seed the new connection from an existing pin without changing
          // the source connection or shared SSH Dashboard fingerprint.
          final fallback =
              await _manager.knownFingerprint(
                savedLoginId ?? SshManager.serverScope(cfg.host, cfg.port),
              ) ??
              (savedLoginId == null
                  ? null
                  : await _manager.knownFingerprint(
                      SshManager.serverScope(cfg.host, cfg.port),
                    ));
          if (!flight.isOpen || !_foreground) return false;
          if (fallback != null) {
            if (fallback == prompt.fingerprint) return true;
            prompt = SshHostKeyPrompt(
              type: prompt.type,
              fingerprint: prompt.fingerprint,
              isNew: false,
              changed: true,
            );
          }
        }
        return await onHostKey(prompt) && flight.isOpen && _foreground;
      },
    );
    final peer = DartSshGatewayPeer(client);
    unawaited(peer.done.catchError((Object _) {}));
    if (!flight.isOpen) {
      peer.close();
      flight.requireOpen();
    }
    flight.peer = peer;
    await client.authenticated.timeout(const Duration(seconds: 30));
    flight.requireOpen();
    return SshGatewayTransport.open(peer);
  }

  void _requireForeground() {
    if (!_foreground) throw const SshGatewayException(SshGatewayFailure.paused);
  }

  Future<void> editCredentials(String id, Future<void> Function() save) async {
    if (!_editing.add(id)) {
      throw const SshGatewayException(SshGatewayFailure.transport);
    }
    forget(id);
    try {
      await save();
    } finally {
      _editing.remove(id);
    }
  }

  /// A credential edit or deletion invalidates both the SSH link and any
  /// session-only password/passphrase used to open it.
  void forget(String id) {
    _flights.remove(id)?.close();
    _sessionCredentials.remove(id);
  }

  void start() {
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    if (state != null) didChangeAppLifecycleState(state);
    binding.addObserver(this);
    _connections.connectionsRevision.addListener(_pruneDeleted);
  }

  void _pruneDeleted() {
    final saved = _connections
        .getConnections()
        .where((c) => c.sshGateway)
        .map((c) => c.id)
        .toSet();
    // An enrollment has a flight before it has a saved connection.
    for (final id in _flights.keys.toList()) {
      if (_flights[id]!.isSaved && !saved.contains(id)) forget(id);
    }
    _sessionCredentials.removeWhere((id, _) => !saved.contains(id));
    for (final id in saved) {
      _flights[id]?.isSaved = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
    } else if (state != AppLifecycleState.inactive) {
      _foreground = false;
      _closeFlights();
    }
  }

  void _closeFlights() {
    for (final flight in _flights.values) {
      flight.close();
    }
    _flights.clear();
  }

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    _connections.connectionsRevision.removeListener(_pruneDeleted);
    _foreground = false;
    _closeFlights();
    _sessionCredentials.clear();
  }
}

class _GatewayFlight {
  late final Future<SshGatewayTransport> future;
  SshGatewayPeer? peer;
  SshGatewayTransport? transport;
  bool isSaved = false;
  bool _closed = false;

  bool get isOpen => !_closed && transport?.isClosed != true;

  void requireOpen() {
    if (!isOpen) throw const SshGatewayException(SshGatewayFailure.transport);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final saved = transport;
    if (saved == null) {
      peer?.close();
    } else {
      saved.close();
    }
  }
}
