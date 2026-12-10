// SPDX-License-Identifier: GPL-3.0-only
// A Dashboard that refuses a stored session clears its cookies with
// `name=""` and `Max-Age=0` (Hermes `dashboard_auth/cookies.py`,
// `clear_session_cookies`). The two quotes are not a session: the app signs in
// again with the saved password and the same request succeeds (1.5.0
// integration, H1).
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Hermes' nine clearing headers, as package:http hands them over: one value,
/// joined with commas.
final _cleared = [
  for (final name in ['at', 'rt', 'provider']) ...[
    '__Host-hermes_session_$name=""; HttpOnly; Max-Age=0; Path=/; '
        'SameSite=lax; Secure',
    '__Secure-hermes_session_$name=""; HttpOnly; Max-Age=0; Path=/; '
        'SameSite=lax; Secure',
    'hermes_session_$name=""; HttpOnly; Max-Age=0; Path=/; SameSite=lax',
  ],
].join(', ');

void main() {
  setUp(DashboardClient.resetSharedPasswordSessionsForTesting);

  for (final (scheme, prefix) in [('http', ''), ('https', '__Host-')]) {
    test('over $scheme a refused session is signed in again within the same '
        'request', () async {
      final seen = <(String, String?)>[];
      var logins = 0;
      var valid = '';
      final client = MockClient((request) async {
        seen.add((request.url.path, request.headers['Cookie']));
        if (request.url.path == '/auth/password-login') {
          logins++;
          valid = '${prefix}hermes_session_at=A$logins';
          return http.Response(
            '{"ok":true}',
            200,
            headers: {
              'set-cookie':
                  '$valid; HttpOnly; Path=/; SameSite=lax, '
                  '${prefix}hermes_session_rt=R$logins; HttpOnly; Path=/; '
                  'SameSite=lax',
            },
          );
        }
        if (request.url.path == '/api/auth/me') {
          return (request.headers['Cookie'] ?? '').contains(valid)
              ? http.Response('{"user_id":"ana"}', 200)
              : http.Response(
                  '{"error":"unauthorized"}',
                  401,
                  headers: {'set-cookie': _cleared},
                );
        }
        return http.Response('{}', 404);
      });
      final dashboard = DashboardClient(
        host: '127.0.0.1',
        port: 19119,
        useHttps: scheme == 'https',
        basicUser: 'ana',
        basicPass: 'synthetic-pass',
        httpClientOverride: client,
      );
      addTearDown(dashboard.close);

      expect(await dashboard.apiGet('auth/me'), {'user_id': 'ana'});
      expect(logins, 1);

      // The Dashboard restarted: the stored session is worth nothing.
      valid = 'revoked';
      seen.clear();
      expect(await dashboard.apiGet('auth/me'), {'user_id': 'ana'});

      expect(logins, 2);
      expect(seen.map((s) => s.$1), [
        '/api/auth/me',
        '/auth/password-login',
        '/api/auth/me',
      ]);
      expect(
        seen.last.$2,
        '${prefix}hermes_session_at=A2; ${prefix}hermes_session_rt=R2',
      );
      expect(seen.map((s) => s.$2 ?? '').join(' '), isNot(contains('""')));
    });
  }
}
