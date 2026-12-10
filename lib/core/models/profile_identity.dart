import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';

import '../companion/models/companion.dart';
import 'agent_profile.dart';

enum ProfileIdentityKind { pet, image, face }

/// What was read for one profile: whether the answer is known at all (a
/// profile without a pet is a known answer) and the pet when it has one.
typedef ProfileIdentityRead = ({bool known, Companion? pet});

/// THE source of a profile's pet identity, for every surface that draws a
/// profile (Home, Bots, the switcher, the chat island, room members). It
/// holds what the profile's own stores say (the server's `pet.info` for that
/// profile, and the copy of its last answer kept on this device), and never
/// the app's floating pet nor the device record Mascotas used to write.
/// Reading is synchronous; the reads start after paint.
final class ProfileIdentities extends ChangeNotifier {
  static final instance = ProfileIdentities();
  String? Function()? connectionId;

  /// Last answer kept on this device: local only, no network.
  Future<ProfileIdentityRead> Function(String connection, String profile)?
  cacheReader;

  /// The profile's server answer (falls back to the device copy offline).
  Future<ProfileIdentityRead> Function(String connection, String profile)?
  loader;
  final Map<(String, String), Companion> _pets = {};
  final Set<(String, String)> _known = {};
  final Set<(String, String)> _asked = {};
  final Map<(String, String), int> _epochs = {};
  final Queue<(String, String)> _queue = Queue();
  int _loading = 0;

  static String owner(String name) =>
      name.trim().isEmpty ? 'default' : name.trim();

  String _connection(String? connection) =>
      connection ?? connectionId?.call() ?? '';

  Companion? pet(String? connection, String name) =>
      _pets[(_connection(connection), owner(name))];

  /// Whether the profile's pet answer (even "none") has been read from the
  /// device copy or the server, or the attempt has ended. Until then a
  /// surface draws nothing for the profile rather than a stand-in. Without
  /// a reader wired nothing is ever pending.
  bool isKnown(String? connection, String name) =>
      loader == null || _known.contains((_connection(connection), owner(name)));

