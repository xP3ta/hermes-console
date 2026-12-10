// «Novedades de esta versión»: cuándo sale la ventana tras actualizar.
//
// La marca es el versionName (sin build ni sufijo de QA): una build de QA
// con el mismo versionName no la vuelve a enseñar.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/whats_new/whats_new_entries.dart';
import 'package:hermes_android/core/whats_new/whats_new_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _release = WhatsNewRelease(
  version: '1.5.0',
  highlights: [
    WhatsNewHighlight(
      WhatsNewTopic.chat,
      title: WhatsNewText.chatFolderBranchTitle,
      text: WhatsNewText.chatFolderBranch,
    ),
  ],
  fixes: [WhatsNewText.fixSignInAgain],
  credits: [],
);

Future<WhatsNewGate> _gate(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  return WhatsNewGate(
    await SharedPreferences.getInstance(),
    releases: const [_release],
  );
}

void main() {
  setUp(WhatsNewGate.resetForTesting);

  test('al actualizar a una versión con novedades sale una vez y la marca '
      'queda en la versión actual', () async {
    final gate = await _gate({kWhatsNewSeenVersionKey: '1.4.4'});
    expect(gate.due('1.5.0', upgraded: true), same(_release));
    await gate.markShown('1.5.0');
    expect(gate.due('1.5.0', upgraded: true), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
  });

  test('instalación nueva: no sale y se guarda la versión actual', () async {
    final gate = await _gate({});
    expect(gate.due('1.5.0', upgraded: false), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
    WhatsNewGate.resetForTesting();
    expect(gate.due('1.5.0', upgraded: true), isNull,
        reason: 'la siguiente apertura ya tiene marca de esta versión');
  });

  test('quien llega desde 1.4.x (sin marca, con la intro hecha) la ve: la '
      'marca nace en 1.5.0', () async {
    final gate = await _gate({});
    expect(gate.due('1.5.0', upgraded: true), same(_release));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), isNull,
        reason: 'mirar no marca: marca quien la enseña');
  });

  test('mismo versionName con otro build o sufijo de QA: no vuelve a salir',
      () async {
    final gate = await _gate({kWhatsNewSeenVersionKey: '1.5.0'});
    expect(gate.due('1.5.0', upgraded: true), isNull);
    expect(gate.due('1.5.0+14051', upgraded: true), isNull);
    expect(gate.due('1.5.0-qa', upgraded: true), isNull);
  });

  test('un build de QA de una versión nueva usa las novedades de su '
      'versionName', () async {
    final gate = await _gate({kWhatsNewSeenVersionKey: '1.4.4'});
    expect(gate.due('1.5.0-qa', upgraded: true), same(_release));
    await gate.markShown('1.5.0-qa');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.0');
  });

  test('una versión sin novedades escritas no enseña nada y queda marcada',
      () async {
    final gate = await _gate({kWhatsNewSeenVersionKey: '1.5.0'});
    expect(gate.due('1.5.1', upgraded: true), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kWhatsNewSeenVersionKey), '1.5.1');
  });

  test('arrancar dos veces seguidas: un solo disparo aunque la marca aún no '
      'se haya escrito', () async {
    final first = await _gate({kWhatsNewSeenVersionKey: '1.4.4'});
    expect(first.due('1.5.0', upgraded: true), same(_release));
    // El primer arranque la reclama; el segundo (otro HermesApp en el mismo
    // proceso) lee las mismas prefs antes de que la escritura termine.
    final pending = first.markShown('1.5.0');
    final second = WhatsNewGate(
      await SharedPreferences.getInstance(),
      releases: const [_release],
    );
    expect(second.due('1.5.0', upgraded: true), isNull);
    await pending;
    // Y un proceso nuevo (estado estático limpio) tampoco: ya hay marca.
    WhatsNewGate.resetForTesting();
    expect(second.due('1.5.0', upgraded: true), isNull);
  });
}
