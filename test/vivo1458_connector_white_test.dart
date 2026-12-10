// vivo-1458 · pieza 4: el propietario quiere la L entre «Pensando…» y las herramientas
// en BLANCO (v38), no en el verde apagado de antes. La L se queda.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/live_turn_tokens.dart';

void main() {
  test('el conector en L es blanco al 80 % (v38), ya no verde', () {
    expect(HermesLiveTurn.connector.toARGB32(), 0xCCFFFFFF);
  });
}
