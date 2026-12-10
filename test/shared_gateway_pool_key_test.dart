import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/shared_gateway_pool.dart';

/// The gateway socket dials the Dashboard address (`/api/ws`), so an edit
/// of that address or of its sign-in must not ride the old socket, while
/// the same saved connection read twice still shares one.
SavedConnection _conn({
  String host = '10.0.0.1',
  String? dashboardUrl = 'http://10.0.0.1:9119',
  AuthMode dashboardAuthMode = AuthMode.cookieSession,
}) => SavedConnection(
  id: 'pool-key',
  label: 'Pool',
  host: host,
  port: 8642,
  apiKey: 'k',
  dashboardUrl: dashboardUrl,
  dashboardAuthMode: dashboardAuthMode,
);

void main() {
  test('the same saved connection, read twice, shares one socket', () {
    final pool = SharedGatewayPool.forTesting();
    final a = pool.acquire(_conn());
    final b = pool.acquire(_conn());
    expect(identical(a.client, b.client), isTrue);
    expect(pool.liveClientCount, 1);
    a.release();
    b.release();
    pool.disconnectIdle();
  });

  test('a derived Dashboard address equal to the typed one still shares', () {
    final pool = SharedGatewayPool.forTesting();
    final typed = pool.acquire(_conn(dashboardUrl: 'http://10.0.0.1:9119'));
    final derived = pool.acquire(_conn(dashboardUrl: null));
    expect(identical(typed.client, derived.client), isTrue);
    typed.release();
    derived.release();
    pool.disconnectIdle();
  });

  test('an edited Dashboard address opens a new socket', () {
    final pool = SharedGatewayPool.forTesting();
    final before = pool.acquire(_conn());
    final after = pool.acquire(_conn(dashboardUrl: 'http://10.0.0.2:9119'));
    expect(identical(before.client, after.client), isFalse);
    before.release();
    after.release();
    pool.disconnectIdle();
  });

  test('an edited Dashboard sign-in opens a new socket', () {
    final pool = SharedGatewayPool.forTesting();
    final before = pool.acquire(_conn());
    final after = pool.acquire(
      _conn(dashboardAuthMode: AuthMode.sessionToken),
    );
    expect(identical(before.client, after.client), isFalse);
    before.release();
    after.release();
    pool.disconnectIdle();
  });

  test('retire after a host edit closes the old socket on release', () {
    final pool = SharedGatewayPool.forTesting();
    final old = pool.acquire(_conn());
    final edited = _conn(
      host: '10.0.0.9',
      dashboardUrl: 'http://10.0.0.9:9119',
    );

    pool.retire(edited);
    old.release();

    expect(
      old.client.isClosed,
      isTrue,
      reason: 'the socket of the previous host lingered',
    );
    expect(pool.liveClientCount, 0);
  });

  test('retire leaves the chat sockets of the connection alone', () {
    final pool = SharedGatewayPool.forTesting();
    final chat = pool.acquireChat(
      _conn(),
      profile: 'default',
      chatLinger: const Duration(minutes: 1),
    );

    pool.retire(_conn(host: '10.0.0.9', dashboardUrl: 'http://10.0.0.9:9119'));

    expect(chat.client.isClosed, isFalse);
    chat.release();
    pool.disconnectIdleChats();
  });
}
