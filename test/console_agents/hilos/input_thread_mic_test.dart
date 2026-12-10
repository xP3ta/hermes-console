// The thread's box has the dictation microphone too, like the profile chat
// (auditoría C6). T3 draws the mic in the composer's row
// (ThreadComposer.tsx:855-1098); Console reuses the Room's dictation.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_dictation.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_composer.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_console_agents_server.dart';
import '../support/work_fake_client.dart';

class _FakeDictation extends RoomDictation {
  bool _recording = false;
  ValueChanged<String>? _onText;
  String _base = '';

  @override
  bool get recording => _recording;
  @override
  bool get transcribing => false;
  @override
  ValueListenable<double>? get level => ValueNotifier<double>(0);

  @override
  Future<void> start({
    required String currentText,
    required ValueChanged<String> onText,
    required ValueChanged<RoomDictationFailure> onFailure,
  }) async {
    _base = currentText;
    _onText = onText;
    _recording = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _recording = false;
    _onText?.call('${_base}hola desde el micro');
    notifyListeners();
  }

  @override
  Future<void> cancel() async {
    _recording = false;
    notifyListeners();
  }
}

Work _work() {
  final raw = FakeConsoleAgentsServer.resultOf('work.get')['work'] as Map;
  final json = FakeConsoleAgentsServer.copy(raw.cast<String, dynamic>());
  for (final agent in (json['agents'] as List).cast<Map<String, dynamic>>()) {
    agent['turn'] = 'idle';
  }
  return Work.fromJson(json)!;
}

final Finder _box = find.byKey(const ValueKey('work-composer-box'));
final Finder _field = find.descendant(
  of: _box,
  matching: find.byType(EditableText),
);

Future<void> _open(WidgetTester tester, RoomDictation? dictation) async {
  final env = FakeWork();
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  addTearDown(feed.release);
  await tester.pumpWidget(
    workApp(
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: WorkComposer(
            work: _work(),
            feed: feed,
            dictation: dictation,
            onSend: (text, {required session, required now, attachments}) =>
                Future.value(WorkDelivery.now),
            onBot: (_, _) async {},
          ),
        ),
      ),
    ),
  );
  await settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('el chat de hilo enseña el micro y el dictado llega al campo', (
    tester,
  ) async {
    final dictation = _FakeDictation();
    await _open(tester, dictation);
    final mic = find.descendant(
      of: _box,
      matching: find.byKey(const ValueKey('mic')),
    );
    expect(mic, findsOneWidget);

    await tester.tap(mic);
    await settle(tester);
    // Recording: the composer redraws with the dictation's stop.
    expect(
      find.descendant(
        of: _box,
        matching: find.byKey(const ValueKey('dictation-stop')),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('dictation-stop')));
    await settle(tester);
    expect(
      tester.widget<EditableText>(_field).controller.text,
      'hola desde el micro',
    );
    expect(
      find.descendant(of: _box, matching: find.byKey(const ValueKey('mic'))),
      findsOneWidget,
    );
  });

  testWidgets('sin motor de voz no hay micro y la caja se monta igual', (
    tester,
  ) async {
    await _open(tester, null);
    expect(_box, findsOneWidget);
    expect(
      find.descendant(of: _box, matching: find.byKey(const ValueKey('mic'))),
      findsNothing,
    );
  });
}
