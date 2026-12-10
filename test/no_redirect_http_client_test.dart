// NoRedirectHttpClient: every way of opening a request turns redirects
// off, and the rest delegates to the inner client (1.5.0 detect review 1,
// finding 1). The upgrade-level guard is in
// test/console_agents/console_agents_client_test.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/no_redirect_http_client.dart';

void main() {
  late HttpServer redirecting;
  late HttpServer elsewhere;
  late int elsewhereRequests;

  setUp(() async {
    elsewhereRequests = 0;
    elsewhere = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    elsewhere.listen((request) async {
      elsewhereRequests++;
      await request.drain<void>();
      await request.response.close();
    });
    redirecting = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    redirecting.listen((request) async {
      await request.drain<void>();
      request.response
        ..statusCode = HttpStatus.temporaryRedirect
        ..headers.set('Location', 'http://127.0.0.1:${elsewhere.port}/x');
      await request.response.close();
    });
  });

  tearDown(() async {
    await redirecting.close(force: true);
    await elsewhere.close(force: true);
  });

  test(
    'every opener answers the 3xx itself and never asks the Location',
    () async {
      final client = NoRedirectHttpClient();
      addTearDown(() => client.close(force: true));
      const host = '127.0.0.1';
      final port = redirecting.port;
      final url = Uri.parse('http://$host:$port/v1/ws');
      final openers = <String, Future<HttpClientRequest> Function()>{
        'open': () => client.open('GET', host, port, '/v1/ws'),
        'openUrl': () => client.openUrl('GET', url),
        'get': () => client.get(host, port, '/v1/ws'),
        'getUrl': () => client.getUrl(url),
        'post': () => client.post(host, port, '/v1/ws'),
        'postUrl': () => client.postUrl(url),
        'put': () => client.put(host, port, '/v1/ws'),
        'putUrl': () => client.putUrl(url),
        'delete': () => client.delete(host, port, '/v1/ws'),
        'deleteUrl': () => client.deleteUrl(url),
        'patch': () => client.patch(host, port, '/v1/ws'),
        'patchUrl': () => client.patchUrl(url),
        'head': () => client.head(host, port, '/v1/ws'),
        'headUrl': () => client.headUrl(url),
      };
      for (final entry in openers.entries) {
        final request = await entry.value();
        expect(request.followRedirects, isFalse, reason: entry.key);
        request.headers.set('X-Console-Agents-Ticket', 'TICKET');
        final response = await request.close();
        await response.drain<void>();
        expect(
          response.statusCode,
          HttpStatus.temporaryRedirect,
          reason: entry.key,
        );
      }
      expect(elsewhereRequests, 0);
    },
  );

  test('fields and settings reach the inner client', () {
    final inner = HttpClient();
    final client = NoRedirectHttpClient(inner);
    addTearDown(() => client.close(force: true));
    client
      ..idleTimeout = const Duration(seconds: 3)
      ..connectionTimeout = const Duration(seconds: 4)
      ..maxConnectionsPerHost = 2
      ..autoUncompress = false
      ..userAgent = 'ua';
    expect(inner.idleTimeout, const Duration(seconds: 3));
    expect(inner.connectionTimeout, const Duration(seconds: 4));
    expect(inner.maxConnectionsPerHost, 2);
    expect(inner.autoUncompress, isFalse);
    expect(inner.userAgent, 'ua');
    expect(client.userAgent, 'ua');
  });

  test('close reaches the inner client', () {
    final inner = HttpClient();
    NoRedirectHttpClient(inner).close();
    expect(
      () => inner.getUrl(Uri.parse('http://127.0.0.1:${redirecting.port}/')),
      throwsStateError,
    );
  });
}
