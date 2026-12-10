import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 1462 (the owner, «sería calcarlo»): one input implementation for every chat.
/// Each kind of chat builds exactly one box, and that box is
/// [ConsoleComposer]: main and profile chats (ChatScreen), rooms, a thread
/// (WorkScreen) and an agent's own chat (WorkAgentScreen, through
/// WorkComposer). Read from the source: the screens need servers to pump,
/// and their own widget tests (room_screen_test, chat_busy_input_test)
/// check the mounted box.
String _source(String path) => File(path).readAsStringSync();

/// The body of `class [name]` in [source], up to the next top-level class.
String _classBody(String source, String name) {
  final start = source.indexOf(RegExp('^class $name\\b', multiLine: true));
  expect(start, isNonNegative, reason: 'class $name');
  final next = source.indexOf(RegExp(r'^class ', multiLine: true), start + 1);
  return source.substring(start, next < 0 ? source.length : next);
}

int _count(String source, String constructor) =>
    RegExp('\\b$constructor\\(').allMatches(source).length;

void main() {
  const chats = <({String kind, String file, String owner, String box})>[
    (
      kind: 'principal y perfil',
      file: 'lib/core/screens/chat_screen.dart',
      owner: '_ChatScreenState',
      box: 'ConsoleComposer',
    ),
    (
      kind: 'sala',
      file: 'lib/core/bots/ui/room/room_screen.dart',
      owner: '',
      box: 'ConsoleComposer',
    ),
    (
      kind: 'hilo',
      file: 'lib/core/console_agents/ui/work/work_screen.dart',
      owner: '_WorkScreenState',
      box: 'WorkComposer',
    ),
    (
      kind: 'agente',
      file: 'lib/core/console_agents/ui/work/work_screen.dart',
      owner: '_WorkAgentScreenState',
      box: 'WorkComposer',
    ),
  ];

  for (final chat in chats) {
    test('${chat.kind}: exactly one input, the shared one', () {
      final file = _source(chat.file);
      final scope = chat.owner.isEmpty ? file : _classBody(file, chat.owner);
      expect(_count(scope, chat.box), 1, reason: chat.file);
      // No second, hand-made chat box beside it.
      expect(_count(scope, 'CupertinoTextField'), 0, reason: chat.file);
    });
  }

  test('WorkComposer (hilo y agente) is the shared ConsoleComposer', () {
    final file = _source('lib/core/console_agents/ui/work/work_composer.dart');
    expect(_count(file, 'ConsoleComposer'), 1);
    expect(_count(file, 'TextField'), 0);
  });

  test('a room draws no TextField of its own', () {
    expect(
      _count(_source('lib/core/bots/ui/room/room_screen.dart'), 'TextField'),
      0,
    );
  });
}
