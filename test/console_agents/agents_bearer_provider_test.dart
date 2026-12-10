// F4b (1.5.0 plan §3.4): which Bearer `DashboardClient.consoleAgentsBearer`
// gives Console Agents for each auth mode of the app.
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/mobile_oauth.dart';
import 'package:hermes_android/core/services/native_session_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MemStore implements NativeEnvelopeStore {
  final slots = <String, String>{};
  @override
  Future<String?> read(String id) async => slots[id];
  @override
  Future<void> writeDurable(String id, String raw) async => slots[id] = raw;
  @override
  Future<void> delete(String id) async => slots.remove(id);
}

class _MapRegistry implements NativeRefreshPortRegistry {
  final names = <String, SendPort>{};
  @override
  bool register(String name, SendPort port) {
    if (names.containsKey(name)) return false;
    names[name] = port;
    return true;
  }

  @override
  SendPort? lookup(String name) => names[name];
  @override
  void unregister(String name) => names.remove(name);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  DashboardClient loopback({
    required Object? statusBody,
    required List<http.BaseRequest> seen,
    String? manualToken = 'loopback-page-token',
    String? basicUser,
    String? basicPass,
  }) {
    final client = DashboardClient(
      host: 'hermes.local',
      manualToken: manualToken,
      basicUser: basicUser,
      basicPass: basicPass,
      httpClientOverride: MockClient((request) async {
        seen.add(request);
        switch (request.url.path) {
          case '/api/status':
            return http.Response(jsonEncode(statusBody), 200);
          case '/api/auth/me':
            return http.Response(
              jsonEncode({'provider': 'loopback', 'user_id': 'local'}),
              200,
            );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(client.close);
    return client;
  }

  test('a verified standalone loopback Dashboard lends its page token; the '
      'check is made once and again after a 401', () async {
    final seen = <http.BaseRequest>[];
    final client = loopback(statusBody: {'auth_required': false}, seen: seen);

    expect(await client.consoleAgentsBearer(), 'loopback-page-token');
    expect(await client.consoleAgentsBearer(), 'loopback-page-token');
    expect(seen.where((r) => r.url.path == '/api/status'), hasLength(1));

    expect(
      await client.consoleAgentsBearer(forceRefresh: true),
      'loopback-page-token',
    );
    expect(seen.where((r) => r.url.path == '/api/status'), hasLength(2));
  });

  test('a gated Dashboard page token is never lent', () async {
    final client = loopback(
      statusBody: {'auth_required': true},
      seen: <http.BaseRequest>[],
    );
    expect(await client.consoleAgentsBearer(), isNull);
  });

  test('a user name and password (cookie Webapp or Basic proxy) has no '
      'Bearer and asks nothing', () async {
    final seen = <http.BaseRequest>[];
    final client = loopback(
      statusBody: {'auth_required': false},
      seen: seen,
      manualToken: null,
      basicUser: 'ana',
      basicPass: 'secret-pass',
    );
    expect(await client.consoleAgentsBearer(), isNull);
    expect(seen, isEmpty);
  });

  test('a native sign-in lends its access token', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const base = 'https://dash.example';
    final session = MobileOAuthSession(
      connectionId: 'A',
      baseUrl: base,
      accessToken: 'synthetic-access',
      expiresAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600,
      provider: 'portal',
      userId: 'synthetic-user',
    );
    final seen = <http.BaseRequest>[];
    final client = DashboardClient.forConnection(
      SavedConnection(
        id: 'A',
        label: 'Native',
        host: 'dash.example',
        port: 443,
        apiKey: '',
        dashboardUrl: base,
        dashboardAuthMode: AuthMode.sessionToken,
      ),
      secrets: DashboardSecrets(sessionToken: session.encode()),
      httpClientOverride: MockClient((request) async {
        seen.add(request);
        return http.Response('{}', 404);
      }),
    );
    addTearDown(client.close);

    expect(await client.consoleAgentsBearer(), 'synthetic-access');
    // The envelope itself, or the page scrape, never goes out.
    expect(seen, isEmpty);
  });

  group('native sign-in, forceRefresh (review 1, finding 9)', () {
    const base = 'https://dash.example';
    late _MemStore store;
    late List<http.BaseRequest> refreshes;
    late List<http.BaseRequest> dashboard;
    late int nowSeconds;

    SavedConnection connection() => SavedConnection(
      id: 'A',
      label: 'Native',
      host: 'dash.example',
      port: 443,
      apiKey: '',
      dashboardUrl: base,
      dashboardAuthMode: AuthMode.sessionToken,
    );

    MobileOAuthSession session({
      required String access,
      required String refresh,
      int rev = 0,
    }) => MobileOAuthSession(
      connectionId: 'A',
      baseUrl: base,
      accessToken: access,
      expiresAt: nowSeconds + 600,
      provider: 'portal',
      userId: 'synthetic-user',
      refreshToken: refresh,
      rev: rev,
    );

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      store = _MemStore();
      refreshes = [];
      dashboard = [];
      NativeSessionCoordinator.replaceInstanceForTesting(
        NativeSessionCoordinator(
          store: store,
          registry: _MapRegistry(),
          portName:
              'test.agents-bearer.${DateTime.now().microsecondsSinceEpoch}',
          httpClient: () => MockClient((request) async {
            refreshes.add(request);
            if (request.url.path != '/auth/native/refresh') {
              return http.Response('{}', 404);
            }
            return http.Response(
              jsonEncode({
                'token_type': 'Bearer',
                'access_token': 'synthetic-access-${refreshes.length + 1}',
                'refresh_token': 'synthetic-refresh-${refreshes.length + 1}',
                'expires_at': nowSeconds + 900,
                'provider': 'portal',
                'user_id': 'synthetic-user',
              }),
              200,
            );
          }),
        ),
      );
      addTearDown(
        () => NativeSessionCoordinator.replaceInstanceForTesting(null),
      );
    });

    DashboardClient client(String envelope) {
      final c = DashboardClient.forConnection(
        connection(),
        secrets: DashboardSecrets(sessionToken: envelope),
        httpClientOverride: MockClient((request) async {
          dashboard.add(request);
          return http.Response('{"ok": true}', 200);
        }),
      );
      addTearDown(c.close);
      return c;
    }

    test('a refusal renews once through the coordinator and leaves the '
        "Dashboard's own state alone", () async {
      final first = session(access: 'synthetic-access-1', refresh: 'r-1');
      await store.writeDurable('A', first.encode());
      final c = client(first.encode());

      expect(await c.consoleAgentsBearer(), 'synthetic-access-1');
      expect(refreshes, isEmpty);

      expect(
        await c.consoleAgentsBearer(forceRefresh: true),
        'synthetic-access-2',
      );
      expect(refreshes, hasLength(1), reason: 'one renewal, not a loop');
      expect(refreshes.single.url.toString(), '$base/auth/native/refresh');
      // Nothing went to the Dashboard to get it.
      expect(dashboard, isEmpty);

      // The renewed token is the one now in use, without another renewal…
      expect(await c.consoleAgentsBearer(), 'synthetic-access-2');
      expect(refreshes, hasLength(1));
      // …and the Dashboard did not mark anything refused or dead: its next
      // request carries the renewed token, once, with no retry.
      await c.apiGet('status');
      expect(dashboard, hasLength(1));
      expect(
        dashboard.single.headers['Authorization'],
        'Bearer synthetic-access-2',
      );
      expect(refreshes, hasLength(1));
    });

    test(
      'a signed-out native session gives no Bearer instead of throwing',
      () async {
        // Nothing stored and a draft already past its expiry: the Dashboard
        // would say «sign in again» (DashboardAuthException).
        final expired = MobileOAuthSession(
          connectionId: 'A',
          baseUrl: base,
          accessToken: 'synthetic-expired',
          expiresAt: nowSeconds - 10,
          provider: 'portal',
          userId: 'synthetic-user',
        );
        final c = client(expired.encode());
        expect(await c.consoleAgentsBearer(), isNull);
        expect(await c.consoleAgentsBearer(forceRefresh: true), isNull);
        expect(refreshes, isEmpty);
        expect(dashboard, isEmpty);
      },
    );
  });
}
