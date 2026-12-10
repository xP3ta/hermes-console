// A dart:io [HttpClient] whose requests never follow a redirect.
//
// For WebSocket upgrades: `WebSocket.connect` (and `IOWebSocketChannel`)
// opens the handshake with `openUrl` and leaves `followRedirects` at its
// default, true. On a 301/302/303/307/308 dart:io then repeats the GET at
// the `Location`, on any origin, copying every request header except
// `Authorization`, `Cookie` and a few other proxy/auth ones
// (`_HttpClient.shouldCopyHeaderOnRedirect`). A credential in a custom
// header (Console Agents' `X-Console-Agents-Ticket`) would reach that other
// origin unspent. Handing this client to the upgrade (`customClient:`) makes
// a 3xx a failed handshake instead.
//
// Every member delegates to the inner client, so whatever it was built with
// (a `SecurityContext`, `badCertificateCallback`, `findProxy`, an
// `HttpOverrides` factory) still applies. `HttpClient()` honours
// `HttpOverrides.current` exactly as WebSocket's own default client does.
// No `noSuchMethod`: a member the SDK adds later fails to compile here
// instead of throwing at run time.
library;

import 'dart:io';

class NoRedirectHttpClient implements HttpClient {
  NoRedirectHttpClient([HttpClient? inner]) : _inner = inner ?? HttpClient();

  final HttpClient _inner;

  static Future<HttpClientRequest> _noFollow(
    Future<HttpClientRequest> request,
  ) => request.then((r) => r..followRedirects = false);

  // ------------------------------------------------------------- requests

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => _noFollow(_inner.open(method, host, port, path));

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _noFollow(_inner.openUrl(method, url));

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      _noFollow(_inner.get(host, port, path));

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _noFollow(_inner.getUrl(url));

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      _noFollow(_inner.post(host, port, path));

  @override
  Future<HttpClientRequest> postUrl(Uri url) => _noFollow(_inner.postUrl(url));

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      _noFollow(_inner.put(host, port, path));

  @override
  Future<HttpClientRequest> putUrl(Uri url) => _noFollow(_inner.putUrl(url));

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      _noFollow(_inner.delete(host, port, path));

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) =>
      _noFollow(_inner.deleteUrl(url));

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      _noFollow(_inner.patch(host, port, path));

  @override
  Future<HttpClientRequest> patchUrl(Uri url) =>
      _noFollow(_inner.patchUrl(url));

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      _noFollow(_inner.head(host, port, path));

  @override
  Future<HttpClientRequest> headUrl(Uri url) => _noFollow(_inner.headUrl(url));

  // --------------------------------------------------------------- fields

  @override
  Duration get idleTimeout => _inner.idleTimeout;
  @override
  set idleTimeout(Duration value) => _inner.idleTimeout = value;

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;

  @override
  int? get maxConnectionsPerHost => _inner.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) => _inner.maxConnectionsPerHost = value;

  @override
  bool get autoUncompress => _inner.autoUncompress;
  @override
  set autoUncompress(bool value) => _inner.autoUncompress = value;

  @override
  String? get userAgent => _inner.userAgent;
  @override
  set userAgent(String? value) => _inner.userAgent = value;

  // ------------------------------------------------- auth, proxy and TLS

  @override
  set authenticate(
    Future<bool> Function(Uri url, String scheme, String? realm)? f,
  ) => _inner.authenticate = f;

  @override
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) => _inner.addCredentials(url, realm, credentials);

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
    f,
  ) => _inner.connectionFactory = f;

  @override
  set findProxy(String Function(Uri url)? f) => _inner.findProxy = f;

  @override
  set authenticateProxy(
    Future<bool> Function(String host, int port, String scheme, String? realm)?
    f,
  ) => _inner.authenticateProxy = f;

  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) => _inner.addProxyCredentials(host, port, realm, credentials);

  @override
  set badCertificateCallback(
    bool Function(X509Certificate cert, String host, int port)? callback,
  ) => _inner.badCertificateCallback = callback;

  @override
  set keyLog(Function(String line)? callback) => _inner.keyLog = callback;

  @override
  void close({bool force = false}) => _inner.close(force: force);
}
