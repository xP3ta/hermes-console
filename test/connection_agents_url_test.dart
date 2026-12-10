// F4a of the 1.5.0 plan: the Console Agents base URL of a saved connection.
// Default (decision D6): the Dashboard's host, port 9131, plain http (the
// service has no TLS of its own); an explicit URL wins. Connections saved
// before 1.5.0 have no `agents_url` and keep deriving it.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agents_bearer.dart';
import 'package:hermes_android/core/models/connection.dart';

SavedConnection _conn({
  String host = '100.93.10.20',
  int port = 8642,
  bool useHttps = false,
  String? dashboardUrl,
  String? agentsUrl,
}) => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: host,
  port: port,
  apiKey: '',
  useHttps: useHttps,
  dashboardUrl: dashboardUrl,
  agentsUrl: agentsUrl,
);

void main() {
  test('derived: the gateway host on 9131 over http', () {
    expect(_conn().effectiveAgentsUrl, 'http://100.93.10.20:9131');
    expect(SavedConnection.defaultAgentsPort, 9131);
  });

  test('derived: an explicit http Dashboard host wins', () {
    final conn = _conn(
      host: 'gateway.example.org',
      useHttps: true,
      dashboardUrl: 'http://hermes-box.tail1234.ts.net:9119',
    );
    expect(conn.effectiveAgentsUrl, 'http://hermes-box.tail1234.ts.net:9131');
  });

  // Review 1, finding 1: the Hermes Bearer rides to Console Agents, and it
  // only ever travelled under TLS to such a Dashboard.
  test('derived: an https Dashboard never gives a cleartext http URL', () {
    for (final dashboard in const [
      'https://hermes-box.tail1234.ts.net:9119',
      'https://192.168.1.10:9119',
      'https://hermes.local',
      'https://servidor:8443',
      'https://hermes.example.org',
    ]) {
      final conn = _conn(host: '192.168.1.10', dashboardUrl: dashboard);
      expect(conn.effectiveAgentsUrl, isNull, reason: dashboard);
    }
    // No Dashboard URL, an https gateway: the Dashboard is https too.
    expect(
      _conn(host: '192.168.1.10', port: 443, useHttps: true).effectiveAgentsUrl,
      isNull,
    );
    // An explicit URL is still the person's choice.
    final explicit = _conn(
      dashboardUrl: 'https://192.168.1.10:9119',
      agentsUrl: 'https://agents.example.org',
    );
    expect(explicit.effectiveAgentsUrl, 'https://agents.example.org');
  });

  // Review 2, finding A: never derived towards the phone's loopback, where
  // any app may listen and which counts as an encrypted path for the Bearer.
  test('derived: never towards loopback; a typed loopback URL stays', () {
    for (final conn in [
      _conn(host: '127.0.0.1'),
      // The SSH tunnel stores its local port as the Dashboard.
      _conn(host: '127.0.0.1', dashboardUrl: 'http://127.0.0.1:43127'),
      _conn(host: '127.0.0.9', dashboardUrl: 'http://127.0.0.9:9119'),
      _conn(host: 'localhost'),
      _conn(host: 'gateway.example.org', dashboardUrl: 'http://LOCALHOST:9119'),
      _conn(host: '::1', dashboardUrl: 'http://[::1]:9119'),
      SavedConnection(
        id: 'c1',
        label: 'Termux',
        host: '127.0.0.1',
        port: 8642,
        apiKey: '',
        onDeviceLoopback: true,
      ),
    ]) {
      expect(
        conn.effectiveAgentsUrl,
        isNull,
        reason: conn.dashboardUrl ?? conn.host,
      );
    }
    expect(
      _conn(
        host: '127.0.0.1',
        dashboardUrl: 'http://127.0.0.1:43127',
        agentsUrl: 'http://127.0.0.1:9131',
      ).effectiveAgentsUrl,
      'http://127.0.0.1:9131',
    );
    // Not loopback by the Bearer's rule, so not blocked here, and refused
    // anyway by the transport check before any Bearer: still derived.
    expect(
      _conn(host: '192.168.1.10').effectiveAgentsUrl,
      'http://192.168.1.10:9131',
    );
  });

  test('explicit: kept as typed, scheme added, trailing slash dropped', () {
    expect(
      _conn(agentsUrl: 'https://agents.example.org/').effectiveAgentsUrl,
      'https://agents.example.org',
    );
    expect(
      _conn(agentsUrl: '100.93.10.20:9200').effectiveAgentsUrl,
      'http://100.93.10.20:9200',
    );
    expect(_conn(agentsUrl: 'http://').effectiveAgentsUrl, isNull);
  });

  test('serialized and read back; older rows have no agents_url', () {
    final saved = _conn(agentsUrl: 'http://100.93.10.20:9200');
    final map = saved.toMap();
    expect(map['agents_url'], 'http://100.93.10.20:9200');
    expect(SavedConnection.fromMap(map).agentsUrl, 'http://100.93.10.20:9200');

    final legacy = Map<String, dynamic>.of(_conn().toMap())
      ..remove('agents_url');
    final migrated = SavedConnection.fromMap(legacy);
    expect(migrated.agentsUrl, isNull);
    expect(migrated.effectiveAgentsUrl, 'http://100.93.10.20:9131');

    final blank = Map<String, dynamic>.of(legacy)..['agents_url'] = '  ';
    expect(SavedConnection.fromMap(blank).agentsUrl, isNull);
  });

  test('copyWith keeps, replaces and clears it', () {
    final conn = _conn(agentsUrl: 'http://a:9131');
    expect(conn.copyWith(label: 'x').agentsUrl, 'http://a:9131');
    expect(conn.copyWith(agentsUrl: 'http://b:9131').agentsUrl, 'http://b:9131');
    expect(conn.copyWith(clearAgentsUrl: true).agentsUrl, isNull);
  });

  test('the bearer provider is an injectable function type', () async {
    var refreshed = 0;
    Future<String?> provider({bool forceRefresh = false}) async {
      if (forceRefresh) refreshed++;
      return null;
    }

    final AgentsBearerProvider bearer = provider;
    expect(await bearer(forceRefresh: true), isNull);
    expect(refreshed, 1);
  });
}
