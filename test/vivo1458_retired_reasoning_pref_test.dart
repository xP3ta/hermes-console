// vivo-1458 · pieza 1 (revisión): el ajuste «Colapsar pensamiento» ya no
// existe; su clave guardada no se queda huérfana en el dispositivo.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/retired_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('la clave del ajuste borrado se limpia al arrancar', () async {
    SharedPreferences.setMockInitialValues({
      'chat_reasoning_collapsed_by_default': false,
    });
    final prefs = await SharedPreferences.getInstance();
    await clearRetiredPrefs(prefs);
    expect(prefs.containsKey('chat_reasoning_collapsed_by_default'), isFalse);
  });
}
