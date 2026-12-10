// «No sé qué chat no he leído todavía» (el propietario, 09-dic). Medido en el
// state.db de Hermes: 564 de 575 sesiones tienen `last_read_at` NULL, y el
// servidor lee NULL como «leído» (`session_unread`: sin marca no hay sin
// leer). Las únicas sin leer eran automatizaciones (cron), fuera de
// Conversaciones. Console solo escribía la marca al abrir un chat que YA
// salía sin leer, así que un chat de Conversaciones nunca la tenía y nunca
// podía pasar a sin leer: el bloque «SIN LEER» salía siempre vacío.
//
// Arreglo del lado de Console: abrir un chat nunca marcado siembra la marca
// (PATCH unread:false → last_read_at = ahora) y salir del chat la vuelve a
// sellar; lo que el agente responda después de salir queda sin leer.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/session_archive.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _conn = 'conn-watermark';

Session _row(
  String id, {
  bool? unread,
  double? lastReadAt,
  String source = 'desktop',
  int messageCount = 3,
  String? profile = 'default',
}) => Session(
  id: id,
  title: 'Chat $id',
  model: 'model-a',
  source: source,
  messageCount: messageCount,
  isActive: false,
  preview: '',
  startedAt: 1,
  profile: profile,
  unread: unread,
  lastReadAt: lastReadAt,
);

class _Call {
  final String id;
  final Map<String, Object> fields;
  final String? profile;
  _Call(this.id, this.fields, this.profile);
  @override
  String toString() => 'PATCH $id $fields';
}

class _Server {
  final List<_Call> calls = [];
  Future<Map<String, Object?>> write(
    String id,
    Map<String, Object> fields,
    String? profile,
  ) async {
    calls.add(_Call(id, Map.of(fields), profile));
    return {'ok': true, 'title': 'Chat $id', ...fields};
  }
}

Future<SessionArchive> _open(_Server server) async {
  final archive = await SessionArchive.load(
    await SharedPreferences.getInstance(),
    _conn,
  );
  archive.attachRemoteState(server.write, httpStatusOf: (_) => null);
  return archive;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('abrir un chat que el servidor nunca marcó siembra la marca de '
      'leído', () async {
    final server = _Server();
    final archive = await _open(server);

    await archive.markSessionReadOnOpen(_row('never', unread: false));

    expect(server.calls, hasLength(1));
    expect(server.calls.single.id, 'never');
    expect(server.calls.single.fields, {'unread': false});
    expect(server.calls.single.profile, 'default');
  });

  test('abrir uno ya marcado y leído no escribe; sin el dato del servidor '
      'tampoco', () async {
    final server = _Server();
    final archive = await _open(server);

    await archive.markSessionReadOnOpen(
      _row('read', unread: false, lastReadAt: 1796751953),
    );
    await archive.markSessionReadOnOpen(_row('legacy'));

    expect(server.calls, isEmpty);
  });

  test('salir del chat sella la marca: lo que llegue después queda sin '
      'leer', () async {
    final server = _Server();
    final archive = await _open(server);
    final row = _row('chat', unread: false, lastReadAt: 100);

    await archive.markSessionReadOnLeave(row);

    expect(server.calls.single.id, 'chat');
    expect(server.calls.single.fields, {'unread': false});
  });

  test('salir no deshace un «Marcar como no leído» hecho con el chat '
      'abierto', () async {
    final server = _Server();
    final archive = await _open(server);
    final row = _row('chat', unread: false, lastReadAt: 100);
    await archive.setSessionUnread(row, true);
    server.calls.clear();

    await archive.markSessionReadOnLeave(row);

    expect(server.calls, isEmpty);
    expect(archive.isSessionUnread(row), isTrue);
  });

  test('un chat nuevo de Console sella su marca con el id que le dio el '
      'servidor', () async {
    final server = _Server();
    final archive = await _open(server);
    final draft = _row('mob-123', source: 'mobile', messageCount: 0);
    expect(draft.isUnpersistedMobileDraft, isTrue);

    await archive.markSessionReadOnLeave(draft, storedId: 'mob-123');
    expect(server.calls, isEmpty, reason: 'nunca se envió: no existe');

    final named = _row(
      'mob-456',
      source: 'mobile',
      messageCount: 0,
      profile: null,
    );
    await archive.markSessionReadOnLeave(
      named,
      storedId: '20261209_101500_abcdef',
      profile: 'coder',
    );
    expect(server.calls.single.id, '20261209_101500_abcdef');
    expect(server.calls.single.fields, {'unread': false});
    expect(server.calls.single.profile, 'coder');
  });

  test('sin escritor (solo Gateway, sin Dashboard) no toca nada: una sin '
      'leer sigue sin leer', () async {
    final archive = await SessionArchive.load(
      await SharedPreferences.getInstance(),
      'conn-no-writer',
    );
    final row = _row('a', unread: true, lastReadAt: 0);
    await archive.markSessionReadOnOpen(row);
    await archive.markSessionReadOnLeave(row);
    expect(archive.isSessionUnread(row), isTrue);
  });

  test('salir sella aunque el chat guarde la fila vieja «sin leer» y un '
      'refresco ya haya quitado la marca local de abrir', () async {
    final server = _Server();
    final archive = await _open(server);
    final opened = _row('chat', unread: true, lastReadAt: 100);
    final since = archive.readStateMark;
    await archive.markSessionReadOnOpen(opened);
    // A list read with the server's answer drops the local overlay.
    archive.beginListRead().end(
      rows: [_row('chat', unread: false, lastReadAt: 200)],
    );
    server.calls.clear();

    await archive.markSessionReadOnLeave(opened, since: since);

    expect(server.calls.single.fields, {'unread': false});
  });

  test('un «no leído» pedido con el chat abierto sobrevive a un refresco y '
      'a salir; uno de antes de abrirlo, no', () async {
    final server = _Server();
    final archive = await _open(server);
    final row = _row('chat', unread: false, lastReadAt: 100);
    await archive.setSessionUnread(row, true); // before opening
    final since = archive.readStateMark;
    await archive.markSessionReadOnOpen(_row('chat', unread: true));
    server.calls.clear();
    await archive.markSessionReadOnLeave(row, since: since);
    expect(server.calls, hasLength(1), reason: 'de antes: se sella');

    final since2 = archive.readStateMark;
    await archive.setSessionUnread(row, true); // with the chat open
    archive.beginListRead().end(
      rows: [_row('chat', unread: true, lastReadAt: 0)],
    );
    server.calls.clear();
    await archive.markSessionReadOnLeave(row, since: since2);
    expect(server.calls, isEmpty);
  });

  test('«no leído» y luego «leído» con el chat abierto: al salir se sella',
      () async {
    final server = _Server();
    final archive = await _open(server);
    final row = _row('chat', unread: false, lastReadAt: 100);
    final since = archive.readStateMark;
    await archive.setSessionUnread(row, true);
    await archive.setSessionUnread(row, false);
    server.calls.clear();

    await archive.markSessionReadOnLeave(row, since: since);

    expect(server.calls.single.fields, {'unread': false});
  });

  test('un fallo al sellar no se propaga', () async {
    final archive = await SessionArchive.load(
      await SharedPreferences.getInstance(),
      _conn,
    );
    archive.attachRemoteState(
      (_, _, _) => Future.error(StateError('offline')),
      httpStatusOf: (_) => null,
    );
    await expectLater(
      archive.markSessionReadOnLeave(_row('a', unread: false)),
      completes,
    );
    await expectLater(
      archive.markSessionReadOnOpen(_row('b', unread: false)),
      completes,
    );
  });
}
