// The dictation models are pinned to what the sherpa-onnx `asr-models`
// release publishes. A pin that drifts from the published file makes the
// download fail before its first byte («El tamaño publicado del modelo no
// coincide.»), so the model can never be installed.
//
// Published values read on 2026-11-29 (`curl -sIL` for the size, the whole
// file through `sha256sum` where a hash is listed).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/voice/stt_sherpa.dart';
import 'package:http/http.dart' as http;

const Map<SherpaModelKind, int> _publishedBytes = {
  SherpaModelKind.whisperBase: 207557382,
  SherpaModelKind.whisperSmall: 639387718,
  SherpaModelKind.parakeetV3: 487211443,
};

const Map<SherpaModelKind, String> _publishedSha256 = {
  SherpaModelKind.whisperBase:
      '911b2083efd7c0dca2ac3b358b75222660dc09fb716d64fbfc417ba6c99ff3de',
  SherpaModelKind.parakeetV3:
      '1495e91b59d7fc53ddca91f3431758ec99f8fa253fdb0e1e851be0f72b14b0f9',
};

/// 200 with the published Content-Length and no body: only the header
/// counts. With the right pin the download fails later, as truncated.
class _HeaderOnlyClient extends http.BaseClient {
  _HeaderOnlyClient(this.contentLength);
  final int contentLength;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        const Stream<List<int>>.empty(),
        200,
        contentLength: contentLength,
      );
}

void main() {
  test('the VAD pin matches the published file', () {
    expect(kSileroVad.bytes, 643854);
    expect(
      kSileroVad.sha256,
      '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
    );
  });

  for (final entry in _publishedBytes.entries) {
    test('the ${entry.key.name} size pin matches the published file', () {
      expect(sherpaModelByKind(entry.key).archiveBytes, entry.value);
    });
  }

  for (final entry in _publishedSha256.entries) {
    test('the ${entry.key.name} SHA-256 pin matches the published file', () {
      expect(sherpaModelByKind(entry.key).archiveSha256, entry.value);
    });
  }

  test('Parakeet v3 with today\'s published header is not refused for its '
      'size', () async {
    final model = sherpaModelByKind(SherpaModelKind.parakeetV3);
    final root = Directory.systemTemp.createTempSync('stt-pins-');
    addTearDown(() => root.deleteSync(recursive: true));
    Object? error;
    try {
      await downloadSherpaVerified(
        _HeaderOnlyClient(_publishedBytes[SherpaModelKind.parakeetV3]!),
        url: model.url,
        target: File('${root.path}/${model.dirName}.tar.bz2'),
        bytes: model.archiveBytes,
        sha256Hex: model.archiveSha256,
      );
    } catch (e) {
      error = e;
    }
    expect(error, isA<FormatException>());
    expect('$error', contains('truncada'));
    expect('$error', isNot(contains('tamaño publicado')));
  });
}
