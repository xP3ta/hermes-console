// The Android recogniser reports its failures to the capture that is live.
//
// `SpeechToText()` is one object for the whole process and its
// `initialize()` returns early once it worked, without taking the new
// `onError` (speech_to_text 7.4.0, lib/speech_to_text.dart:313-319). Every
// SystemSttEngine after the first (after a cancelled dictation, a change of
// settings or language, leaving the voice mode) used to send the
// recogniser's `error_*` to the first engine, already disposed, and the live
// capture never heard of them.
//
// The real runtime (no `runtime:` injected) with the speech_to_text and
// record channels mocked.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hermes_android/core/services/voice/stt_engine.dart';

const _speechChannel = 'plugin.csdcorp.com/speech_to_text';
const _recordChannel = 'com.llfbandit.record/messages';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var cancels = 0;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    messenger.setMockMethodCallHandler(const MethodChannel(_speechChannel), (
      call,
    ) async {
      switch (call.method) {
        case 'initialize':
        case 'listen':
        case 'has_permission':
          return true;
        case 'locales':
          return <String>['es_ES:Español (España)'];
        case 'cancel':
          cancels++;
          return null;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(const MethodChannel(_recordChannel), (
      call,
    ) async {
      if (call.method == 'hasPermission') return true;
      return null;
    });
  });

  Future<void> nativeError(String code) => messenger.handlePlatformMessage(
    _speechChannel,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall(
        'notifyError',
        jsonEncode({'errorMsg': code, 'permanent': true}),
      ),
    ),
    (_) {},
  );

  Future<void> nativeStatus(String status) => messenger.handlePlatformMessage(
    _speechChannel,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('notifyStatus', status),
    ),
    (_) {},
  );

  Future<List<Object>> captureFailing(SystemSttEngine engine) async {
    final errors = <Object>[];
    final done = Completer<void>();
    engine
        .listen(continuous: true)
        .listen((_) {}, onError: errors.add, onDone: done.complete);
    // Deja que _prepare → initialize → locales → listen terminen.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await nativeStatus('listening');
    await nativeError('error_language_unavailable');
    await done.future.timeout(const Duration(seconds: 2));
    return errors;
  }

  // The singleton lives for the whole file: the order of these tests is the
  // order of the engines in the process.
  test('the first engine of the process hears the failure', () async {
    final first = SystemSttEngine(lang: 'es');
    final errors = await captureFailing(first);
    expect(errors.single, isA<SttCaptureFailure>());
    await first.dispose();
  });

  test('a later engine hears the failure too', () async {
    final second = SystemSttEngine(lang: 'es');
    final errors = await captureFailing(second);
    expect(errors.single, isA<SttCaptureFailure>());
    await second.dispose();
  });

  test(
    'a disposed engine no longer takes the failures of the next one',
    () async {
      final stale = SystemSttEngine(lang: 'es');
      expect(await stale.available(), isTrue);
      await stale.dispose();
      final live = SystemSttEngine(lang: 'es');
      final errors = await captureFailing(live);
      expect(errors.single, isA<SttCaptureFailure>());
      await live.dispose();
    },
  );

  test(
    'the end of a take without words reaches the live dictation too',
    () async {
      final engine = SystemSttEngine(lang: 'es');
      final errors = <Object>[];
      final done = Completer<void>();
      engine
          .listen(continuous: true)
          .listen((_) {}, onError: errors.add, onDone: done.complete);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await nativeStatus('listening');
      await nativeStatus('doneNoResult');
      await done.future.timeout(const Duration(seconds: 2));
      expect('${errors.single}', contains('nothingHeard'));
      await engine.dispose();
    },
  );

  test(
    'the error Android posts after doneNoResult still names the cause',
    () async {
      final engine = SystemSttEngine(lang: 'es');
      final errors = <Object>[];
      final done = Completer<void>();
      engine
          .listen(continuous: true)
          .listen((_) {}, onError: errors.add, onDone: done.complete);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await nativeStatus('listening');
      await nativeStatus('notListening');
      await nativeStatus('doneNoResult');
      await nativeError('error_busy');
      await done.future.timeout(const Duration(seconds: 2));
      expect(errors.single, isA<SttCaptureFailure>());
      await engine.dispose();
    },
  );

  test('an engine that only got ready does not keep the listening one from '
      'cancelling its session', () async {
    final listening = SystemSttEngine(lang: 'es');
    listening.listen(continuous: true).listen((_) {}, onError: (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final next = SystemSttEngine(lang: 'es');
    expect(await next.available(), isTrue);
    final before = cancels;
    await listening.dispose();
    expect(cancels, before + 1);
    await next.dispose();
  });
}
