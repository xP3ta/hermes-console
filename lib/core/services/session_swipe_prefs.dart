import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «Deslizar para archivar» (Ajustes → Chat).
///
/// Apagado salvo que el lector lo encienda: arrastrar una fila hacia la
/// derecha fija o desfija la conversación, que es lo que la lista siempre
/// hizo. Encendido, ese gesto archiva la conversación —y el mismo gesto,
/// dentro de Archivo, la devuelve a la lista—; fijar sigue en el menú de la
/// fila (toque largo), que no cambia.
class SessionSwipePrefs extends ChangeNotifier {
  SessionSwipePrefs._(this._prefs) : _archives = _read(_prefs);

  static const String key = 'session_swipe_archives';

  final SharedPreferences? _prefs;
  bool _archives;

  static SessionSwipePrefs? _shared;

  static SessionSwipePrefs get shared =>
      _shared ??= SessionSwipePrefs._(null);

  static bool _read(SharedPreferences? prefs) {
    try {
      return prefs?.getBool(key) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<SessionSwipePrefs> load([SharedPreferences? prefs]) async {
    final resolved = prefs ?? await SharedPreferences.getInstance();
    final store = SessionSwipePrefs._(resolved);
    final previous = _shared;
    _shared = store;
    previous?.notifyListeners();
    return store;
  }

  @visibleForTesting
  static void debugUse(SessionSwipePrefs? store) => _shared = store;

  @visibleForTesting
  static SessionSwipePrefs debugFrom(SharedPreferences? prefs) =>
      SessionSwipePrefs._(prefs);

  bool get archivesOnSwipe => _archives;

  Future<void> setArchivesOnSwipe(bool value) async {
    if (_archives == value) return;
    _archives = value;
    notifyListeners();
    try {
      await _prefs?.setBool(key, value);
    } catch (_) {
      // A device without a working preference store keeps the choice for
      // this run only.
    }
  }
}
