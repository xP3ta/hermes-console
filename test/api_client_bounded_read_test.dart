import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;

/// A bounded transcript read that gives up before reading the body (an
/// HTTP error, or a declared length over the budget) lets the body go, as
/// the Dashboard client already does, instead of leaving the response
/// unread on its connection.
class _Client extends http.BaseClient {
  _Client(this.status, {this.contentLength});

  final int status;
  final int? contentLength;
  bool listened = false;
  bool cancelled = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = StreamController<List<int>>(
      onListen: () => listened = true,
      onCancel: () => cancelled = true,
    );
    return http.StreamedResponse(
      body.stream,
      status,
      contentLength: contentLength,
    );
  }
}

void main() {
  ApiClient api(http.Client client) => ApiClient(
    baseUrl: 'http://10.0.0.1:8642',
    apiKey: 'k',
    httpClient: client,
  );

  test('an HTTP error releases the body it does not read', () async {
    final client = _Client(503);
    await expectLater(
      api(client).getMessages('s1', maxJsonChars: 1000),
      throwsA(anything),
    );
    expect(client.listened && client.cancelled, isTrue);
  });

  test('a declared length over the budget releases the body', () async {
    final client = _Client(200, contentLength: 50 * 1024 * 1024);
    await expectLater(
      api(client).getMessages('s1', maxJsonChars: 1000),
      throwsA(isA<SessionTranscriptTooLargeException>()),
    );
    expect(client.listened && client.cancelled, isTrue);
  });
}