  void requestAfterPaint(String? connection, String name) {
    final id = _connection(connection);
    if (id.isEmpty || loader == null) return;
    final key = (id, owner(name));
    if (!_asked.add(key)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_asked.contains(key)) return;
      _cacheFirst(key);
    });
  }

  /// Profiles the app moved away from since their answer was last read, and
  /// when (see [_tick]). `pet.changed` only reports the gateway's launch
  /// profile, so a pet changed elsewhere (Desktop, another device) while
  /// another profile was active would otherwise stay drawn for the whole
  /// run: a profile's answer is read once per start.
  final Map<(String, String), int> _leftAt = {};

  /// When each server read in flight started.
  final Map<(String, String), int> _readStartedAt = {};
  int _tick = 0;

  /// The profile stopped being the active one. Its answer stays drawn, but
  /// from now on it may be out of date.
  void leave(String? connection, String name) {
    final id = _connection(connection);
    final key = (id, owner(name));
    if (id.isEmpty || loader == null || !_asked.contains(key)) return;
    _leftAt[key] = ++_tick;
  }

  /// The profile became the active one. A first activation (including one
  /// whose answer Home already asked for or is reading) is the ordinary
  /// request and never reads twice; only a profile the app LEFT is read
  /// again, unless a read that started after it left is already queued or
  /// in flight (that one is fresh). What is drawn stays until the answer
  /// arrives, and an older read's answer is discarded, never the new one.
  void revisit(String? connection, String name) {
    final id = _connection(connection);
    final key = (id, owner(name));
    if (id.isEmpty || loader == null) return;
    if (!_asked.contains(key)) {
      requestAfterPaint(connection, name);
      return;
    }
    final left = _leftAt.remove(key);
    if (left == null) return;
    if (_queue.contains(key)) return;
    final started = _readStartedAt[key];
    if (started != null && started > left) return;
    _epochs[key] = (_epochs[key] ?? 0) + 1;
    _queue.add(key);
    _pump();
  }

  /// Profiles asked about in the same frame whose device copy is being
  /// read together.
  final List<(String, String)> _cacheBatch = [];

  /// The device copies of every profile asked about in one frame are read
  /// TOGETHER and shown with one notification; only then do the server
  /// reads start, two at a time. Each profile used to read its copy inside
  /// its network turn, so the last face of a strip waited for the server
  /// answers of all the others before showing a pet that was already on
  /// the phone, and the faces filled in one by one.
  void _cacheFirst((String, String) key) {
    final cached = cacheReader;
    if (cached == null || _known.contains(key)) {
      _queue.add(key);
      _pump();
      return;
    }
    _cacheBatch.add(key);
    if (_cacheBatch.length > 1) return;
    scheduleMicrotask(() async {
      final batch = List.of(_cacheBatch);
      _cacheBatch.clear();
      final epochs = {for (final key in batch) key: _epochs[key] ?? 0};
      final answers = await Future.wait([
        for (final key in batch)
          cached(key.$1, key.$2).then<({Companion? pet, bool known})?>(
            (answer) => (pet: answer.pet, known: answer.known),
            onError: (Object _) => null,
          ),
      ]);
      var changed = false;
      for (var i = 0; i < batch.length; i++) {
        final key = batch[i];
        final answer = answers[i];
        if (answer == null ||
            !answer.known ||
            (_epochs[key] ?? 0) != epochs[key] ||
            !_asked.contains(key)) {
          continue;
        }
        changed =
            changed || !identical(_pets[key], answer.pet) || _known.add(key);
        _known.add(key);
        if (answer.pet == null) {
          _pets.remove(key);
        } else {
          _pets[key] = answer.pet!;
        }
      }
      if (changed) notifyListeners();
      for (final key in batch) {
        if (_asked.contains(key)) _queue.add(key);
      }
      _pump();
    });
  }

  void _pump() {
    final read = loader;
    if (read == null) return;
    while (_loading < 2 && _queue.isNotEmpty) {
      final key = _queue.removeFirst();
      final epoch = _epochs[key] ?? 0;
      _readStartedAt[key] = ++_tick;
      _loading++;
      unawaited(() async {
        try {
          final answer = await read(key.$1, key.$2);
          if ((_epochs[key] ?? 0) == epoch &&
              _asked.contains(key) &&
              answer.known) {
            publish(key.$1, key.$2, answer.pet);
          }
        } catch (_) {
          // Cosmetic reads fail to the identity already known.
        } finally {
          // Settled: whatever could be read has been; a surface waiting for
          // it stops waiting (a profile whose answer could not be read draws
          // as one with no pet).
          if (_known.add(key)) notifyListeners();
          if ((_epochs[key] ?? 0) == epoch) _readStartedAt.remove(key);
          _loading--;
          _pump();
        }
      }());
    }
  }

  /// A profile's identity may have changed (it was edited, the server said
  /// so): every profile of [connection] already asked about is read again.
  void refresh(String connection) {
    for (final key in _asked.where((key) => key.$1 == connection).toList()) {
      _epochs[key] = (_epochs[key] ?? 0) + 1;
      _queue.add(key);
    }
    _pump();
  }

  /// A profile's identity, as just read. [pet] null means it has none.
  void publish(String connection, String name, Companion? pet) {
    final key = (connection, owner(name));
    final changed = !identical(_pets[key], pet) || !_known.contains(key);
    _known.add(key);
    if (pet == null) {
      _pets.remove(key);
    } else {
      _pets[key] = pet;
    }
    if (changed) notifyListeners();
  }

  /// The app is going away: no more reads, and nothing stays published.
  void detach() {
    _asked.clear();
    _queue.clear();
    _cacheBatch.clear();
    _epochs.clear();
    _leftAt.clear();
    _readStartedAt.clear();
    loader = null;
    cacheReader = null;
    connectionId = null;
  }

  @visibleForTesting
  void reset() {
    _pets.clear();
    _known.clear();
    detach();
  }
}

/// One priority on every profile surface: its own pet, then its image,
/// then its configured face. Desktop's shape backfill is never a photo.
({ProfileIdentityKind kind, Companion? pet}) profileIdentityFor({
  required String profileName,
  String? connectionId,
  AgentProfile? profile,
  bool? hasAvatar,
  String? imageKind,
  String? shape,
}) {
  final pet = ProfileIdentities.instance.pet(connectionId, profileName);
  if (pet != null && pet.isValid) {
    return (kind: ProfileIdentityKind.pet, pet: pet);
  }
  final image =
      profile?.botPaintsPhoto ??
      ((hasAvatar ?? false) &&
          imageKind != 'shape' &&
          (imageKind == 'photo' || shape == null));
  return (
    kind: image ? ProfileIdentityKind.image : ProfileIdentityKind.face,
    pet: null,
  );
}
