import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/voice/voice_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// A download of the on-device Whisper model that fails must not leave its
/// HTTP client, its file handle or a half-written `.part` behind.
class _Client extends http.BaseClient {
  _Client(this.respond);

  final http.StreamedResponse Function() respond;
  int closeCalls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      respond();

  @override
  void close() {
    closeCalls++;
    super.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  late Directory dir;
  late VoiceService voice;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hermes-whisper-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    voice = VoiceService(prefs, SecureStorage());
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  List<String> leftovers() =>
      dir.listSync().map((e) => e.uri.pathSegments.last).toList();

  test('a cut mid-download closes everything and leaves no .part', () async {
    final client = _Client(() {
      final body = StreamController<List<int>>();
      body.add(List<int>.filled(1024, 1));
      body.addError(const SocketException('connection reset'));
      unawaited(body.close());
      return http.StreamedResponse(body.stream, 200, contentLength: 4096);
    });

    await expectLater(
      http.runWithClient(voice.downloadWhisperModel, () => client),
      throwsA(isA<SocketException>()),
    );

    expect(client.closeCalls, 1, reason: 'the HTTP client was left open');
    expect(leftovers(), isEmpty, reason: 'a half-written file was kept');
  });

  test('an HTTP error closes the client and drops the body', () async {
    var cancelled = false;
    final client = _Client(() {
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      body.add(List<int>.filled(16, 0));
      return http.StreamedResponse(body.stream, 503);
    });

    await expectLater(
      http.runWithClient(voice.downloadWhisperModel, () => client),
      throwsA(isA<Exception>()),
    );

    expect(client.closeCalls, 1, reason: 'the HTTP client was left open');
    expect(cancelled, isTrue, reason: 'the error body was never released');
    expect(leftovers(), isEmpty);
  });
}
