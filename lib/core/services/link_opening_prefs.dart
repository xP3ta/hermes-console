import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which browser a web link the PERSON taps opens in.
///
/// Console's own, by default: it is the browser the app already has (its notch
/// back to the chat, the agent's previews drive it) and it is what this client
/// did before the switch existed. On, the address goes to the phone's browser
/// instead — the one with the person's sessions and logins, without which a
/// link to anything signed-in is a dead end.
///
/// One switch for the device, in Settings (Chat); a long press on a link row
/// opens that one in the OTHER browser (see `buildArtifactSections`), so a
/// single address never needs a trip to Settings.
class LinkOpeningPrefs extends ChangeNotifier {
  LinkOpeningPrefs._(this._prefs)
    : _openOutside = _prefs?.getBool(key) ?? defaultOpenOutside;

  /// Off: Console's own browser, as before (the 1.4.0 rule: a link of a
  /// conversation stays with the conversation). On is the opt-in for links
  /// that need a signed-in account.
  static const bool defaultOpenOutside = false;

  static const String key = 'chat_links_open_outside';

  final SharedPreferences? _prefs;
  bool _openOutside;

  static LinkOpeningPrefs? _shared;

  static LinkOpeningPrefs get shared => _shared ??= LinkOpeningPrefs._(null);

  static Future<LinkOpeningPrefs> load([SharedPreferences? prefs]) async {
    final resolved = prefs ?? await SharedPreferences.getInstance();
    final store = LinkOpeningPrefs._(resolved);
    final previous = _shared;
    _shared = store;
    previous?.notifyListeners();
    return store;
  }

  @visibleForTesting
  static void debugUse(LinkOpeningPrefs? store) => _shared = store;

  /// Shorthand for the openers that only need the answer, not the notifier.
  static bool get openOutside => shared._openOutside;

  bool get opensOutside => _openOutside;

  Future<void> setOpenOutside(bool value) async {
    if (_openOutside == value) return;
    _openOutside = value;
    notifyListeners();
    // Both values are kept: with the default off, on has to be remembered.
    await _prefs?.setBool(key, value);
  }
}
