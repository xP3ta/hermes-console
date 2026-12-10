import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/connection.dart';
import 'app_lock_sensitive_read_fence.dart';
import 'cold_start_store.dart';

/// How one screen keeps its last read: a fixed name and its JSON form.
@immutable
final class ScreenSnapshotKind<T> {
  const ScreenSnapshotKind(
    this.name, {
    required this.encode,
    required this.decode,
    this.maxBytes = ColdStartStore.maxScreenBytes,
  });

  /// Lowercase word (`projects`, `git_changes`): part of the stored key.
  final String name;

  /// What the screen shows, as plain JSON; never a credential.
  final Object? Function(T value) encode;

  /// Back to what the screen shows; null (or a throw) when it cannot.
  final T? Function(Object? json) decode;

  /// A read encoded bigger than this is not kept.
  final int maxBytes;
}

/// Lo último que leyó cada pantalla, para pintarlo al abrirla, también la
/// primera vez tras arrancar, y refrescar detrás (el propietario, 8 dic: «deberías
/// abrir todo al toque»). Es el mismo almacén sellado de la lista de
/// Conversaciones ([ColdStartStore]): en este teléfono, cifrado, por
/// instancia y perfil, con tope por pantalla y en total, y lo borra
/// Ajustes › Caché como la lista.
///
/// The app sets [store] at launch; without one (tests that do not, a
/// background engine) nothing is kept or painted.
abstract final class ScreenSnapshots {
  static ColdStartStore? store;

  /// The server a connection reads now: another address, Dashboard or
  /// access level under the same saved connection is another endpoint,
  /// whose snapshot is never painted. Hashed: no address is stored.
  static String endpointOf(SavedConnection connection) => sha256
      .convert(
        utf8.encode(
          '${connection.baseUrl}|${connection.effectiveDashboardUrl}|'
          '${connection.readOnly}',
        ),
      )
      .toString();

  /// Nothing private is painted or read while App Lock is closed.
  static bool get _disclosable => AppLockSensitiveReadFence.current.isCurrent;

  /// The snapshot this process already holds, decoded now (no storage
  /// access): what a screen's first frame paints.
  static T? peek<T>(
    ScreenSnapshotKind<T> kind,
    SavedConnection connection,
    String profile, {
    String scope = '',
  }) {
    final store = ScreenSnapshots.store;
    if (store == null || !_disclosable) return null;
    return _decode(
      kind,
      store.peekScreen(
        kind.name,
        connectionId: connection.id,
        profile: profile,
        scope: scope,
        endpoint: endpointOf(connection),
      ),
    );
  }

  /// [peek] reading the storage when this process has not yet.
  static Future<T?> load<T>(
    ScreenSnapshotKind<T> kind,
    SavedConnection connection,
    String profile, {
    String scope = '',
  }) async {
    final store = ScreenSnapshots.store;
    if (store == null || !_disclosable) return null;
    final ticket = AppLockSensitiveReadFence.capture();
    try {
      final json = await store.loadScreen(
        kind.name,
        connectionId: connection.id,
        profile: profile,
        scope: scope,
        endpoint: endpointOf(connection),
      );
      if (!ticket.isCurrent) return null;
      return _decode(kind, json);
    } catch (error) {
      debugPrint('[pantallas] snapshot not read (${error.runtimeType})');
      return null;
    }
  }

  /// Keeps [value] as the last read of this screen, connection and profile.
  static void save<T>(
    ScreenSnapshotKind<T> kind,
    SavedConnection connection,
    String profile,
    T value, {
    String scope = '',
  }) {
    final store = ScreenSnapshots.store;
    if (store == null) return;
    final Object? json;
    try {
      json = kind.encode(value);
    } catch (error) {
      debugPrint('[pantallas] snapshot not encoded (${error.runtimeType})');
      return;
    }
    unawaited(
      store
          .saveScreen(
            kind.name,
            connectionId: connection.id,
            profile: profile,
            scope: scope,
            endpoint: endpointOf(connection),
            data: json,
            maxBytes: kind.maxBytes,
          )
          .then<void>(
            (_) {},
            onError: (Object error) => debugPrint(
              '[pantallas] snapshot not saved (${error.runtimeType})',
            ),
          ),
    );
  }

  static T? _decode<T>(ScreenSnapshotKind<T> kind, Object? json) {
    if (json == null) return null;
    try {
      return kind.decode(json);
    } catch (_) {
      return null;
    }
  }
}
