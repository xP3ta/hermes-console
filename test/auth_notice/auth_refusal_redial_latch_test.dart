// SPDX-License-Identifier: GPL-3.0-only
//
// M5 (official49-reconnect.md): a credential the Dashboard keeps refusing
// (401/403 or a login it needs, already past the client's own renewal in
// `apiPost`) must not be redialled forever outside simple-connect. Desktop
// stops its reconnect loop on a confirmed reauth until the user signs in or
// reconnects by hand (use-gateway-boot.ts:575-577, 683-692). A single
// refusal still heals by itself (auth_notice_self_clear_test T6).
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_notice_fakes.dart';

const _loginRequired = DashboardAuthException(
  DashboardAuthFailureCode.loginRequired,
);

SavedConnection _conn() => SavedConnection(
  id: 'm5',
  label: 'm5',
  host: '127.0.0.1',
  port: 8642,
  apiKey: '',
  dashboardUrl: 'http://127.0.0.1:1',
  kind: InstanceKind.vps,
);

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a credential refused again and again stops the own redial (password '
      'mode); Retry looks again and a ticket brings the socket back', () async {
    final dashboard = FakeTickets(
      // Ticket 1: the first socket. Then refused, refused, refused, refused,
      // then accepted again.
      answers: [
        null,
        _loginRequired,
        _loginRequired,
        _loginRequired,
        _loginRequired,
      ],
      simpleConnect: false,
    );
    final opened = <ReadyChannel>[];
    final client = TuiGatewayClient(
      _conn(),
      dashboard: dashboard,
      heartbeatInterval: Duration.zero,
      reconnectBackoff: GatewayReconnectBackoff(
        random: () => 0.05,
        base: const Duration(milliseconds: 20),
      ),
      channelFactory: (_, _) {
        final channel = ReadyChannel();
        opened.add(channel);
        return channel;
      },
    )..redialWhenIdle = true;
    addTearDown(client.close);

    await client.connect();
    expect(client.isConnected, isTrue);
    opened.last.drop();
    await _until(() => !client.isConnected);

    // Left alone for a while: the redial stands down after three refusals.
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(dashboard.tickets, 4, reason: '1 socket + 3 refused redials');
    expect(client.linkAuthRejected, isTrue, reason: 'the sign-in notice');

    // Retry looks again (refused once more: stands down at once).
    await expectLater(client.connectForeground(), throwsA(anything));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(dashboard.tickets, 5);

    // The next Retry gets a ticket: the socket is back.
    await client.connectForeground();
    expect(client.isConnected, isTrue);
    expect(client.linkAuthRejected, isFalse);
  });
}
