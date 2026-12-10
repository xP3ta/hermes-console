// The composer's dictation with the Android recogniser never stays recording
// with nothing. When the recogniser ends the take on its own (no match, a
// silence, a client failure, or `done` without words) the dictation closes:
// with an error the composer words when nothing was heard, as a stopped take
// when there were words. The voice conversation (not continuous) keeps
// treating a silence as an empty take.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/voice/stt_engine.dart';

/// A system recogniser whose callbacks the test calls, as the platform does
/// while it listens.
class _Recognizer implements SystemSttRuntime {
  void Function(String message)? error;
  void Function(String status)? status;
  void Function(String text, bool isFinal)? result;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> initialize({
    required void Function(String message) onError,
    void Function(String status)? onStatus,
  }) async {
    error = onError;
    status = onStatus;
    return true;
  }

  @override
  Future<List<String>> locales() async => const ['es_ES'];

  @override
  Future<String?> systemLocale() async => 'es_ES';

  @override
  Future<void> listen({
    required void Function(String text, bool isFinal) onResult,
    required String? localeId,
    required bool continuous,
  }) async {
    result = onResult;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}
}

class _Take {
  final errors = <Object>[];
  final results = <SttResult>[];
  final done = Completer<void>();
}

void main() {
  late _Recognizer recognizer;
  late SystemSttEngine engine;

  setUp(() {
    recognizer = _Recognizer();
    engine = SystemSttEngine(lang: 'es', runtime: recognizer);
  });

  tearDown(() => engine.dispose());

  Future<_Take> listening({bool continuous = true}) async {
    final take = _Take();
    engine
        .listen(continuous: continuous)
        .listen(
          take.results.add,
          onError: take.errors.add,
          onDone: take.done.complete,
        );
    await pumpEventQueue();
    recognizer.status?.call('listening');
    return take;
  }

  Future<void> ended(_Take take) =>
      take.done.future.timeout(const Duration(seconds: 2));

  for (final code in ['error_no_match', 'error_speech_timeout']) {
    test('$code before any word ends the dictation as nothing heard', () async {
      final take = await listening();
      recognizer.error!(code);
      await ended(take);
      expect(take.errors.single, isA<SttUserFacingError>());
      expect('${take.errors.single}', contains('nothingHeard'));
    });
  }

  test('error_client ends the dictation as a recogniser failure', () async {
    final take = await listening();
    recognizer.error!('error_client');
    await ended(take);
    expect(take.errors.single, isA<SttUserFacingError>());
    expect('${take.errors.single}', contains('recognizerFailed'));
  });

  test('done without any word ends the dictation as nothing heard', () async {
    final take = await listening();
    recognizer.status!('done');
    await ended(take);
    expect(take.errors.single, isA<SttUserFacingError>());
    expect('${take.errors.single}', contains('nothingHeard'));
  });

  test(
    'done after words ends the take with no error: the words stay',
    () async {
      final take = await listening();
      recognizer.result!('hola qué tal', false);
      recognizer.status!('done');
      await ended(take);
      expect(take.errors, isEmpty);
      expect(take.results.single.text, 'hola qué tal');
    },
  );

  test('a done before the recogniser listens is not this take\'s', () async {
    final take = _Take();
    engine
        .listen(continuous: true)
        .listen(
          take.results.add,
          onError: take.errors.add,
          onDone: take.done.complete,
        );
    await pumpEventQueue();
    recognizer.status!('done');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(take.done.isCompleted, isFalse);
    expect(take.errors, isEmpty);
  });

  test('the voice conversation keeps a no match as an empty take', () async {
    final take = await listening(continuous: false);
    recognizer.error!('error_no_match');
    recognizer.status?.call('done');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(take.errors, isEmpty);
  });

  // Android sends `notListening` and `doneNoResult` at once and posts the
  // error after them (SpeechToTextPlugin.kt onError): the error names the
  // cause.
  test('the error that follows done names the cause', () async {
    final take = await listening();
    recognizer.status!('notListening');
    recognizer.status!('done');
    recognizer.error!('error_busy');
    await ended(take);
    expect(take.errors.single, isA<SttCaptureFailure>());
    expect(
      (take.errors.single as SttCaptureFailure).kind,
      SttCaptureFailureKind.micBusy,
    );
  });

  test('a client failure after done is a recogniser failure', () async {
    final take = await listening();
    recognizer.status!('done');
    recognizer.error!('error_client');
    await ended(take);
    expect('${take.errors.single}', contains('recognizerFailed'));
  });

  test('a no match before this take listens is the last take\'s', () async {
    final take = _Take();
    engine
        .listen(continuous: true)
        .listen(
          take.results.add,
          onError: take.errors.add,
          onDone: take.done.complete,
        );
    await pumpEventQueue();
    recognizer.error!('error_no_match');
    await pumpEventQueue();
    expect(take.done.isCompleted, isFalse);
    expect(take.errors, isEmpty);
  });

  test(
    'a busy microphone left by the last take does not end the next',
    () async {
      final first = await listening();
      await engine.stop();
      await first.done.future.timeout(const Duration(seconds: 2));
      final take = _Take();
      engine
          .listen(continuous: true)
          .listen(
            take.results.add,
            onError: take.errors.add,
            onDone: take.done.complete,
          );
      await pumpEventQueue();
      recognizer.error!('error_busy');
      await pumpEventQueue();
      expect(take.done.isCompleted, isFalse);
      expect(take.errors, isEmpty);
    },
  );

  test('a failure after words ends the take and keeps them', () async {
    final take = await listening();
    recognizer.result!('hola qué tal', false);
    recognizer.error!('error_busy');
    await ended(take);
    expect(take.errors, isEmpty);
    expect(take.results.single.text, 'hola qué tal');
  });
}
