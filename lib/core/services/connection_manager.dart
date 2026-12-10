import 'bot_mention_roster.dart';
import 'bot_roster_store.dart';
// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'origin_bound_http_client.dart';
import 'transcript_rehydrate_cost.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'mobile_oauth.dart';
import 'native_session_store.dart';
import '../models/agent_profile.dart';
import '../models/capability_matrix.dart';
import '../models/connection.dart';
import '../models/cron_job.dart';
import '../models/core_read.dart';
import '../utils/transport_privacy.dart';
import '../utils/vpn_interface.dart';
import '../models/memory_info.dart';
import '../models/model_active_info.dart';
import '../models/model_provider.dart';
import '../config/flavor.dart';
import '../models/moa_config.dart';
import '../models/session.dart';
import 'chat_draft_store.dart';
import 'local_transcript_store.dart';
import 'mission_bot_chat_store.dart';
import 'secure_storage.dart';
import 'session_repository.dart' show deleteDashboardSession;
import 'server_restart_signal.dart';
import 'ssh_gateway_connector.dart';
import 'ssh_gateway_transport.dart';
import 'turn_outbox_store.dart';
import '../utils/byte_bounded_lru_cache.dart';

// Re-export for convenience
export '../models/capability_matrix.dart';
export '../models/connection.dart';
export '../models/memory_info.dart';
export '../models/model_active_info.dart';
export '../models/model_provider.dart';
export '../models/session.dart';

typedef DashboardClientFactory =
    DashboardClient Function(SavedConnection connection);
typedef ClearCancelledTurnsForConnection = Future<int> Function(String id);

@visibleForTesting
bool supportsKanbanTrackedCreateVersion(String? rawVersion) {
  final value = rawVersion?.trim() ?? '';
  final match = RegExp(
    r'(?:^|[^0-9])(\d+)\.(\d+)\.(\d+)(?:[^0-9]|$)',
  ).firstMatch(value);
  if (match == null) return false;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return false;

  bool atLeast(int expectedMajor, int expectedMinor, int expectedPatch) {
    if (major != expectedMajor) return major > expectedMajor;
    if (minor != expectedMinor) return minor > expectedMinor;
    return patch >= expectedPatch;
  }

  return major >= 2000 ? atLeast(2026, 5, 7) : atLeast(0, 13, 0);
}

class _ConnectionWillChangeNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

/// Frontera de una superficie de configuración concreta.
///
/// No representa la identidad de la conexión: solo permite que el editor que
/// consume `/api/config` cierre su cliente antes de que cambie su acceso.
class _ConfigAccessWillChangeNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

/// Manages saved remote connections.
///
/// Connection metadata (label, host, port) is stored in SharedPreferences.
/// API keys are stored exclusively in Android Keystore via [SecureStorage].
/// Use [ConnectionManager.create] to initialise; do not call the constructor
/// directly.
class ConnectionManager {
  static const String _key = 'saved_connections';
  static const Uuid _uuid = Uuid();

  /// Instancia que el usuario fija como predeterminada: la app arranca SIEMPRE
  /// con ella (ver [applyDefaultOnLaunch]). Distinta de [lastConnKey], que es la
  /// "activa" de la sesión actual y puede cambiarse en caliente sin alterar la
  /// predeterminada.
  static const String defaultConnKey = 'default_connection_id';

  /// Última instancia activa (la que el home lee para abrir/conectar). Se siembra
  /// desde la predeterminada en cada arranque en frío.
  static const String lastConnKey = 'last_connection_id';

  final SharedPreferences prefs;
  final SecureStorage _secure;
  final DashboardClientFactory _dashboardClientFactory;
  final ClearCancelledTurnsForConnection? _clearCancelledTurns;

  // In-memory cache populated by [_loadApiKeys]. Keeps getConnections() sync.
  final Map<String, String> _apiKeyCache = {};

  /// Perfil de agente activo por instancia (NOUS Profile Builder). `null`/vacío
  /// = perfil por defecto (sin scoping). Notifica para que Modelos/Skills y la
  /// cabecera reaccionen al cambio.
  final ValueNotifier<String?> activeProfile = ValueNotifier<String?>(null);

  /// Revisión del perfil guardado para cada instancia.
  ///
  /// [activeProfile] conserva el valor global heredado y por ello no notifica
  /// cuando dos instancias terminan usando el mismo nombre. Esta señal separada
  /// permite que consumidores ligados a una conexión concreta vuelvan a leer
  /// su scope aunque el valor global coincida.
  final Map<String, ValueNotifier<int>> _activeProfileRevisions = {};

  /// Revisión material aislada por instancia.
  final Map<String, ValueNotifier<int>> _connectionRevisions = {};

  /// Frontera síncrona previa a cambios que invalidan clientes autenticados.
  final Map<String, _ConnectionWillChangeNotifier> _connectionWillChange = {};

  /// Revisión aislada del acceso a `/api/config` que consume la tarjeta de
  /// autocompresión. Los probes de capacidades no son cambios de identidad de
  /// la conexión y nunca deben rearmar chats, outbox ni ownership de turnos.
  final Map<String, ValueNotifier<int>> _configAccessRevisions = {};

  /// Frontera previa a una transición material de configRead/configWrite.
  final Map<String, _ConfigAccessWillChangeNotifier> _configAccessWillChange =
      {};
  bool _disposed = false;

  /// Id de la instancia activa. Cambia al activar otra instancia desde cualquier
  /// pantalla; el home (y quien escuche) se entera al instante sin reiniciar la
  /// app. Antes, activar una instancia fuera del drawer del home dejaba el home
  /// con la instancia anterior hasta salir y volver a entrar.
  final ValueNotifier<String?> activeConnectionId = ValueNotifier<String?>(
    null,
  );

  /// Revisión monotónica de la configuración material de instancias.
  ///
  /// A diferencia de [activeConnectionId], también cambia al editar/borrar una
  /// instancia o rotar credenciales. Los consumidores de background usan solo
  /// esta señal; los secretos nunca se proyectan en el notifier ni en prefs.
  final ValueNotifier<int> connectionsRevision = ValueNotifier<int>(0);

  ConnectionManager._(
    this.prefs,
    this._secure, {
    DashboardClientFactory? dashboardClientFactory,
    ClearCancelledTurnsForConnection? clearCancelledTurns,
  }) : _dashboardClientFactory = dashboardClientFactory ?? DashboardClient.lazy,
       _clearCancelledTurns = clearCancelledTurns;

  static String _activeProfileKey(String connId) => 'active_profile_$connId';

  /// Perfil activo guardado para [connId] (vacío = por defecto).
  String activeProfileFor(String connId) =>
      prefs.getString(_activeProfileKey(connId)) ?? '';

  static String _explicitDefaultKey(String connId) =>
      'active_profile_default_$connId';

  /// The profile a credential write for [connId] names: the selected one,
  /// `default` once the user picked the default profile themselves, and
  /// empty while nothing was ever picked. An empty answer must travel as an
  /// unnamed request, which the server resolves to the profile it was
  /// launched for; naming `default` there reaches the installation root even
  /// on a Dashboard that serves a named profile (Desktop
  /// `store/settings-scope.ts` `$settingsRequestProfile`).
  String credentialProfileFor(String connId) {
    final selected = activeProfileFor(connId).trim();
    if (selected.isNotEmpty) return selected;
    return prefs.getBool(_explicitDefaultKey(connId)) == true ? 'default' : '';
  }

  void _ensureNotDisposed() {
    if (_disposed) throw StateError('ConnectionManager has been disposed');
  }

  ValueNotifier<int> _activeProfileRevisionNotifierFor(String connId) {
    _ensureNotDisposed();
    return _activeProfileRevisions.putIfAbsent(
      connId,
      () => ValueNotifier<int>(0),
    );
  }

  /// Señal monotónica del perfil de [connId].
  ValueListenable<int> activeProfileRevisionFor(String connId) =>
      _activeProfileRevisionNotifierFor(connId);

  ValueNotifier<int> _connectionRevisionNotifierFor(String connId) {
    _ensureNotDisposed();
    return _connectionRevisions.putIfAbsent(
      connId,
      () => ValueNotifier<int>(0),
    );
  }

  /// Señal monotónica de cambios de metadatos o credenciales de [connId].
  ValueListenable<int> connectionRevisionFor(String connId) =>
      _connectionRevisionNotifierFor(connId);

  _ConnectionWillChangeNotifier _connectionWillChangeNotifierFor(
    String connId,
  ) {
    _ensureNotDisposed();
    return _connectionWillChange.putIfAbsent(
      connId,
      _ConnectionWillChangeNotifier.new,
    );
  }

  Listenable connectionWillChangeFor(String connId) =>
      _connectionWillChangeNotifierFor(connId);

  void _publishConnectionWillChange(String connId) {
    PrivateRenderCaches.forgetConnection(connId);
    _connectionWillChangeNotifierFor(connId).emit();
  }

  void _publishConnectionRevision(String connId) {
    final revision = _connectionRevisionNotifierFor(connId);
    revision.value += 1;
  }

  ValueNotifier<int> _configAccessRevisionNotifierFor(String connId) {
    _ensureNotDisposed();
    return _configAccessRevisions.putIfAbsent(
      connId,
      () => ValueNotifier<int>(0),
    );
  }

  /// Revisión monotónica exclusiva de cambios de configRead/configWrite.
  ///
  /// Los consumidores deben reconstruir solo la superficie de Ajustes que
  /// usa `/api/config`; no es una señal para ciclo de vida de chats.
  ValueListenable<int> configAccessRevisionFor(String connId) =>
      _configAccessRevisionNotifierFor(connId);

  _ConfigAccessWillChangeNotifier _configAccessWillChangeNotifierFor(
    String connId,
  ) {
    _ensureNotDisposed();
    return _configAccessWillChange.putIfAbsent(
      connId,
      _ConfigAccessWillChangeNotifier.new,
    );
  }

  /// Se emite antes de persistir un cambio material de acceso a `/api/config`.
  Listenable configAccessWillChangeFor(String connId) =>
      _configAccessWillChangeNotifierFor(connId);

  void _publishConfigAccessWillChange(String connId) {
    _configAccessWillChangeNotifierFor(connId).emit();
  }

  void _publishConfigAccessRevision(String connId) {
    final revision = _configAccessRevisionNotifierFor(connId);
    revision.value += 1;
  }

  void _disposeConnectionNotifiers(String connId) {
    _activeProfileRevisions.remove(connId)?.dispose();
    _connectionRevisions.remove(connId)?.dispose();
    _connectionWillChange.remove(connId)?.dispose();
    _configAccessRevisions.remove(connId)?.dispose();
    _configAccessWillChange.remove(connId)?.dispose();
  }

  /// Fija el perfil activo de [connId]. Pasa vacío/`default` para volver al
  /// home por defecto.
  Future<void> setActiveProfile(String connId, String profile) async {
    final normalized = (profile == 'default') ? '' : profile;
    final previous = activeProfileFor(connId);
    final changed = previous != normalized;
    if (changed) _publishConnectionWillChange(connId);
    if (normalized.isEmpty) {
      await prefs.remove(_activeProfileKey(connId));
    } else {
      await prefs.setString(_activeProfileKey(connId), normalized);
    }
    // Only a literal `default` is the user's own pick of the default
    // profile; an empty name is "no selection".
    if (profile.trim() == 'default') {
      await prefs.setBool(_explicitDefaultKey(connId), true);
    } else {
      await prefs.remove(_explicitDefaultKey(connId));
    }
    if (changed) {
      PrivateRenderCaches.clearAll();
      final revision = _activeProfileRevisionNotifierFor(connId);
      revision.value += 1;
    }
    activeProfile.value = normalized.isEmpty ? null : normalized;
  }

  /// Deletes the cron job linked to a session through the Dashboard
  /// (`DELETE /api/cron/jobs/{id}?profile=`), the same route Desktop uses
  /// (`apps/desktop/src/api/cron.ts`). The Mobile Bridge is no longer
  /// consulted. Never rotates or reconfigures credentials.
  Future<void> deleteLinkedCronJob(
    SavedConnection connection,
    String jobId, {
    String? profile,
  }) async {
    // Validate before building any client.
    final id = validateCronJobId(jobId);
    final scopedProfile = validateCronProfile(profile);
    final dashboard = _dashboardClientFactory(connection);
    try {
      await dashboard.deleteCronJob(id, profile: scopedProfile);
    } finally {
      dashboard.close();
    }
  }

  /// Id de la instancia predeterminada, o `null` si no hay ninguna fijada o la
  /// que estaba fijada ya no existe.
  String? get defaultConnectionId {
    final id = prefs.getString(defaultConnKey);
    if (id == null || id.isEmpty) return null;
    final exists =
        (prefs.getStringList(_key) ?? const []).isNotEmpty &&
        getConnections().any((c) => c.id == id);
    return exists ? id : null;
  }

  /// Fija (o limpia con `null`) la instancia predeterminada.
  Future<void> setDefaultConnection(String? id) async {
    if (id == null || id.isEmpty) {
      await prefs.remove(defaultConnKey);
    } else {
      await prefs.setString(defaultConnKey, id);
    }
  }

  /// Fija la instancia activa de la sesión ([lastConnKey]) y notifica a los
  /// oyentes ([activeConnectionId]) para que se refresquen al instante. Usar
  /// esto en lugar de escribir `lastConnKey` a mano, para que el cambio se
  /// propague aunque se haga desde fuera del home.
  Future<void> setActiveConnection(String id) async {
    if (id.isEmpty) return;
    final previous = activeConnectionId.value ?? prefs.getString(lastConnKey);
    if (previous != null && previous.isNotEmpty && previous != id) {
      _publishConnectionWillChange(previous);
    }
    await prefs.setString(lastConnKey, id);
    activeConnectionId.value = id;
  }

  /// Id de la instancia activa, resuelto siempre igual: el valor vivo de
  /// [activeConnectionId] si sigue existiendo, si no la última usada
  /// ([lastConnKey]) si es válida, si no la predeterminada, si no la única
  /// conexión guardada. `null` solo si no hay conexiones o hay varias y nada
  /// indica cuál. Usar esto en lugar de leer `activeConnectionId.value` a
  /// pelo: ese notifier puede estar vacío aunque la app esté conectada (una
  /// sola instancia que nunca se marcó como predeterminada).
  String? resolveActiveConnectionId() {
    final connections = getConnections();
    if (connections.isEmpty) return null;
    bool exists(String? id) =>
        id != null && id.isNotEmpty && connections.any((c) => c.id == id);
    final live = activeConnectionId.value;
    if (exists(live)) return live;
    final last = prefs.getString(lastConnKey);
    if (exists(last)) return last;
    final preferred = defaultConnectionId;
    if (preferred != null) return preferred;
    return connections.length == 1 ? connections.single.id : null;
  }

  /// La conexión de [resolveActiveConnectionId], o `null`.
  SavedConnection? resolveActiveConnection() {
    final id = resolveActiveConnectionId();
    if (id == null) return null;
    for (final c in getConnections()) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Siembra la instancia activa con la predeterminada en el arranque en frío.
  /// Llamar una sola vez en `main()` antes de construir la app: así el home abre
  /// con la predeterminada, pero el cambio de instancia en caliente (que escribe
  /// [lastConnKey]) sigue respetándose durante la sesión.
  Future<void> applyDefaultOnLaunch() async {
    final defId = defaultConnectionId;
    if (defId != null) {
      await prefs.setString(lastConnKey, defId);
      // Siembra el notifier: sin esto arranca en null y las pantallas que
      // resuelven la instancia activa escuchándolo (Ajustes, home) no tienen
      // valor hasta el primer cambio manual (spec 028).
      activeConnectionId.value = defId;
    }
  }

  /// Async factory. Initialises storage and migrates any plaintext API keys
  /// still present in SharedPreferences into Android Keystore.
  static Future<ConnectionManager> create(
    SharedPreferences prefs, {
    DashboardClientFactory? dashboardClientFactory,
    ClearCancelledTurnsForConnection? clearCancelledTurns,
  }) async {
    final manager = ConnectionManager._(
      prefs,
      SecureStorage(),
      dashboardClientFactory: dashboardClientFactory,
      clearCancelledTurns: clearCancelledTurns,
    );
    await manager._loadApiKeys();
    // Siembra el notifier con la instancia que se resolvería (última usada,
    // predeterminada o la única): sin esto arrancaba en null salvo con una
    // predeterminada y las pantallas que lo leen creían no tener conexión.
    manager.activeConnectionId.value = manager.resolveActiveConnectionId();
    // Cold start: every screen sees the last known bot roster until its
    // first live read lands.
    BotRosterRegistry.shared.attachPersistence(prefs, manager.getConnections());
    // Poda silenciosa de datos huérfanos de instancias borradas (no toca nada
    // de las conexiones vivas ni ajustes globales). Falla suave.
    try {
      await manager.pruneOrphanData();
    } catch (e) {
      debugPrint('[connection] excepción silenciada (se ignora sin más): $e');
    }
    return manager;
  }

  Future<void> _loadApiKeys() async {
    final jsonList = prefs.getStringList(_key) ?? [];
    var needsResave = false;
    final validConnections = <SavedConnection>[];
    final keystoreLoads = <Future<void>>[];

    for (final j in jsonList) {
      final Map<String, dynamic> map;
      final SavedConnection conn;
      try {
        map = jsonDecode(j) as Map<String, dynamic>;
        final storedKind = (map['kind'] as String?)?.trim();
        final isLegacyLocalKind =
            storedKind == null ||
            storedKind.isEmpty ||
            storedKind == InstanceKind.localhost.name;
        if (map['ssh_gateway'] != true &&
            map['host'] == '127.0.0.1' &&
            (map['port'] as num?)?.toInt() == 8642 &&
            isLegacyLocalKind) {
          map['port'] = 9119;
          map['dashboard_url'] = 'http://127.0.0.1:9119';
          needsResave = true;
        }
        conn = SavedConnection.fromMap(map);
      } catch (error) {
        // FormatException can include the original JSON, including a legacy
        // plaintext key. Never log its source or exception message.
        debugPrint('[connection] invalid metadata (${error.runtimeType})');
        needsResave = true;
        continue;
      }
      final plainKey = (map['api_key'] as String?) ?? '';
      if (plainKey.isNotEmpty) needsResave = true;
      validConnections.add(conn);
      keystoreLoads.add(() async {
        if (plainKey.isNotEmpty) {
          await _secure.writeApiKey(conn.id, plainKey);
          _apiKeyCache[conn.id] = plainKey;
        } else {
          final stored = await _secure.readApiKey(conn.id);
          if (stored != null && stored.isNotEmpty) {
            _apiKeyCache[conn.id] = stored;
          }
        }
      }());
    }
    // Keystore round trips run concurrently; every one settles before the
    // first failure is rethrown. Storage failures are not corrupt metadata:
    // abort initialization before rewriting prefs or pruning anything, so a
    // migration never removes the only remaining copy of a key when the
    // Keystore write failed.
    await Future.wait(keystoreLoads);
    if (needsResave) await _saveAll(validConnections);
  }

  /// Returns connections with API keys injected from the in-memory cache.
  List<SavedConnection> getConnections() {
    final jsonList = prefs.getStringList(_key) ?? [];
    return jsonList.map((j) {
      final conn = SavedConnection.fromMap(
        jsonDecode(j) as Map<String, dynamic>,
      );
      final cachedKey = _apiKeyCache[conn.id];
      if (cachedKey != null && cachedKey.isNotEmpty) {
        // copyWith preserva todos los campos (incluido onDeviceLoopback) al
        // inyectar la API key cacheada — reconstruir a mano olvidaría campos.
        return conn.copyWith(apiKey: cachedKey);
      }
      return conn;
    }).toList();
  }

  /// Busca una instancia guardada que apunta al mismo endpoint de Gateway.
  /// La credencial no forma parte de la identidad: un QR puede traer un token
  /// rotado para el mismo servidor y debe ofrecer actualizarlo, no duplicarlo.
  SavedConnection? findConnectionByEndpoint({
    required String host,
    required int port,
    required bool useHttps,
    String? excludingId,
  }) {
    String canonicalHost(String value) {
      final normalized = value.trim().toLowerCase();
      return normalized.endsWith('.')
          ? normalized.substring(0, normalized.length - 1)
          : normalized;
    }

    final wantedHost = canonicalHost(host);
    for (final connection in getConnections()) {
      if (connection.id == excludingId || connection.sshGateway) continue;
      if (canonicalHost(connection.host) == wantedHost &&
          connection.port == port &&
          connection.useHttps == useHttps) {
        return connection;
      }
    }
    return null;
  }

  /// The one Gateway-era connection (a key, or port 8642 with no Dashboard)
  /// whose host is [host]; null when none or several match.
  SavedConnection? findGatewayEraByHost(String host) {
    final wanted = host.trim().toLowerCase();
    final found = getConnections().where(
      (c) =>
          !c.sshGateway &&
          c.host.trim().toLowerCase() == wanted &&
          (c.apiKey.trim().isNotEmpty ||
              (c.port == 8642 && (c.dashboardUrl ?? '').trim().isEmpty)),
    );
    return found.length == 1 ? found.first : null;
  }

  /// Forgets the Gateway key of [id] on this phone (the server is untouched).
  Future<void> dropGatewayKey(String id) async {
    await _secure.deleteApiKey(id);
    _apiKeyCache.remove(id);
  }

  Future<void> saveConnection(
    String label,
    String host,
    int port,
    String apiKey, {
    InstanceKind? kind,
    bool readOnly = false,
  }) async {
    final normalized = SavedConnection.normalizeHostAndPort(host, port);
    final conn = SavedConnection(
      id: _uuid.v4(),
      label: label,
      host: normalized.host,
      port: normalized.port,
      apiKey: apiKey,
      useHttps: normalized.useHttps,
      readOnly: readOnly,
      kind: kind ?? inferInstanceKind(normalized.host),
    );
    await _secure.writeApiKey(conn.id, apiKey);
    _apiKeyCache[conn.id] = apiKey;
    final current = getConnections();
    current.insert(0, conn);
    await _saveAll(current, changedConnectionId: conn.id);
  }

  Future<void> updateApiKey(String connId, String apiKey) async {
    if (apiKey.trim().isEmpty) return;
    _publishConnectionWillChange(connId);
    await _secure.writeApiKey(connId, apiKey);
    _apiKeyCache[connId] = apiKey;
    // SharedPrefs metadata does not include api_key — no update needed there
    _publishConnectionRevision(connId);
    connectionsRevision.value += 1;
  }

  /// Updates the metadata (label, host, port, kind) of an existing connection.
  /// The API key is only updated when [apiKey] is non-null and non-empty.
  Future<void> updateConnection(
    String id, {
    required String label,
    required String host,
    required int port,
    required bool useHttps,
    required InstanceKind kind,
    String? apiKey,
    bool? readOnly,
  }) async {
    final current = getConnections();
    final idx = current.indexWhere((c) => c.id == id);
    if (idx == -1) return;
    final existing = current[idx];
    final nextApiKey = apiKey != null && apiKey.trim().isNotEmpty
        ? apiKey
        : existing.apiKey;
    final updated = existing.copyWith(
      label: label,
      host: host,
      port: port,
      apiKey: nextApiKey,
      useHttps: useHttps,
      readOnly: readOnly ?? existing.readOnly,
      onDeviceLoopback: existing.onDeviceLoopback,
      kind: kind,
    );
    final metadataChanged = !_samePersistedConnection(existing, updated);
    final apiKeyChanged =
        apiKey != null && apiKey.trim().isNotEmpty && apiKey != existing.apiKey;
    if (!metadataChanged && !apiKeyChanged) return;
    BotMentionRoster.shared.remove(id);

    // La tarjeta de Ajustes puede tener un debounce pendiente. La frontera se
    // publica antes de tocar Keystore o prefs para que nunca use el cliente
    // autenticado que corresponde a los metadatos anteriores.
    _publishConnectionWillChange(id);
    if (apiKeyChanged) {
      await _secure.writeApiKey(id, nextApiKey);
      _apiKeyCache[id] = nextApiKey;
    }
    if (!_sameGatewayEndpoint(existing, updated)) {
      await prefs.remove(_capsKey(id));
    }
    current[idx] = updated;
    await _saveAll(current, changedConnectionId: id);
  }

  /// Inserta o reemplaza una conexión completa (formato nuevo del editor de
  /// instancias). Los secretos van por separado: la API key del Gateway con
  /// [apiKey] y los del Dashboard con [setDashboardSecrets].
  Future<void> upsertConnection(SavedConnection conn) async {
    final current = getConnections();
    final idx = current.indexWhere((c) => c.id == conn.id);
    final existing = idx == -1 ? null : current[idx];
    final metadataChanged =
        existing != null && !_samePersistedConnection(existing, conn);
    final apiKeyChanged =
        existing != null &&
        conn.apiKey.trim().isNotEmpty &&
        conn.apiKey != existing.apiKey;
    if (existing != null && !metadataChanged && !apiKeyChanged) return;

    if (metadataChanged || apiKeyChanged) {
      // Debe ocurrir antes de cualquier await de Keystore: los cambios de
      // URL/auth/read-only no pueden dejar un PUT pendiente con el cliente
      // autenticado anterior.
      _publishConnectionWillChange(conn.id);
    }
    if (conn.apiKey.trim().isNotEmpty) {
      await _secure.writeApiKey(conn.id, conn.apiKey);
      _apiKeyCache[conn.id] = conn.apiKey;
    }
    if (idx == -1) {
      // Un id nuevo no puede heredar una matriz abandonada de otra instancia.
      await prefs.remove(_capsKey(conn.id));
      current.insert(0, conn);
    } else {
      if (!_sameGatewayEndpoint(current[idx], conn)) {
        await prefs.remove(_capsKey(conn.id));
      }
      current[idx] = conn;
    }
    await _saveAll(current, changedConnectionId: conn.id);
  }

  // ── Secretos del Dashboard (Keystore) ─────────────────────────────────

  Future<DashboardSecrets> getDashboardSecrets(String connId) {
    // Serialize reads too: a login must not observe a new username paired
    // with the old password while a save is between secure-storage writes.
    final reading = _dashboardAccessTail.then(
      (_) async => DashboardSecrets(
        sessionToken: await _secure.readDashboardSecret(connId, 'token'),
        username: await _secure.readDashboardSecret(connId, 'user'),
        password: await _secure.readDashboardSecret(connId, 'pass'),
      ),
    );
    _dashboardAccessTail = reading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return reading;
  }

  Future<void> _dashboardAccessTail = Future<void>.value();

  /// Sign-ins stored for [connId], counted in SharedPreferences, the store
  /// both isolates read (`BackgroundSignInWatch`).
  static String dashboardSignInsKey(String connId) =>
      '$_dashboardSignInsPrefix$connId';
  static const _dashboardSignInsPrefix = 'dashboard_sign_ins_';

  Future<void> setDashboardSecrets(
    String connId, {
    String? sessionToken,
    String? username,
    String? password,
  }) {
    final edits = <String, String>{
      if (sessionToken != null && sessionToken.trim().isNotEmpty)
        'token': sessionToken,
      if (username != null && username.trim().isNotEmpty) 'user': username,
      if (password != null && password.isNotEmpty) 'pass': password,
    };
    if (edits.isEmpty) return Future<void>.value();
    final replacesPassword =
        MobileOAuthSession.carriesRefresh(edits['token']) &&
        !edits.containsKey('user') &&
        !edits.containsKey('pass');
    // Fence pending authenticated writes synchronously, before queueing any
    // storage access (the settings debounce relies on this boundary).
    _publishConnectionWillChange(connId);
    // A login or manual token replaces the stored session: a renewal that
    // began earlier must not store or publish anything over it.
    if (edits.containsKey('token')) {
      NativeSessionCoordinator.instance.invalidate(connId);
    }
    final saving = _dashboardAccessTail.then((_) async {
      final previous = <String, String?>{};
      for (final field in edits.keys) {
        previous[field] = await _secure.readDashboardSecret(connId, field);
      }
      final written = <String>[];
      try {
        for (final edit in edits.entries) {
          written.add(edit.key);
          if (edit.key == 'token' &&
              MobileOAuthSession.carriesRefresh(edit.value)) {
            await _secure.writeDashboardSecretDurable(
              connId,
              edit.key,
              edit.value,
            );
          } else {
            await _secure.writeDashboardSecret(connId, edit.key, edit.value);
          }
        }
        // Browser sign-in that kept a refresh token: the v2 envelope must read
        // back intact before the typed password is dropped (write → verify →
        // delete; a failed write leaves the password where it was).
        if (replacesPassword &&
            await _secure.readDashboardSecret(connId, 'token') !=
                edits['token']) {
          throw StateError('Dashboard session envelope did not persist');
        }
      } catch (_) {
        var restored = true;
        for (final field in written.reversed) {
          try {
            final value = previous[field];
            if (value == null) {
              await _secure.deleteDashboardSecret(connId, field);
            } else {
              await _secure.writeDashboardSecret(connId, field, value);
            }
          } catch (_) {
            restored = false;
          }
        }
        // Invalidate readers even when the storage device rejected rollback.
        _publishConnectionRevision(connId);
        connectionsRevision.value += 1;
        if (!restored) throw StateError('Dashboard credential rollback failed');
        rethrow;
      }
      if (replacesPassword) {
        for (final field in const ['user', 'pass']) {
          try {
            await _secure.deleteDashboardSecret(connId, field);
          } catch (_) {
            // The session is saved and the mode is sessionToken: a stale
            // password is unused, so a failed delete must not fail the login.
          }
        }
      }
      // The foreground service has its own clients and epoch in another
      // isolate: it hears the sign-in through this count on its next tick.
      final signIns = dashboardSignInsKey(connId);
      try {
        await prefs.setInt(signIns, (prefs.getInt(signIns) ?? 0) + 1);
      } catch (_) {
        // Only the background listener reads it; the sign-in is stored.
      }
      // Stored: only now can a socket waiting on "sign in again" use the
      // new credential. The epoch moved once before the write (the fence
      // above); a dial in between read the old session, was refused from
      // memory and stopped again at that epoch, for good.
      DashboardClient.noteSignInStored(connId);
      _publishConnectionRevision(connId);
      connectionsRevision.value += 1;
    });
    _dashboardAccessTail = saving.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return saving;
  }

  // ── Matriz de capacidades (prefs, JSON por instancia) ─────────────────

  static String _capsKey(String connId) => 'capabilities_$connId';
  static const Duration _turnIdempotencyCapabilityTtl = Duration(hours: 24);

  static bool _sameGatewayEndpoint(
    SavedConnection previous,
    SavedConnection next,
  ) =>
      previous.sshGateway == next.sshGateway &&
      previous.host == next.host &&
      previous.port == next.port &&
      previous.useHttps == next.useHttps;

  static bool _samePersistedConnection(
    SavedConnection previous,
    SavedConnection next,
  ) => mapEquals(previous.toMap(), next.toMap());

  CapabilityMatrix loadCapabilities(String connId) {
    final raw = prefs.getString(_capsKey(connId));
    if (raw == null) return const CapabilityMatrix();
    try {
      return CapabilityMatrix.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      debugPrint(
        '[connection] excepción silenciada (se continúa sin propagar): $e',
      );
      return const CapabilityMatrix();
    }
  }

  Future<void> saveCapabilities(String connId, CapabilityMatrix matrix) async {
    final serialized = jsonEncode(matrix.toJson());
    if (prefs.getString(_capsKey(connId)) == serialized) return;
    final previous = loadCapabilities(connId);
    final configAccessChanged =
        previous.configRead != matrix.configRead ||
        previous.configWrite != matrix.configWrite;
    if (configAccessChanged) {
      // La tarjeta puede tener un debounce o un PUT en curso. Cerrarla antes
      // de persistir evita que escriba con permisos que ya no son válidos,
      // pero no propaga una falsa invalidación de URL/auth al chat.
      _publishConfigAccessWillChange(connId);
    }
    await prefs.setString(_capsKey(connId), serialized);
    if (configAccessChanged) {
      _publishConfigAccessRevision(connId);
    }
  }

  /// Marca streaming como confirmado tras el primer chat SSE exitoso.
  /// Estático porque ChatScreen no sostiene el manager.
  static Future<void> markStreamingSupported(String connId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _capsKey(connId);
    Map<String, dynamic> json;
    try {
      json = jsonDecode(prefs.getString(key) ?? '{}') as Map<String, dynamic>;
    } catch (e) {
      debugPrint('[connection] excepción silenciada (fallback: json = {}): $e');
      json = {};
    }
    if (json['streaming_supported'] == 'yes') return;
    json['streaming_supported'] = 'yes';
    await prefs.setString(key, jsonEncode(json));
  }

  /// Capability aditiva, autenticada y ligada al diagnóstico reciente.
  /// Ausente, inválida, inferida, futura u obsoleta se interpreta siempre como
  /// protocolo heredado, sin probes ni requests extra.
  static Future<bool> isTurnIdempotencySupported(String connId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_capsKey(connId));
      if (raw == null) return false;
      final matrix = CapabilityMatrix.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      if (matrix.turnIdempotency != CapState.yes ||
          !matrix.isServerSourced('turnIdempotency')) {
        return false;
      }
      final checkedAtMs = matrix.checkedAtMs;
      if (checkedAtMs == null) return false;
      final ageMs = DateTime.now().millisecondsSinceEpoch - checkedAtMs;
      return ageMs >= 0 &&
          ageMs <= _turnIdempotencyCapabilityTtl.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  /// Read-only compatibility evidence for Room worker task creation.
  ///
  /// A direct, server-sourced declaration wins. Older Hermes versions did not
  /// publish that field, so the documented fallback accepts the two audited
  /// release lineages that contain both `idempotency_key` and the returned
  /// authoritative task: Agent >= 0.13.0 or calendar release >= v2026.5.7.
  /// Missing/malformed evidence and explicit server `false` fail closed.
  static Future<bool> isKanbanTrackedCreateSupported(String connId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_capsKey(connId));
      if (raw == null) return false;
      final matrix = CapabilityMatrix.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      if (matrix.isServerSourced('kanbanTrackedCreate')) {
        return matrix.kanbanTrackedCreate == CapState.yes;
      }
      return supportsKanbanTrackedCreateVersion(matrix.gatewayVersion);
    } catch (_) {
      return false;
    }
  }

  /// Borra todas las API keys y secretos de Dashboard del Keystore sin tocar
  /// los metadatos de conexión. Tras esto, cada instancia pedirá la clave de
  /// nuevo.
  Future<void> wipeAllApiKeys() async {
    final connectionIds = getConnections().map((connection) => connection.id);
    for (final id in connectionIds) {
      _publishConnectionWillChange(id);
    }
    await _secure.clearAllConnectionSecrets();
    _apiKeyCache.clear();
    PrivateRenderCaches.clearAll();
    // Invalida clientes ya hidratados: pueden conservar tokens/cookies aunque
    // el Keystore se haya vaciado correctamente.
    for (final id in connectionIds) {
      _publishConnectionRevision(id);
    }
    connectionsRevision.value += 1;
  }

  // Prefijos de claves de SharedPreferences ligadas a UNA conexión (id UUID).
  // Sirven para limpiar todo lo de una instancia al borrarla y para podar
  // huérfanas de borrados antiguos al arrancar (evita basura tras updates del
  // APK, que conservan los datos a propósito).
  static const List<String> _connScopedPrefixes = [
    // HermesUpdateSession.prefsPrefix (a running server update).
    'hermes_update_session_v1.',
    'capabilities_',
    'active_profile_',
    'runs_',
    'approval_activity_',
    'approval_rules_',
    'archived_sessions_',
    'pinned_sessions_',
    'pinned_sync_',
    'hidden_sessions_',
    'hidden_rows_',
    'deleted_sessions_',
    'session_auto_titles_',
    'pr_scanned_ids_',
    'mission_control.organizations.v1.',
    'mission_control.rooms.v1.',
    'mission_control.bot_chat_pins.v1.',
    // ConsoleAgentsPluginSourceStore (the agents plugin's source, its commit
    // and the commit installed from here): `console_agents_plugin_<field>_`
    // and then the id, so each field is its own prefix. With only
    // `console_agents_plugin_` the id read was `<field>_<id>`, never a live
    // one, and every start removed them.
    'console_agents_plugin_source_',
    'console_agents_plugin_ref_',
    'console_agents_plugin_installed_',
    // CleartextNoticeMemory.keyPrefix (one-line plain-http note, seen once).
    'krh_http_seen_',
    _dashboardSignInsPrefix,
  ];
  static const List<String> _connScopedDoubleColon = [
    'memory_draft_ts::',
    'memory_draft::',
  ];
  // Preferencias de mascota con scope `<connId>.<profileId>`: el connId (UUID,
  // sin puntos) es el segmento tras el prefijo y antes del primer punto.
  static const List<String> _connScopedDottedPrefixes = [
    'companion.selected_slug.',
    'companion.identity.',
    'companion.enabled.',
    'companion.scale.',
    'companion.size_multiplier.',
    // PrefsHerdrAgentsStore: `hda.<hint|folders|kind>.<connId>`.
    'hda.hint.',
    'hda.folders.',
    'hda.kind.',
  ];

  /// Devuelve el id de conexión codificado en [key], o null si no es una clave
  /// con ámbito de conexión. Los ids son UUID (sin guiones bajos), así que la
  /// extracción es inequívoca.
  static String? _connIdOfKey(String key) {
    for (final p in _connScopedDoubleColon) {
      if (key.startsWith(p)) {
        final rest = key.substring(p.length);
        final i = rest.indexOf('::');
        return i >= 0 ? rest.substring(0, i) : rest;
      }
    }
    for (final p in _connScopedDottedPrefixes) {
      if (key.startsWith(p)) {
        final rest = key.substring(p.length);
        final i = rest.indexOf('.');
        return i >= 0 ? rest.substring(0, i) : rest;
      }
    }
    for (final p in _connScopedPrefixes) {
      if (key.startsWith(p)) return key.substring(p.length);
    }
    return null;
  }

  Future<void> _removeConnectionPrefs(String id) async {
    for (final k in prefs.getKeys().toList()) {
      if (_connIdOfKey(k) == id) await prefs.remove(k);
    }
  }

  /// Poda datos de SharedPreferences huérfanos: entradas con ámbito de conexión
  /// cuyo id ya no existe (instancias borradas en el pasado). Conserva intactas
  /// las conexiones vivas y todos los ajustes globales. Devuelve cuántas quitó.
  Future<int> pruneOrphanData() async {
    final valid = getConnections().map((c) => c.id).toSet();
    final orphans = prefs.getKeys().where((k) {
      final id = _connIdOfKey(k);
      return id != null && id.isNotEmpty && !valid.contains(id);
    }).toList();
    // Independent keys: issue the removals together instead of one platform
    // round trip per key on the startup path.
    await Future.wait(orphans.map(prefs.remove));
    return orphans.length;
  }

  Future<void> deleteConnection(String id) async {
    BotMentionRoster.shared.remove(id);
    _publishConnectionWillChange(id);
    PrivateRenderCaches.clearAll();
    // Cada authority local se limpia de forma independiente: un plugin dañado
    // no puede impedir que los demás stores olviden la conexión.
    Future<void> bestEffortCleanup(Future<void> Function() cleanup) async {
      try {
        await cleanup();
      } catch (error) {
        // Borrar la instancia no debe quedar bloqueado por un Keystore dañado.
        // No se registra contenido, ids ni detalles del plugin.
        debugPrint(
          '[connection] recovery cleanup failed (${error.runtimeType})',
        );
      }
    }

    await bestEffortCleanup(
      () async => ChatDraftStore(prefs).deleteForConnection(id),
    );
    await bestEffortCleanup(
      () async => TurnOutboxStore().deleteForConnection(id),
    );
    await bestEffortCleanup(
      () async => LocalTranscriptStore.deleteForConnection(id),
    );
    await bestEffortCleanup(
      () async => MissionBotChatStore(prefs).deleteForConnection(id),
    );
    // Credenciales (Keystore).
    if (getConnections().any((c) => c.id == id && c.sshGateway)) {
      SshGatewayConnector.current?.forget(id);
      await bestEffortCleanup(() => _secure.deleteSsh(id));
    }
    await _secure.deleteApiKey(id);
    NativeSessionCoordinator.instance.invalidate(id);
    await _secure.deleteDashboardSecrets(id);
    await _secure.deleteBridge(id);
    // Todos los datos con ámbito de esta conexión (caps, perfil activo, runs,
    // aprobaciones, sesiones archivadas/ocultas, borradores de memoria).
    await _removeConnectionPrefs(id);
    _apiKeyCache.remove(id);
    // Si era la predeterminada, deja de serlo (evita que [applyDefaultOnLaunch]
    // siembre un id muerto).
    if (prefs.getString(defaultConnKey) == id) {
      await prefs.remove(defaultConnKey);
    }
    final current = getConnections();
    current.removeWhere((c) => c.id == id);
    // A estas alturas ya no quedan credenciales capaces de hidratar la conexión.
    // Limpiar ahora evita retirar protección de un backend todavía utilizable.
    Object? cleanupError;
    try {
      await _clearCancelledTurns?.call(id);
    } catch (error) {
      cleanupError = error;
    }
    // La baja de la conexión se completa incluso si el cleanup quedó encolado.
    await _saveAll(current);
    _disposeConnectionNotifiers(id);
    if (cleanupError != null) {
      debugPrint(
        '[connection] cancelled-turn cleanup queued after delete: '
        '${cleanupError.runtimeType}',
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final notifier in _activeProfileRevisions.values) {
      notifier.dispose();
    }
    for (final notifier in _connectionRevisions.values) {
      notifier.dispose();
    }
    for (final notifier in _connectionWillChange.values) {
      notifier.dispose();
    }
    for (final notifier in _configAccessRevisions.values) {
      notifier.dispose();
    }
    for (final notifier in _configAccessWillChange.values) {
      notifier.dispose();
    }
    _activeProfileRevisions.clear();
    _connectionRevisions.clear();
    _connectionWillChange.clear();
    _configAccessRevisions.clear();
    _configAccessWillChange.clear();
    activeProfile.dispose();
    activeConnectionId.dispose();
    connectionsRevision.dispose();
  }

  Future<void> _saveAll(
    List<SavedConnection> list, {
    String? changedConnectionId,
  }) async {
    await prefs.setStringList(
      _key,
      list.map((c) => jsonEncode(c.toMap())).toList(),
    );
    for (final connection in list) {
      DashboardClient.noteAuthMode(connection.id, connection.dashboardAuthMode);
    }
    if (changedConnectionId != null) {
      _publishConnectionRevision(changedConnectionId);
    }
    connectionsRevision.value += 1;
  }
}

/// HTTP client for the Hermes Gateway API Server (port 8642).
///
/// Uses Bearer token auth. Same pattern as hermes-desktop.
/// Página de mensajes de `/api/sessions/{id}/messages` con la metadata
/// `pagination` que añade Hermes Agent 0.20. `messages` llega en orden
/// cronológico (más antiguo primero) aunque el `offset` se mida hacia atrás
/// desde el mensaje más reciente.
class SessionMessagesPage {
  final List<Map<String, dynamic>> messages;

  /// Número de filas que devolvió realmente el servidor antes de validar su
  /// forma. El cursor se calcula con este valor: omitir una fila malformada no
  /// puede desplazar la siguiente página ni hacer que una página llena parezca
  /// corta.
  final int rawMessageCount;

  /// `false` cuando al menos una fila de la respuesta no pudo proyectarse como
  /// mensaje. Esa página sigue siendo útil para avanzar el cursor, pero nunca
  /// demuestra por sí sola que el transcript esté completo.
  final bool messagesFullyParsed;

  /// `pagination.limit` de la respuesta. Es null tanto para un gateway legacy
  /// sin metadata como para metadata presente pero inválida; los dos casos se
  /// distinguen mediante [paginationProvided] y [paginationFullyParsed].
  final int? limit;

  /// `pagination.offset` de la respuesta (0 si no hay metadata válida).
  final int offset;

  /// Distingue un transcript legacy one-shot de una respuesta moderna que sí
  /// anunció `pagination`, aunque su contenido estuviera incompleto o corrupto.
  final bool paginationProvided;

  /// Solo es true si la metadata ausente es realmente legacy o si `limit`,
  /// `offset` y cualquier `returned` presente son enteros válidos (limit
  /// positivo; offset y returned no negativos).
  final bool paginationFullyParsed;

  /// Number of upstream rows consumed by this page. Unlike the visible list,
  /// this is safe to use as the next `latest` offset.
  final int returned;

  /// Tip selected by Hermes after resolving the requested stored session.
  final String? resolvedTipId;

  /// Honest limitations of this source; REST 8642 is tip-only and omits
  /// display_metadata even when every returned row parsed successfully.
  final Set<CoreReadCoverage> coverage;

  /// Authoritative lookahead evidence supplied by the transcript loader.
  /// Null means the page shape alone decides whether an older page may exist.
  final bool? hasEarlier;

  SessionMessagesPage({
    required this.messages,
    required Object? pagination,
    bool? paginationProvided,
    int? rawMessageCount,
    bool? messagesFullyParsed,
    this.resolvedTipId,
    this.coverage = const <CoreReadCoverage>{},
    this.hasEarlier,
  }) : rawMessageCount = rawMessageCount ?? messages.length,
       returned =
           _pageInt(pagination, 'returned') ??
           rawMessageCount ??
           messages.length,
       messagesFullyParsed =
           (messagesFullyParsed ?? true) &&
           (rawMessageCount == null || rawMessageCount == messages.length),
       paginationProvided = paginationProvided ?? pagination != null,
       paginationFullyParsed = _paginationFullyParsed(
         pagination,
         paginationProvided ?? pagination != null,
       ),
       limit =
           _paginationFullyParsed(
             pagination,
             paginationProvided ?? pagination != null,
           )
           ? _pageInt(pagination, 'limit')
           : null,
       offset =
           (paginationProvided ?? pagination != null) &&
               _paginationFullyParsed(
                 pagination,
                 paginationProvided ?? pagination != null,
               )
           ? _pageInt(pagination, 'offset')!
           : 0;

  factory SessionMessagesPage.fromRaw({
    required Object? rawMessages,
    required Object? pagination,
    bool? paginationProvided,
    int? requestedLimit,
    int? requestedOffset,
    String? resolvedTipId,
    Set<CoreReadCoverage> coverage = const <CoreReadCoverage>{},
  }) {
    if (rawMessages is! List) {
      throw const FormatException('Invalid session transcript page');
    }
    final messages = <Map<String, dynamic>>[];
    var fullyParsed = true;
    for (final rawMessage in rawMessages) {
      if (rawMessage is! Map) {
        fullyParsed = false;
        continue;
      }
      try {
        messages.add(Map<String, dynamic>.from(rawMessage));
      } on Object {
        fullyParsed = false;
      }
    }
    final returned = _pageInt(pagination, 'returned');
    final responseLimit = _pageInt(pagination, 'limit');
    final responseOffset = _pageInt(pagination, 'offset');
    final paginationConsistent =
        (returned == null || returned == rawMessages.length) &&
        (requestedLimit == null || responseLimit == requestedLimit) &&
        (requestedOffset == null || responseOffset == requestedOffset);
    return SessionMessagesPage(
      messages: List.unmodifiable(messages),
      pagination: paginationConsistent ? pagination : const <String, Object?>{},
      paginationProvided: paginationProvided,
      rawMessageCount: rawMessages.length,
      messagesFullyParsed: fullyParsed,
      resolvedTipId: resolvedTipId,
      coverage: Set<CoreReadCoverage>.unmodifiable(coverage),
    );
  }

  bool get hasPagination => paginationProvided && paginationFullyParsed;

  static bool _paginationFullyParsed(
    Object? pagination,
    bool paginationProvided,
  ) {
    if (!paginationProvided) return true;
    if (pagination is! Map) return false;
    final limit = _pageInt(pagination, 'limit');
    final offset = _pageInt(pagination, 'offset');
    final returned = _pageInt(pagination, 'returned');
    return limit != null &&
        limit > 0 &&
        offset != null &&
        (!pagination.containsKey('returned') || returned != null);
  }

  static int? _pageInt(Object? pagination, String key) {
    if (pagination is! Map) return null;
    final value = pagination[key];
    if (value is! int || value < 0) return null;
    return value;
  }
}

List<Map<String, dynamic>> _strictTranscriptMessages(Object? rawMessages) {
  if (rawMessages is! List) {
    throw const FormatException('Invalid session transcript');
  }
  final messages = <Map<String, dynamic>>[];
  for (final rawMessage in rawMessages) {
    if (rawMessage is! Map) {
      throw const FormatException('Invalid session transcript row');
    }
    try {
      messages.add(Map<String, dynamic>.from(rawMessage));
    } on Object {
      throw const FormatException('Invalid session transcript row');
    }
  }
  return List.unmodifiable(messages);
}

/// A transcript read passed its character cap ([ApiClient.getMessages]).
final class SessionTranscriptTooLargeException implements Exception {
  const SessionTranscriptTooLargeException();

  @override
  String toString() => 'SessionTranscriptTooLargeException';
}

class ApiClient {
  static const Duration _requestTimeout = Duration(seconds: 15);
  final OriginBoundHttpClient _http;
  final String baseUrl;
  final String _apiKey;
  final String? _connectionId;

  /// Dashboard that serves a named profile's session list (see
  /// [getSessions]). Owned: [close] closes it.
  final DashboardClient? _profileDashboard;

  // Keep the public parameter name `apiKey` while storing it privately.
  ApiClient({
    required String baseUrl,
    required String apiKey,
    String? connectionId,
    http.Client? httpClient,
    DashboardClient? profileDashboard,
  }) : _apiKey = apiKey,
       _connectionId = connectionId,
       _profileDashboard = profileDashboard,
       baseUrl = profileDashboard?.sshGateway == true
           ? baseUrl
           : TransportPrivacy.requireAllowed(
               baseUrl.endsWith('/')
                   ? baseUrl.substring(0, baseUrl.length - 1)
                   : baseUrl,
             ),
       _http = OriginBoundHttpClient(httpClient, _requestTimeout);

  /// A client for [connection] with its Dashboard attached, so the reads
  /// Desktop makes against the Dashboard (session list, detail, transcript,
  /// reachability) never go to the Gateway port.
  factory ApiClient.forConnection(
    SavedConnection connection, {
    http.Client? httpClient,
  }) => ApiClient(
    baseUrl: connection.baseUrl,
    apiKey: connection.apiKey,
    connectionId: connection.id,
    httpClient: httpClient,
    profileDashboard: DashboardClient.lazy(
      connection,
      httpClientOverride: httpClient,
    ),
  );

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_apiKey',
    'Content-Type': 'application/json',
  };

  /// Hermes selects a non-default runtime profile from the URL namespace.
  /// Empty/default preserve the historical unprefixed API surface.
  static String profileEndpoint(String endpoint, {String? profile}) { // U6c
    final owner = validateCronProfile(profile);
    if (owner == null) return endpoint;
    return 'p/${Uri.encodeComponent(owner)}/$endpoint'; // U6c
  }

  // ── Session listing ──────────────────────────────────────────────────

  /// Lista sesiones. El servidor pliega las continuaciones y los subagentes
  /// dentro de su padre, y el Dashboard los borra con él desde cualquier id
  /// de la cadena, así que ningún borrado necesita leerlos. `limit=200` evita
  /// el tope por defecto de 50 del servidor.
  ///
  /// [pageSize] and [enough] bound the walk for surfaces that only show the
  /// newest rows (Home, drawer): the read stops after the first page for
  /// which `enough(sessionsSoFar)` is true, or after [maxPages] pages. Without
  /// them every page is read, as the history cleanup requires.
  ///
  /// With a Dashboard attached ([profileDashboard]) every list is read from
  /// it, as Desktop does: `listSessions()` sends `/api/sessions` (plus
  /// `?profile=<name>` for a named profile) to the Dashboard. The API server's
  /// `/p/<name>/` mirror only accepts that profile's own `API_SERVER_KEY`
  /// and answers 401 when it has none, so the connection's key cannot read it.
  Future<List<Session>> getSessions({
    String? profile,
    int pageSize = 200,
    bool Function(List<Session> sessions)? enough,
    int? maxPages,
  }) async {
    var pagesRead = 0;
    final dashboard = _profileDashboard;
    final owner =
        dashboard?._explicitRestProfile(profile) ??
        validateCronProfile(profile);
    // The Dashboard caps `limit` at 100 (422 above it).
    final pageLimit = pageSize.clamp(1, dashboard == null ? 200 : 100);
    final endpoint = profileEndpoint('api/sessions', profile: owner); // U6c
    final sessions = <Session>[];
    final observed = <String>{};
    final pageSignatures = <String>{};
    int? positivePageInt(Object? value) =>
        value is int && value > 0 ? value : null;
    var offset = 0;

    while (true) {
      CoreReadException readFailure(int status) =>
          CoreReadException(switch (status) {
            401 => CoreReadErrorKind.auth,
            403 => CoreReadErrorKind.forbidden,
            404 when owner != null => CoreReadErrorKind.profileUnavailable,
            404 => CoreReadErrorKind.notFound,
            503 => CoreReadErrorKind.temporarilyUnavailable,
            _ => CoreReadErrorKind.malformed,
          }, statusCode: status);
      final Map<String, dynamic> data;
      if (dashboard != null) {
        // Desktop `listSessions(limit)`: one recent-first page per call.
        final query = Uri(
          queryParameters: {
            'limit': '$pageLimit',
            'offset': '$offset',
            'min_messages': '0',
            'archived': 'exclude',
            'order': 'recent',
            'profile': ?owner,
          },
        ).query;
        try {
          data = await dashboard.apiGet('sessions?$query');
        } on DashboardHttpException catch (error) {
          throw readFailure(error.statusCode);
        } on DashboardAuthException {
          if (owner != null) rethrow;
          throw readFailure(401);
        }
      } else {
        final query = <String, String>{
          'limit': '$pageLimit',
          'offset': '$offset',
        };
        final uri = Uri.parse(
          '$baseUrl/$endpoint', // U6c
        ).replace(queryParameters: query);
        final res = await _http
            .within(_requestTimeout)
            .get(uri, headers: _headers);
        if (res.statusCode != 200) throw readFailure(res.statusCode);
        data = jsonDecode(res.body) as Map<String, dynamic>;
      }
      final rawRows = dashboard != null ? data['sessions'] : data['data'];
      if (rawRows is! List) {
        throw const FormatException('Invalid Gateway session page');
      }
      final pagination = data['pagination'];
      final pageLimitPublished =
          positivePageInt(data['limit']) ??
          (pagination is Map ? positivePageInt(pagination['limit']) : null) ??
          pageLimit;
      final total = data['total'];
      final serverSaysMore = dashboard != null
          ? (total is int
                ? offset + rawRows.length < total
                : rawRows.length >= pageLimitPublished)
          : data['has_more'] == true ||
                (pagination is Map && pagination['has_more'] == true);
      // The Gateway derives `has_more` from the UNPINNED rows of the window
      // only, so pinned chats among the newest rows report `false` on a full
      // page and every older row (automation runs first) went unread. A full
      // page always asks for the next one; that page ends the listing.
      final hasMore =
          serverSaysMore ||
          (dashboard == null && rawRows.length >= pageLimitPublished);
      final signature = rawRows
          .map((row) => row is Map ? row['id']?.toString() ?? '' : '')
          .join('\u001f');
      if (serverSaysMore && !pageSignatures.add(signature)) {
        throw const CoreReadException(CoreReadErrorKind.paginationStalled);
      }

      var added = 0;
      for (final row in rawRows.whereType<Map>()) {
        final session = Session.fromJson(Map<String, dynamic>.from(row));
        final publishedOwner = session.profile?.trim();
        if (owner != null &&
            publishedOwner != null &&
            publishedOwner.isNotEmpty &&
            publishedOwner != owner) {
          throw const FormatException(
            'Gateway session owner conflicts with the requested profile',
          );
        }
        final scoped = owner != null && publishedOwner?.isNotEmpty != true
            ? session.copyWith(profile: owner)
            : session;
        if (scoped.id.startsWith('mob-aux-')) continue;
        final scopeOwner = Session.profileOwner(
          scoped.profile,
          fallback: owner,
        );
        if (observed.add('$scopeOwner\u001f${scoped.id}')) {
          sessions.add(scoped);
          added += 1;
        }
      }
      if (!hasMore) return sessions;
      pagesRead += 1;
      if (enough != null && enough(sessions)) return sessions;
      if (maxPages != null && pagesRead >= maxPages) return sessions;
      // An inferred extra page that brings nothing new (back-filled pins, a
      // repeated page) is the end of the listing, not a stalled server.
      if (added == 0 && !serverSaysMore) return sessions;
      if (added == 0 || pageLimitPublished <= 0) {
        throw const CoreReadException(CoreReadErrorKind.paginationStalled);
      }
      offset += pageLimitPublished;
    }
  }

  // ── Messages ─────────────────────────────────────────────────────────

  /// The whole transcript, oldest first. [maxJsonChars] bounds what is read:
  /// once the messages read so far encode to more characters than that, it
  /// stops with [SessionTranscriptTooLargeException] instead of paging on.
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    String? profile,
    int? maxJsonChars,
  }) async {
    const limit = 500;
    var offset = 0;
    var jsonChars = 0;
    final pagesNewestFirst = <List<Map<String, dynamic>>>[];
    final signatures = <String>{};
    while (true) {
      final page = maxJsonChars == null
          ? await getMessagesPage(
              sessionId,
              profile: profile,
              limit: limit,
              offset: offset,
            )
          : await _readMessagesPage(
              sessionId,
              profile: profile,
              limit: limit,
              offset: offset,
              maxBodyBytes: (maxJsonChars - jsonChars + 1) * _utf8BytesPerChar,
            );
      if (!page.messagesFullyParsed || !page.paginationFullyParsed) {
        throw const CoreReadException(CoreReadErrorKind.malformed);
      }
      if (maxJsonChars != null) {
        jsonChars += jsonEncode(page.messages).length;
        if (jsonChars > maxJsonChars) {
          throw const SessionTranscriptTooLargeException();
        }
      }
      pagesNewestFirst.add(page.messages);
      if (!page.paginationProvided) break;
      final responseLimit = page.limit;
      if (responseLimit == null || responseLimit != limit) {
        throw const CoreReadException(CoreReadErrorKind.malformed);
      }
      if (page.returned < responseLimit) break;
      if (page.returned <= 0) {
        throw const CoreReadException(CoreReadErrorKind.paginationStalled);
      }
      final signature = page.messages
          .map((row) => '${row['message_id'] ?? ''}\u001f${row['id'] ?? ''}')
          .join('\u001e');
      if (!signatures.add(signature)) {
        throw const CoreReadException(CoreReadErrorKind.paginationStalled);
      }
      offset += page.returned;
    }
    return List<Map<String, dynamic>>.unmodifiable([
      for (final page in pagesNewestFirst.reversed) ...page,
    ]);
  }

  /// UTF-8 needs at most this many bytes per character, so a body under
  /// `chars * _utf8BytesPerChar` bytes can still be under the character cap.
  static const int _utf8BytesPerChar = 4;

  /// GET that gives up as soon as the body passes [maxBytes], by the declared
  /// length or by what has arrived, without buffering the rest.
  Future<http.Response> _getBounded(Uri uri, int maxBytes) async {
    final request = http.Request('GET', uri)..headers.addAll(_headers);
    final streamed = await _http.send(request).timeout(_requestTimeout);
    // A body that is not read is let go, or it stays on its connection.
    if (streamed.statusCode != 200) {
      await streamed.stream.listen((_) {}).cancel();
      return http.Response('', streamed.statusCode);
    }
    final declared = streamed.contentLength;
    if (declared != null && declared > maxBytes) {
      await streamed.stream.listen((_) {}).cancel();
      throw const SessionTranscriptTooLargeException();
    }
    final bytes = <int>[];
    await for (final chunk in streamed.stream.timeout(_requestTimeout)) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        throw const SessionTranscriptTooLargeException();
      }
    }
    return http.Response.bytes(bytes, 200, headers: streamed.headers);
  }

  /// Una página del transcript con la semántica `order=latest` de Hermes
  /// Agent 0.20: [offset] se mide hacia atrás desde el mensaje MÁS reciente y
  /// la página llega en orden cronológico. Servidores antiguos ignoran los
  /// parámetros y devuelven el transcript entero sin metadata `pagination`;
  /// el llamador detecta ese caso con [SessionMessagesPage.hasPagination] y
  /// lo trata como historial completo.
  Future<SessionMessagesPage> getMessagesPage(
    String sessionId, {
    String? profile,
    int limit = 120,
    int offset = 0,
  }) => _readMessagesPage(
    sessionId,
    profile: profile,
    limit: limit,
    offset: offset,
  );

  Future<SessionMessagesPage> _readMessagesPage(
    String sessionId, {
    String? profile,
    required int limit,
    required int offset,
    int? maxBodyBytes,
  }) async {
    if (offset < 0) {
      throw const CoreReadException(CoreReadErrorKind.malformed);
    }
    final owner =
        _profileDashboard?._explicitRestProfile(profile) ??
        validateCronProfile(profile);
    final boundedLimit = limit.clamp(1, 500);
    final uri = Uri.parse(
      '$baseUrl/${profileEndpoint('api/sessions/${Uri.encodeComponent(sessionId)}/messages', profile: owner)}' // U6c
      '?limit=$boundedLimit&order=latest&offset=$offset'
      '&include_compacted=true',
    );
    CoreReadException failure(int status) => CoreReadException(switch (status) {
      400 => CoreReadErrorKind.malformed,
      401 => CoreReadErrorKind.auth,
      403 => CoreReadErrorKind.forbidden,
      404 when owner != null => CoreReadErrorKind.profileUnavailable,
      404 => CoreReadErrorKind.notFound,
      503 => CoreReadErrorKind.temporarilyUnavailable,
      _ => CoreReadErrorKind.temporarilyUnavailable,
    }, statusCode: status);
    final Map<String, dynamic> data;
    final dashboard = _profileDashboard;
    if (dashboard != null) {
      // Desktop `getSessionMessages`: the Dashboard serves every profile's
      // transcript, a named one selected by `?profile=`. A Dashboard-only
      // connection has no API server behind `/p/<profile>/`. A page holds
      // at most 500 rows, but the Dashboard inlines images, so a caller
      // with a byte budget still reads it bounded.
      final profileQuery = owner == null
          ? ''
          : '&${Uri(queryParameters: {'profile': owner}).query}';
      final endpoint =
          'sessions/${Uri.encodeComponent(sessionId)}/messages'
          '?limit=$boundedLimit&order=latest&offset=$offset'
          '&include_compacted=true$profileQuery';
      try {
        data = maxBodyBytes == null
            ? await dashboard.apiGet(endpoint)
            : await dashboard.apiGetBounded(endpoint, maxBytes: maxBodyBytes);
      } on DashboardHttpException catch (error) {
        throw failure(error.statusCode);
      } on DashboardAuthException {
        throw failure(401);
      }
    } else {
      final res = maxBodyBytes == null
          ? await _http.within(_requestTimeout).get(uri, headers: _headers)
          : await _getBounded(uri, maxBodyBytes);
      if (res.statusCode != 200) throw failure(res.statusCode);
      data = jsonDecode(res.body) as Map<String, dynamic>;
    }
    final resolved = data['session_id'];
    final rawMessages = data.containsKey('messages')
        ? data['messages']
        : data['data'];
    final compactedProjectionProven =
        resolved == sessionId &&
        data.containsKey('messages') &&
        rawMessages is List &&
        rawMessages.whereType<Map>().any((message) {
          final compacted = message['compacted'];
          final active = message['active'];
          return (compacted == true || compacted == 1) &&
              (active == false || active == 0);
        });
    return SessionMessagesPage.fromRaw(
      rawMessages: rawMessages,
      pagination: data['pagination'],
      paginationProvided: data.containsKey('pagination'),
      requestedLimit: boundedLimit,
      requestedOffset: offset,
      resolvedTipId: resolved is String && resolved.trim().isNotEmpty
          ? resolved.trim()
          : null,
      coverage: compactedProjectionProven
          ? const {CoreReadCoverage.full}
          : const {CoreReadCoverage.tipOnly, CoreReadCoverage.metadataPartial},
    );
  }

  // ── Health check ─────────────────────────────────────────────────────

  /// The health endpoint alone, for callers whose next request is itself an
  /// authenticated read (Home's paged session list): that read is the auth
  /// proof, so [healthCheck]'s extra `/api/sessions` fetch would only repeat
  /// it in series.
  Future<bool> healthReachable() async {
    final dashboard = _profileDashboard;
    if (dashboard != null) return _dashboardReachable(dashboard);
    try {
      final health = await _http
          .within(const Duration(seconds: 10))
          .get(Uri.parse('$baseUrl/health'), headers: _headers); // U6b
      return health.statusCode == 200;
    } catch (e) {
      debugPrint('[connection] excepción silenciada (se asume false): $e');
      return false;
    }
  }

  Future<bool> healthCheck() async {
    // The Dashboard's public `/api/status` is Desktop's liveness probe; the
    // list read that follows is the authentication proof.
    final dashboard = _profileDashboard;
    if (dashboard != null) return _dashboardReachable(dashboard);
    try {
      final health = await _http
          .within(const Duration(seconds: 10))
          .get(Uri.parse('$baseUrl/health'), headers: _headers); // U6b
      if (health.statusCode == 401 || health.statusCode == 403) return false;
      if (health.statusCode != 200) return false;
    } catch (e) {
      debugPrint('[connection] excepción silenciada (se asume false): $e');
      return false;
    }
    // The health endpoint may be intentionally public on some deployments. Confirm that
    // the saved API key can also reach an authenticated endpoint. Only an
    // answer refutes it: a timeout, reset or 408/429/5xx from a server that
    // just answered it is load, not an outage (#1215).
    try {
      final sessions = await _http
          .within(const Duration(seconds: 10))
          .get(Uri.parse('$baseUrl/api/sessions'), headers: _headers); // U6c
      final status = sessions.statusCode;
      return status == 200 || status == 408 || status == 429 || status >= 500;
    } on TimeoutException {
      return true;
    } on http.ClientException {
      return true;
    } on SocketException {
      return true;
    } catch (e) {
      debugPrint('[connection] excepción silenciada (se asume false): $e');
      return false;
    }
  }

  /// True when the Dashboard answered, even to refuse: a 401/403 means the
  /// server is there and the login is what is missing, never an outage.
  /// The probe carries no credentials ([DashboardClient.publicStatusCode]):
  /// a local login cooldown or token store is not an answer from the server.
  Future<bool> _dashboardReachable(DashboardClient dashboard) =>
      _sharedStatusProbe(dashboard, () async {
        try {
          final status = await dashboard.publicStatusCode();
          return status == 200 || status == 401 || status == 403;
        } catch (e) {
          debugPrint('[connection] excepción silenciada (se asume false): $e');
          return false;
        }
      });

  /// Status probes in flight, one per server: Home, the session list and
  /// the drawer each own a client of the same connection and all re-probe
  /// on the same resume, while the server answers in series. A probe that
  /// is still running serves them all; a result is never reused, so the
  /// next probe after it asks the server again. The key adds the Dashboard
  /// the probe runs on to the gateway and its key: two connections on one
  /// gateway may point at different Dashboards.
  static final Map<String, Future<bool>> _statusProbesInFlight = {};

  Future<bool> _sharedStatusProbe(
    DashboardClient dashboard,
    Future<bool> Function() probe,
  ) {
    final key = '${dashboard.baseUrl}|$baseUrl|${_apiKey.hashCode}';
    final existing = _statusProbesInFlight[key];
    if (existing != null) return existing;
    late final Future<bool> flight;
    flight = probe().whenComplete(() {
      if (identical(_statusProbesInFlight[key], flight)) {
        _statusProbesInFlight.remove(key);
      }
    });
    _statusProbesInFlight[key] = flight;
    return flight;
  }

  // ── Session management ───────────────────────────────────────────────

  /// DELETE /api/sessions/{id}. Devuelve el campo `deleted` del servidor:
  /// true si realmente se borró, false si el backend respondió OK pero no la
  /// borró (p.ej. recreada por un canal activo). Un 404 es éxito idempotente:
  /// la sesión ya no existe y se puede retirar su recuperación local. Lanza en
  /// los demás errores HTTP.
  Future<bool> deleteSession(String sessionId, {String? profile}) async {
    final dashboard = _profileDashboard;
    if (dashboard != null) {
      // Desktop `deleteSession` (sessions.ts:709): one DELETE to the Dashboard,
      // which removes the whole compression chain and delegated children. A
      // failure is never retried on the Gateway: a partly deleted chain would
      // come back as a new root.
      final Map<String, dynamic> body;
      try {
        body = await deleteDashboardSession(
          dashboard,
          sessionId,
          dashboard._explicitRestProfile(profile),
        );
      } on DashboardHttpException catch (error) {
        // 409: a turn or a compression is running, the row stays.
        if (error.statusCode == 409) return false;
        rethrow;
      }
      final deleted = body['ok'] == true;
      if (deleted) await _clearSessionRecovery(sessionId, profile: profile);
      return deleted;
    }
    final endpoint = profileEndpoint( // U6c
      'api/sessions/${Uri.encodeComponent(sessionId)}',
      profile: profile,
    );
    final res = await _http
        .within(_requestTimeout)
        .delete(Uri.parse('$baseUrl/$endpoint'), headers: _headers); // U6c
    if (res.statusCode == 404) {
      await _clearSessionRecovery(sessionId, profile: profile);
      return true;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}');
    }
    bool deleted;
    try {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      deleted = data['deleted'] == true;
    } catch (e) {
      // Un cuerpo que no se puede parsear (p.ej. un proxy o un gateway a
      // medio reiniciar devolviendo HTML/vacío con 200) no es evidencia de
      // que se borró — asumir `true` aquí anunciaba "conversación borrada"
      // con la fila todavía en el servidor. `false` la manda al cubo
      // "rechazada" de deleteRemoteSession en vez de darla por buena.
      debugPrint('[connection] invalid delete response (${e.runtimeType})');
      deleted = false;
    }
    if (deleted) await _clearSessionRecovery(sessionId, profile: profile);
    return deleted;
  }

  Future<void> _clearSessionRecovery(
    String sessionId, {
    required String? profile,
  }) async {
    final connectionId = _connectionId;
    if (connectionId == null || connectionId.isEmpty) return;
    final ownerProfile = Session.profileOwner(profile);
    try {
      final prefs = await SharedPreferences.getInstance();
      await ChatDraftStore(
        prefs,
      ).clear(connectionId, sessionId, profile: ownerProfile);
      await TurnOutboxStore().deleteForChat(
        connectionId,
        sessionId,
        profile: ownerProfile,
      );
    } catch (error) {
      // El servidor ya confirmó el borrado: un fallo local de Keystore no debe
      // convertir esa operación remota correcta en un falso error de UI.
      debugPrint(
        '[connection] session recovery cleanup failed (${error.runtimeType})',
      );
    }
  }

  /// GET /api/sessions/{id} — detalle con métricas (tokens, coste, lineage).
  Future<Session> getSession(String sessionId, {String? profile}) async {
    final dashboard = _profileDashboard;
    final owner =
        dashboard?._explicitRestProfile(profile) ??
        validateCronProfile(profile);
    if (dashboard != null) {
      // A named profile's row comes from the Dashboard (`?profile=`), as on
      // Desktop: a Dashboard-only connection has no `/p/<profile>/` route.
      return dashboard.getSessionDetail(sessionId, profile: owner ?? '');
    }
    final endpoint = profileEndpoint( // U6c
      'api/sessions/${Uri.encodeComponent(sessionId)}',
      profile: profile,
    );
    final res = await _http
        .within(_requestTimeout)
        .get(Uri.parse('$baseUrl/$endpoint'), headers: _headers); // U6c
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return Session.fromJson((data['session'] as Map<String, dynamic>?) ?? data);
  }

  void close() {
    _http.close();
    _profileDashboard?.close();
  }
}

/// Secretos de auth del Dashboard guardados en Keystore.
class DashboardSecrets {
  final String? sessionToken;
  final String? username;
  final String? password;

  const DashboardSecrets({this.sessionToken, this.username, this.password});

  bool get hasBasicAuth =>
      (username?.isNotEmpty ?? false) && (password?.isNotEmpty ?? false);
}

/// Credencial efímera para abrir el WebSocket JSON-RPC oficial del Dashboard.
///
/// Dashboards actuales usan un ticket de un solo uso; instalaciones antiguas
/// usan el token de sesión embebido en la página. [headers] solo contiene la
/// cabecera Basic cuando hay un reverse proxy heredado que la exige también en
/// el upgrade. Nunca se persiste ni se registra este objeto.
class DashboardWebSocketAuth {
  final String queryName;
  final String credential;
  final Map<String, dynamic> headers;

  const DashboardWebSocketAuth({
    required this.queryName,
    required this.credential,
    this.headers = const {},
  });
}

enum DashboardAuthFailureCode {
  loginRequired('dashboard_login_required'),
  invalidCredentials('dashboard_invalid_credentials'),
  rateLimited('dashboard_login_rate_limited'),
  loginFailed('dashboard_login_failed'),
  sessionCookieMissing('dashboard_session_cookie_missing'),

  /// A Hermes 0.22.3+ Dashboard hosted by the gateway serves its page without
  /// `__HERMES_SESSION_TOKEN__` (it hands tickets out on a private same-user
  /// control socket instead). Console cannot authenticate against it.
  sessionTokenWithheld('dashboard_session_token_withheld');

  const DashboardAuthFailureCode(this.stableCode);

  final String stableCode;
}

/// Señal estable para decisiones de autenticación del Dashboard.
///
/// La lógica de reparación nunca debe depender del copy ni del idioma del
/// mensaje mostrado al usuario.
class DashboardAuthException implements Exception {
  final DashboardAuthFailureCode code;
  final int? statusCode;
  final Duration? retryAfter;

  const DashboardAuthException(this.code, {this.statusCode, this.retryAfter});

  @override
  String toString() => statusCode == null
      ? code.stableCode
      : '${code.stableCode} (HTTP $statusCode)';
}

enum DashboardWebSocketAuthFailureCode {
  unavailable('dashboard_ws_ticket_unavailable');

  const DashboardWebSocketAuthFailureCode(this.stableCode);

  final String stableCode;
}

/// Body-free producer classification for status-less ticket failures.
enum DashboardWebSocketAuthFailureCause { unknown, transport, malformed }

/// Fallo seguro y clasificable al obtener la credencial efímera del socket.
///
/// Nunca conserva el body ni la excepción de transporte: esos valores pueden
/// contener detalles privados del proxy o del Dashboard.
class DashboardWebSocketAuthException implements Exception {
  final DashboardWebSocketAuthFailureCode code;
  final int? statusCode;
  final DashboardWebSocketAuthFailureCause cause;

  const DashboardWebSocketAuthException(
    this.code, {
    this.statusCode,
    this.cause = DashboardWebSocketAuthFailureCause.unknown,
  });

  @override
  String toString() => statusCode == null
      ? code.stableCode
      : '${code.stableCode} (HTTP $statusCode)';
}

/// Fallo HTTP estructural de una ruta autenticada del Dashboard.
///
/// Conserva el formato textual histórico para diagnóstico, pero permite que la
/// UI distinga 401/403/404 de una caída de red, un 500 o un JSON inválido sin
/// tomar decisiones mediante substrings.
class DashboardHttpException implements Exception {
  final int statusCode;
  final String body;

  const DashboardHttpException(this.statusCode, {this.body = ''});

  @override
  String toString() => 'HTTP $statusCode';
}

/// A 2xx answer to a file download that is an HTML page rather than the file
/// (the Dashboard's SPA catch-all answers unknown non-`/api` paths with
/// `index.html`). It is reported as a 404 so callers treat the file as
/// missing; nothing is written to disk.
class DashboardNotAFileException extends DashboardHttpException {
  const DashboardNotAFileException() : super(404, body: 'not a file');
}

/// A guarded Dashboard write whose authority (connection, write access or
/// profile owner) was retired before the request could be (re)sent. Nothing
/// was written by the attempt that raised it.
class DashboardWriteRevoked implements Exception {
  const DashboardWriteRevoked();

  @override
  String toString() => 'write_revoked';
}

class DashboardDownloadCancelled implements Exception {
  const DashboardDownloadCancelled();

  @override
  String toString() => 'download_cancelled';
}

/// El servidor entendió el DELETE pero conservó deliberadamente el cron
/// (`200 {"deleted":false}`). Es un rechazo de negocio, no un fallo de red.
class CronDeleteRejectedException implements Exception {
  const CronDeleteRejectedException();

  @override
  String toString() => 'cron_delete_rejected';
}

/// The Dashboard answered 404 for a cron job in [profile]: nothing was
/// changed there. Never a success.
class CronJobNotFoundException implements Exception {
  final String profile;
  const CronJobNotFoundException(this.profile);

  @override
  String toString() => 'cron_job_not_found';
}

/// Client for the Hermes Dashboard REST API (port 9119).
///
/// Modos de auth soportados:
///  - cookieSession (por defecto): scrapea `window.__HERMES_SESSION_TOKEN__`
///    del HTML de `/` y lo cachea en RAM.
///  - sessionToken: usa un token pegado manualmente por el usuario.
///  - basicAuth: añade `Authorization: Basic` al scrape y a cada llamada
///    (para Dashboards protegidos con HERMES_DASHBOARD_BASIC_AUTH_*).
class DashboardUpdateApplyResult {
  final bool responseConfirmed;

  /// Identificador que Hermes asigna a esta ejecución de `hermes update`.
  /// Permite seguirla por `/api/actions/hermes-update/status` y reconocer su
  /// marcador de fin aunque el Dashboard se reinicie. Null en servidores que
  /// no lo devuelven o si la respuesta no llegó.
  final String? actionId;

  /// El servidor ya tenía una actualización en curso y devolvió esa.
  final bool alreadyRunning;

  /// Server clock when it answered (`Date` header), so the run's receipt is
  /// matched against the server's own time rather than the phone's.
  final DateTime? serverDate;

  const DashboardUpdateApplyResult.confirmed({
    this.actionId,
    this.alreadyRunning = false,
    this.serverDate,
  }) : responseConfirmed = true;

  const DashboardUpdateApplyResult.transportUncertain()
    : responseConfirmed = false,
      actionId = null,
      alreadyRunning = false,
      serverDate = null;
}

/// Hermes rechazó la actualización (instalación gestionada externamente,
/// build de commit, Docker/Nix/apt...). Lleva el mensaje del servidor.
class DashboardUpdateRefused implements Exception {
  final String message;

  const DashboardUpdateRefused(this.message);

  @override
  String toString() => message;
}

class DashboardBinaryResponse {
  final Uint8List bytes;
  final Map<String, String> headers;

  const DashboardBinaryResponse({required this.bytes, this.headers = const {}});

  String? get contentType => headers['content-type'];
}

class _DashboardSharedPasswordSession {
  final Map<String, String> cookies = {};
  Future<Map<String, String>>? loginFlight;
  DateTime? retryNotBefore;
  DashboardAuthFailureCode? cooldownCode;
  int? cooldownStatusCode;
  int loginFailures = 0;
}

class DashboardClient {
  static final _writeGuardKey = Object();

  /// Runs [write] so that every Dashboard write it issues re-checks
  /// [authorized] right before each send, including the automatic resend
  /// after a 401 re-authentication. A revoked guard raises
  /// [DashboardWriteRevoked] instead of sending.
  static Future<T> guardedWrite<T>(
    bool Function() authorized,
    Future<T> Function() write,
  ) => runZoned(write, zoneValues: {_writeGuardKey: authorized});

  static void _requireWriteAuthority() {
    final guard = Zone.current[_writeGuardKey];
    if (guard is bool Function() && !guard()) {
      throw const DashboardWriteRevoked();
    }
  }

  String _nativeOwner = '';

  /// True when the Dashboard slot holds a native envelope. Only a probe: the
  /// envelope in memory is never used for authority, the store is (S1).
  bool get _hasNativeEnvelope =>
      _manualToken?.startsWith(MobileOAuthSession.prefix) == true;
  static final Map<String, _DashboardSharedPasswordSession>
  _sharedPasswordSessions = {};

  /// Page tokens scraped from `GET /`, shared by every client of the same
  /// Dashboard and Basic credentials. Without it each short-lived client
  /// downloaded the whole SPA index before its first API call.
  static final Map<String, String> _sharedPageTokens = {};

  @visibleForTesting
  static void resetSharedPasswordSessionsForTesting() {
    _sharedPasswordSessions.clear();
    _sharedPageTokens.clear();
  }

  final OriginBoundHttpClient _http;
  final String _baseUrl;
  final String? _sshIdentity;
  bool get sshGateway => _sshIdentity != null;
  final DateTime Function() _now;
  String? _manualToken;
  String? _basicUser;
  String? _basicPass;
  String? _token;

  /// True when [_token] was adopted from [_sharedPageTokens] rather than
  /// scraped by this client. A legacy `?token=` WebSocket upgrade has no 401
  /// retry path, so it never trusts a token it did not scrape itself.
  bool _tokenFromSharedCache = false;
  bool _closed = false;

  /// Cookies de sesión de un Dashboard con login propio (`hermes_session_at`,
  /// `hermes_session_rt` y `hermes_session_provider`). Se establecen con un POST
  /// a `/auth/password-login`
  /// (usuario+contraseña) y el servidor las ROTA de forma transparente, así que
  /// re-leemos `Set-Cookie` en cada respuesta. Vacío = sesión sin establecer.
  final Map<String, String> _cookies = {};

  /// True cuando el Dashboard NO expone el login por contraseña (instalación
  /// abierta/antigua, o `/auth/password-login` da 404): caemos al camino
  /// heredado (scrape del token de página / cabecera Basic) sin reintentar.
  bool _passwordLoginUnsupported = false;

  /// Carga perezosa de secretos desde Keystore (modo sessionToken/basicAuth)
  /// para que las pantallas puedan construir el cliente de forma síncrona.
  Future<void> Function(DashboardClient self)? _secretsLoader;
  bool _secretsLoaded = false;
  Future<void>? _secretsFuture;
  Future<void>? _passwordLoginFuture;

  static const _kTimeout = Duration(seconds: 10);

  /// Los endpoints de audio son operaciones bloqueantes: esperan al proveedor,
  /// al manejo del fichero y a la codificación base64. Hermes Desktop les da
  /// un margen propio de 180–600 s sin alargar el timeout corto del resto del
  /// Dashboard. La síntesis escala por longitud del texto.
  static Duration audioSpeakRequestTimeout(String text) {
    final milliseconds = (text.length * 35).clamp(180000, 600000);
    return Duration(milliseconds: milliseconds);
  }

  /// El data URL base64 aproxima el tamaño y la duración del clip. Replica la
  /// política de Hermes Desktop: ~0,1 ms por carácter, con suelo de 180 s y
  /// techo de 600 s.
  @visibleForTesting
  static Duration audioTranscribeRequestTimeout(String dataUrl) {
    final milliseconds = ((dataUrl.length / 10).ceil()).clamp(180000, 600000);
    return Duration(milliseconds: milliseconds);
  }

  // A cache identity for direct SSH callers, never a reachable HTTP origin.
  String get baseUrl => _sshIdentity ?? _baseUrl;

  DashboardClient({
    required String host,
    int port = 9119,
    bool useHttps = false,
    String? manualToken,
    String? basicUser,
    String? basicPass,
    http.Client? httpClientOverride,
    @visibleForTesting DateTime Function()? nowOverride,
    @visibleForTesting bool? simpleConnectOverride,
  }) : _sshIdentity = null,
       _baseUrl = TransportPrivacy.requireAllowed(
         '${useHttps ? 'https' : 'http'}://$host:$port',
       ),
       _manualToken = manualToken,
       _basicUser = basicUser,
       _basicPass = basicPass,
       _http = OriginBoundHttpClient(httpClientOverride, _kTimeout),
       _now = nowOverride ?? DateTime.now,
       simpleConnect = simpleConnectOverride ?? kSimpleConnectEnabled;

  DashboardClient._sshGateway(SavedConnection connection)
    : _sshIdentity = '${connection.baseUrl}/${Uri.encodeComponent(connection.id)}',
      _baseUrl = SshGatewayTransport.requestOrigin.toString(),
      _http = OriginBoundHttpClient(
        SshGatewayHttpClient(
          () => SshGatewayConnector.transportFor(connection),
          authorizeWrite: _requireWriteAuthority,
        ),
        _kTimeout,
      ),
      _now = DateTime.now,
      simpleConnect = kSimpleConnectEnabled;

  /// S2 behaviour (retry after a 401, socket latch, sign-in banner) is behind
  /// the simple-connect flag; only the expired-session mapping is not.
  final bool simpleConnect;

  /// Cliente que respeta el modo de auth de la instancia, leyendo los
  /// secretos del Keystore en el primer uso. Para pantallas que solo tienen
  /// la [SavedConnection] (sin el manager).
  factory DashboardClient.lazy(
    SavedConnection conn, {
    http.Client? httpClientOverride,
  }) {
    if (conn.sshGateway) return DashboardClient._sshGateway(conn);
    final client = DashboardClient(
      host: conn.dashboardHost,
      port: conn.dashboardPort,
      useHttps: conn.dashboardUseHttps,
      httpClientOverride: httpClientOverride,
    );
    client._nativeOwner = conn.id;
    // The mode is read at load time, not taken from [conn]: a client made
    // before a sign-in that switched it (password to browser sign-in, or
    // back) loads the new mode's secrets when that sign-in is stored.
    client._secretsLoader = (self) async {
      final mode = _authModes[conn.id] ?? conn.dashboardAuthMode;
      if (mode != AuthMode.sessionToken &&
          mode != AuthMode.basicAuth &&
          mode != AuthMode.cookieSession) {
        return;
      }
      final secure = SecureStorage();
      self._manualToken = null;
      self._basicUser = null;
      self._basicPass = null;
      if (mode == AuthMode.sessionToken) {
        self._manualToken = await secure.readDashboardSecret(conn.id, 'token');
      } else {
        // cookieSession es el modo de descubrimiento automático. Si una
        // migración reparó el Dashboard mediante el Bridge, reutiliza las
        // credenciales generadas y guardadas en Keystore sin exigir que el
        // usuario cambie manualmente el modo de la conexión.
        self._basicUser = await secure.readDashboardSecret(conn.id, 'user');
        self._basicPass = await secure.readDashboardSecret(conn.id, 'pass');
      }
    };
    return client;
  }

  /// The Dashboard auth mode of each connection as last saved
  /// ([ConnectionManager] on every save; the background listener from its
  /// snapshot of the targets). [DashboardClient.lazy] reads it on each load.
  static final Map<String, AuthMode> _authModes = {};

  static void noteAuthMode(String connectionId, AuthMode mode) =>
      _authModes[connectionId] = mode;

  Future<void> _ensureSecrets() async {
    final epoch = credentialEpoch;
    if (_secretsLoaded && _secretsLoader != null && _secretsEpoch != epoch) {
      _forgetLoadedSecrets();
    }
    if (_secretsLoaded) return;
    final inFlight = _secretsFuture;
    if (inFlight != null) return inFlight;
    final future = _loadSecretsOnce();
    _secretsFuture = future;
    try {
      await future;
      _secretsLoaded = true;
      _secretsEpoch = epoch;
    } finally {
      if (identical(_secretsFuture, future)) _secretsFuture = null;
    }
  }

  /// [credentialEpoch] the secrets in memory were read from Keystore under.
  int? _secretsEpoch;

  /// A sign-in stored since then replaced them: they are read again, and
  /// what they produced (page token, session cookies, a login in flight)
  /// goes with them. Without this a client that outlived a new password
  /// kept logging in with the old one and stopped on "sign in again" again.
  void _forgetLoadedSecrets() {
    _secretsLoaded = false;
    _token = null;
    _tokenFromSharedCache = false;
    _cookies.clear();
    _passwordLoginFuture = null;
  }

  Future<void> _loadSecretsOnce() async {
    await _secretsLoader?.call(this);
  }

  /// Construye el cliente desde la configuración de la instancia,
  /// respetando dashboardUrl explícita y el modo de auth elegido.
  factory DashboardClient.forConnection(
    SavedConnection conn, {
    DashboardSecrets? secrets,
    http.Client? httpClientOverride,
    @visibleForTesting bool? simpleConnectOverride,
  }) {
    if (conn.sshGateway) return DashboardClient._sshGateway(conn);
    final client = DashboardClient(
      host: conn.dashboardHost,
      port: conn.dashboardPort,
      useHttps: conn.dashboardUseHttps,
      manualToken: conn.dashboardAuthMode == AuthMode.sessionToken
          ? secrets?.sessionToken
          : null,
      basicUser: conn.dashboardAuthMode == AuthMode.basicAuth
          ? secrets?.username
          : null,
      basicPass: conn.dashboardAuthMode == AuthMode.basicAuth
          ? secrets?.password
          : null,
      httpClientOverride: httpClientOverride,
      simpleConnectOverride: simpleConnectOverride,
    ).._nativeOwner = conn.id;
    client._draftNative = client._draftOf(client._manualToken);
    return client;
  }

  /// The sign-in the editor just obtained for a connection that is not saved
  /// yet: it exists only in the form, so the store has nothing under its id.
  /// Null when it is not an envelope of THIS connection and server.
  MobileOAuthSession? _draftNative;
  MobileOAuthSession? _draftOf(String? raw) {
    try {
      return MobileOAuthSession.decode(raw, _nativeOwner, _baseUrl);
    } on MobileOAuthException {
      return null;
    }
  }

  String? get _basicAuthHeader {
    final u = _basicUser, p = _basicPass;
    if (u == null || u.isEmpty || p == null || p.isEmpty) return null;
    return 'Basic ${base64Encode(utf8.encode('$u:$p'))}';
  }

  /// Actualiza únicamente la sesión en memoria tras una reparación automática
  /// vía Mobile Bridge. Los secretos se persisten por separado en Keystore.
  void usePasswordCredentials(String username, String password) {
    if (_hasPasswordCreds) {
      _sharedPasswordSessions.remove(_passwordSessionKey);
    }
    _basicUser = username;
    _basicPass = password;
    _sharedPasswordSessions.remove(_passwordSessionKey);
    _token = null;
    _cookies.clear();
    _secretsLoaded = true;
    _secretsEpoch = credentialEpoch;
    _secretsFuture = null;
    _passwordLoginFuture = null;
  }

  Future<String> _getToken({bool allowShared = true}) async {
    await _ensureSecrets();
    final manual = _manualToken;
    if (manual?.startsWith(MobileOAuthSession.prefix) == true) {
      throw const MobileOAuthException(); // never use native envelope as page authority
    }
    if (manual != null && manual.isNotEmpty) return manual;
    if (_token != null && (allowShared || !_tokenFromSharedCache)) {
      return _token!;
    }
    final tokenKey = _pageTokenKey;
    final shared = allowShared ? _sharedPageTokens[tokenKey] : null;
    if (shared != null) {
      _tokenFromSharedCache = true;
      return _token = shared;
    }
    final basic = _basicAuthHeader;
    final http.Response res;
    try {
      res = await _http
          .within(_kTimeout)
          .get(
            Uri.parse('$_baseUrl/'),
            headers: basic != null ? {'Authorization': basic} : null,
          );
    } on TimeoutException {
      throw Exception(
        'Dashboard timeout — $_baseUrl is not responding. Check that the '
        'Dashboard/Admin URL points to port 9119.',
      );
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      if (basic == null) {
        throw DashboardAuthException(
          DashboardAuthFailureCode.loginRequired,
          statusCode: res.statusCode,
        );
      }
      throw DashboardAuthException(
        DashboardAuthFailureCode.invalidCredentials,
        statusCode: res.statusCode,
      );
    }
    // A Dashboard with auth answers `GET /` with 302 -> /login. The redirect is
    // not followed (origin-bound), but it does say a login is in front.
    if (res.statusCode >= 300 && res.statusCode < 400) {
      throw DashboardAuthException(
        DashboardAuthFailureCode.loginRequired,
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode != 200) {
      throw Exception(
        'Dashboard not accessible at $_baseUrl (HTTP ${res.statusCode})',
      );
    }
    final match = RegExp(
      r'window\.__HERMES_SESSION_TOKEN__="([^"]+)";',
    ).firstMatch(res.body);
    if (match == null) {
      // Sin token en la página: o no es el Dashboard, o exige login propio y
      // sirve la página de login (sin el token embebido). Si fuese login, el
      // arreglo es configurar usuario+contraseña del Dashboard en la instancia.
      final looksLikeLogin =
          res.body.contains('provider-form') ||
          res.body.contains('/auth/password-login') ||
          res.body.contains('name="password"');
      if (looksLikeLogin) {
        throw const DashboardAuthException(
          DashboardAuthFailureCode.loginRequired,
        );
      }
      // Hermes 0.22.3+ gateway-hosted listener: a real Dashboard page whose
      // bootstrap script carries no token. The ticket endpoint cannot help
      // here (it needs an OAuth session; the gateway's own tickets come from
      // a private control socket), so say precisely what is wrong.
      if (RegExp(
        r'__HERMES_AUTH_REQUIRED__\s*=\s*false',
      ).hasMatch(res.body)) {
        throw const DashboardAuthException(
          DashboardAuthFailureCode.sessionTokenWithheld,
        );
      }
      throw Exception(
        'Dashboard session token not found — is $_baseUrl the Hermes Dashboard?',
      );
    }
    _token = match.group(1)!;
    _tokenFromSharedCache = false;
    _sharedPageTokens[tokenKey] = _token!;
    return _token!;
  }

  String get _pageTokenKey => sha256
      .convert(utf8.encode('$_baseUrl\u0000${_basicAuthHeader ?? ''}'))
      .toString();

  /// ¿Tenemos usuario+contraseña para el login por formulario del Dashboard?
  bool get _hasPasswordCreds =>
      (_basicUser?.isNotEmpty ?? false) && (_basicPass?.isNotEmpty ?? false);

  String get _passwordSessionKey => sha256
      .convert(
        utf8.encode(
          '$_baseUrl\u0000${_basicUser ?? ''}\u0000${_basicPass ?? ''}',
        ),
      )
      .toString();

  _DashboardSharedPasswordSession get _sharedPasswordSession =>
      _sharedPasswordSessions.putIfAbsent(
        _passwordSessionKey,
        _DashboardSharedPasswordSession.new,
      );

  static String? _cookieHeaderFor(Map<String, String> cookies) =>
      cookies.isEmpty
      ? null
      : cookies.entries
            .map((entry) => '${entry.key}=${entry.value}')
            .join('; ');

  static bool _hasSessionCredential(Map<String, String> cookies) =>
      cookies.keys.any(
        (name) =>
            name.endsWith('hermes_session_at') ||
            name.endsWith('hermes_session_rt'),
      );

  /// Lee cookies rotadas sin dejar que una respuesta tardía de una sesión vieja
  /// pise la sesión nueva que otro cliente ya obtuvo.
  void _ingestSetCookie(http.Response res, {String? sentCookie}) {
    final raw = res.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final updated = Map<String, String>.from(_cookies);
    final re = RegExp(
      r'((?:__Host-|__Secure-)?hermes_session_(?:at|rt|pkce|provider))=([^;,\s]*)',
    );
    var changed = false;
    for (final match in re.allMatches(raw)) {
      changed = true;
      final name = match.group(1)!;
      final value = match.group(2)!;
      // A cleared cookie reads `name=""` (Hermes, with `Max-Age=0`).
      if (value.isEmpty || value == '""' || value == 'deleted') {
        updated.remove(name);
      } else {
        updated[name] = value;
      }
    }
    if (!changed) return;
    if (!_hasPasswordCreds) {
      _cookies
        ..clear()
        ..addAll(updated);
      return;
    }

    final shared = _sharedPasswordSession;
    final mayApply = sentCookie == null
        ? !_hasSessionCredential(shared.cookies)
        : _cookieHeaderFor(shared.cookies) == sentCookie;
    if (mayApply) {
      shared.cookies
        ..clear()
        ..addAll(updated);
    }
    _cookies
      ..clear()
      ..addAll(shared.cookies);
  }

  String? get _cookieHeader => _cookieHeaderFor(_cookies);

  Duration? _parseRetryAfter(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final seconds = int.tryParse(raw.trim());
    if (seconds != null) return Duration(seconds: seconds.clamp(0, 3600));
    try {
      final delay = HttpDate.parse(raw).difference(_now());
      return delay.isNegative ? Duration.zero : delay;
    } on FormatException {
      return null;
    }
  }

  Duration _loginBackoff(int failureCount) {
    final exponent = (failureCount - 1).clamp(0, 4);
    return Duration(seconds: 5 * (1 << exponent));
  }

  /// Establece una sesión vía `POST /auth/password-login` (cuerpo JSON
  /// `{provider, username, password}`) y guarda las cookies devueltas. El
  /// Dashboard de Hermes con login propio valida la sesión por COOKIE en todas
  /// las rutas `/api/*` (no por cabecera), así que esto desbloquea modelos,
  /// skills, SOUL, cron y perfiles con el mismo usuario/contraseña que el
  /// navegador. Lanza con mensaje claro en credenciales inválidas (401) o
  /// rate-limit (429); marca el login como no soportado en 404 (Dashboard sin
  /// el endpoint) para que el llamante caiga al camino heredado.
  Future<void> _passwordLogin() async {
    final res = await _http
        .within(_kTimeout)
        .post(
          Uri.parse('$_baseUrl/auth/password-login'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'provider': 'basic',
            'username': _basicUser,
            'password': _basicPass,
          }),
        );
    if (res.statusCode == 404) {
      _passwordLoginUnsupported = true;
      throw Exception('password-login unsupported');
    }
    if (res.statusCode == 429) {
      throw DashboardAuthException(
        DashboardAuthFailureCode.rateLimited,
        statusCode: res.statusCode,
        retryAfter: _parseRetryAfter(res.headers['retry-after']),
      );
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw DashboardAuthException(
        DashboardAuthFailureCode.invalidCredentials,
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode != 200) {
      throw DashboardAuthException(
        DashboardAuthFailureCode.loginFailed,
        statusCode: res.statusCode,
      );
    }
    _ingestSetCookie(res);
    if (!_cookies.keys.any((k) => k.endsWith('hermes_session_at'))) {
      throw DashboardAuthException(
        DashboardAuthFailureCode.sessionCookieMissing,
        statusCode: res.statusCode,
      );
    }
  }

  /// Comparte tanto el login como las cookies resultantes entre clientes de la
  /// misma conexión y credenciales.
  Future<void> _ensurePasswordLogin() async {
    final shared = _sharedPasswordSession;
    _cookies
      ..clear()
      ..addAll(shared.cookies);
    if (_hasSessionCredential(_cookies)) return;

    final retryNotBefore = shared.retryNotBefore;
    if (retryNotBefore != null && _now().isBefore(retryNotBefore)) {
      throw DashboardAuthException(
        shared.cooldownCode ?? DashboardAuthFailureCode.loginFailed,
        statusCode: shared.cooldownStatusCode,
        retryAfter: retryNotBefore.difference(_now()),
      );
    }

    final instanceFlight = _passwordLoginFuture;
    if (instanceFlight != null) return instanceFlight;
    final existingFlight = shared.loginFlight;
    if (existingFlight != null) {
      final future = existingFlight.then((cookies) {
        _cookies
          ..clear()
          ..addAll(cookies);
      });
      _passwordLoginFuture = future;
      try {
        await future;
      } finally {
        if (identical(_passwordLoginFuture, future)) {
          _passwordLoginFuture = null;
        }
      }
      return;
    }

    final loginFuture = () async {
      try {
        await _passwordLogin();
        shared
          ..loginFailures = 0
          ..retryNotBefore = null
          ..cooldownCode = null
          ..cooldownStatusCode = null;
        return Map<String, String>.from(shared.cookies);
      } catch (error) {
        shared.loginFailures++;
        final authError = error is DashboardAuthException ? error : null;
        if (!_passwordLoginUnsupported) {
          final delay =
              authError?.retryAfter ?? _loginBackoff(shared.loginFailures);
          shared
            ..retryNotBefore = _now().add(delay)
            ..cooldownCode =
                authError?.code ?? DashboardAuthFailureCode.loginFailed
            ..cooldownStatusCode = authError?.statusCode;
        }
        rethrow;
      }
    }();
    shared.loginFlight = loginFuture;
    final future = loginFuture.then<void>((cookies) {
      _cookies
        ..clear()
        ..addAll(cookies);
    });
    _passwordLoginFuture = future;
    try {
      await future;
    } finally {
      if (identical(shared.loginFlight, loginFuture)) {
        shared.loginFlight = null;
      }
      if (identical(_passwordLoginFuture, future)) {
        _passwordLoginFuture = null;
      }
    }
  }

  Future<Map<String, String>> _authHeaders() async {
    _requireOpen();
    if (sshGateway) return {'Content-Type': 'application/json'};
    await _ensureSecrets();
    _requireOpen();
    if (_hasNativeEnvelope) {
      // One renewal at a time for the whole process; the store, not this
      // client's memory, decides what is current.
      final native = await _nativeAccess();
      _requireOpen();
      return {
        'Authorization': 'Bearer ${native.accessToken}',
        'Content-Type': 'application/json',
      };
    }
    // Dashboard con login propio: autenticamos por COOKIE de sesión (POST
    // /auth/password-login con usuario+contraseña). Es lo que desbloquea la
    // lista completa de modelos/proveedores y el resto de la API nativa.
    if (_hasPasswordCreds && !_passwordLoginUnsupported) {
      try {
        await _ensurePasswordLogin();
        _requireOpen();
        return <String, String>{
          'Cookie': ?_cookieHeader,
          'Content-Type': 'application/json',
        };
      } on Exception {
        // 404 → endpoint ausente: caemos al camino heredado abajo. Otros
        // errores (401/429/red) se propagan al reintentar la petición.
        if (!_passwordLoginUnsupported) rethrow;
      }
    }
    final token = await _getToken();
    _requireOpen();
    final headers = <String, String>{
      'X-Hermes-Session-Token': token,
      'Content-Type': 'application/json',
    };
    final basic = _basicAuthHeader;
    if (basic != null) headers['Authorization'] = basic;
    return headers;
  }

  /// Invalida solo la sesión que produjo el 401. Una respuesta tardía no puede
  /// borrar cookies que otro request ya renovó o volvió a autenticar.
  void _resetSession({String? sentCookie}) {
    final rejectedToken = _token;
    _token = null;
    // Evict the shared token only if it is the one that was just rejected; a
    // newer token another client already scraped stays usable.
    if (rejectedToken != null &&
        _sharedPageTokens[_pageTokenKey] == rejectedToken) {
      _sharedPageTokens.remove(_pageTokenKey);
    }
    if (!_hasPasswordCreds) {
      _cookies.clear();
      _passwordLoginFuture = null;
      return;
    }
    final shared = _sharedPasswordSession;
    if (_cookieHeaderFor(shared.cookies) == sentCookie) {
      shared.cookies.clear();
    }
    _cookies
      ..clear()
      ..addAll(shared.cookies);
    _passwordLoginFuture = null;
  }

  /// Access tokens the server refused, so the next request renews instead of
  /// resending them (one renewal for however many requests were rejected).
  final Set<String> _rejectedNativeAccess = <String>{};

  /// Refused even after a renewal: the session is over until a new login.
  final Set<String> _deadNativeAccess = <String>{};

  /// Increments on every login/logout of this connection: a socket that
  /// stopped on "sign in again" resumes only when it changes.
  int get credentialEpoch =>
      NativeSessionCoordinator.instance.epochOf(_nativeOwner) +
      (_storedSignIns[_nativeOwner] ?? 0);

  /// Sign-ins whose credential finished being stored, per connection
  /// (`ConnectionManager.setDashboardSecrets`). The coordinator's epoch
  /// moves when a login starts, before its session is written, and not at
  /// all for a user name and password; this one moves when the credential
  /// can actually be read.
  static final Map<String, int> _storedSignIns = {};

  static void noteSignInStored(String connectionId) {
    _storedSignIns[connectionId] = (_storedSignIns[connectionId] ?? 0) + 1;
    // The sockets hear it after the listeners of the revision bump that
    // follows the store, so a chat socket those listeners retire is closed
    // by then and is not dialled for nothing.
    scheduleMicrotask(() {
      for (final listener in List.of(_signInStoredListeners)) {
        listener(connectionId);
      }
    });
  }

  /// Told once per stored sign-in, with its connection id: the one
  /// "credentials changed" signal every client of that connection acts on.
  static final Set<void Function(String connectionId)>
  _signInStoredListeners = {};

  static void addSignInStoredListener(
    void Function(String connectionId) listener,
  ) => _signInStoredListeners.add(listener);

  /// An explicit Retry asks the server again instead of trusting what it
  /// refused a moment ago.
  void forgetRejectedAccess() {
    _rejectedNativeAccess.clear();
    _deadNativeAccess.clear();
  }

  /// [credentialEpoch] the refusals above were recorded under.
  int? _refusalEpoch;

  /// A login since the server refused a token makes those refusals history:
  /// they are forgotten, like on an explicit Retry. Without this a client
  /// that outlives the login (the shared socket, a screen's own client) kept
  /// answering "sign in again" from memory, without a request, until the
  /// app was restarted.
  void _forgetRefusalsAfterLogin() {
    final epoch = credentialEpoch;
    if (_refusalEpoch != null && _refusalEpoch != epoch) {
      forgetRejectedAccess();
    }
    _refusalEpoch = epoch;
  }

  Future<NativeAccess> _nativeAccess() async {
    _forgetRefusalsAfterLogin();
    final coordinator = NativeSessionCoordinator.instance;
    try {
      var access = await coordinator.ensureAccess(_nativeOwner, _baseUrl);
      if (_deadNativeAccess.contains(access.accessToken)) {
        throw const DashboardAuthException(
          DashboardAuthFailureCode.loginRequired,
        );
      }
      if (_rejectedNativeAccess.contains(access.accessToken)) {
        access = await coordinator.ensureAccess(
          _nativeOwner,
          _baseUrl,
          forceRefresh: true,
          rejectedAccess: access.accessToken,
        );
      }
      return access;
    } on NativeSessionExpired {
      // Only when the store has no usable session: a draft sign-in that has
      // not expired (never refreshed, never written) stands in for the probe.
      final draft = _draftNative;
      if (draft != null &&
          !_deadNativeAccess.contains(draft.accessToken) &&
          !_rejectedNativeAccess.contains(draft.accessToken) &&
          _now().millisecondsSinceEpoch ~/ 1000 < draft.expiresAt) {
        return NativeAccess(draft.accessToken, draft.expiresAt, draft.rev);
      }
      // Same signal as a rejected login: the user has to sign in again.
      throw const DashboardAuthException(
        DashboardAuthFailureCode.loginRequired,
      );
    }
  }

  bool? _unauthorizedRetry({
    required String? sentCookie,
    required bool retried,
    String? sentAuthorization,
  }) {
    if (sshGateway) return null;
    if (simpleConnect && _hasNativeEnvelope) {
      // Desktop's single retry after a 401 (portal-session, main.ts:8189).
      final sent = sentAuthorization?.startsWith('Bearer ') == true
          ? sentAuthorization!.substring(7)
          : null;
      if (retried) {
        if (sent != null) _deadNativeAccess.add(sent);
        throw const DashboardAuthException(
          DashboardAuthFailureCode.loginRequired,
        );
      }
      if (sent != null) _rejectedNativeAccess.add(sent);
      return true;
    }
    if (retried) return null;
    if (_hasPasswordCreds) {
      final shared = _sharedPasswordSession;
      final currentCookie = _cookieHeaderFor(shared.cookies);
      if (_hasSessionCredential(shared.cookies) &&
          currentCookie != sentCookie) {
        _cookies
          ..clear()
          ..addAll(shared.cookies);
        return true;
      }
    }
    _resetSession(sentCookie: sentCookie);
    return true;
  }

  /// Explicit login never turns an absent password route into token scraping.
  /// [fresh] verifies the supplied password even when a shared session still
  /// works: a valid cookie is not proof that the current password is correct.
  Future<void> authenticateExistingPassword({bool fresh = false}) async {
    _requireOpen();
    await _ensureSecrets();
    _requireOpen();
    if (fresh) {
      if (!_hasPasswordCreds) {
        throw DashboardAuthException(DashboardAuthFailureCode.loginRequired);
      }
      await _passwordLogin();
    } else {
      await _ensurePasswordLogin();
    }
  }

  /// Resuelve los headers de auth sin hacer ninguna llamada de datos.
  /// Usado por ConnectionDiagnostics para clasificar fallos de auth.
  Future<Map<String, String>> authHeadersForDiagnostics() async {
    if (sshGateway) {
      throw const SshGatewayException(SshGatewayFailure.unsupportedFeature);
    }
    return _authHeaders();
  }

  /// Mintea un ticket de un solo uso (30s) para autenticar un WebSocket.
  /// Los sockets no pueden mandar la cookie/Authorization en el upgrade, así
  /// que en dashboards con login por cookie hay que pasar `?ticket=`. Devuelve
  /// null solo si el endpoint no existe (modo token/loopback → `?token=`).
  /// Cualquier otro fallo se propaga con una clasificación sin body remoto.
  Future<String?> mintWsTicket() async {
    try {
      final res = await apiPost('auth/ws-ticket');
      final ticket = res['ticket'];
      if (ticket is String && ticket.trim().isNotEmpty) return ticket;
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.malformed,
      );
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 405) return null;
      // A standalone loopback Dashboard (`auth_required: false`) has no OAuth
      // session to mint a ticket for and answers 401, while its page token is
      // what the socket takes (`?token=`). Only that verified mode proceeds;
      // any other 401/403 stays a failure.
      if (error.statusCode == 401 && await _isVerifiedLoopbackTokenMode()) {
        return null;
      }
      throw DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        statusCode: error.statusCode,
      );
    } on DashboardAuthException {
      // This error already carries the stable, body-free Dashboard auth code
      // that reconnect/UI recovery needs (for example loginRequired).
      rethrow;
    } on TimeoutException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    } on SocketException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    } on HttpException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    } on HandshakeException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    } on http.ClientException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    } on FormatException {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.malformed,
      );
    } on DashboardWebSocketAuthException {
      rethrow;
    } on Exception {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
      );
    }
  }

  /// Whether this Dashboard is a standalone loopback one whose session token
  /// is the socket credential, as Hermes Desktop decides it: the PUBLIC
  /// `/api/status` says `auth_required` is exactly `false` (asked without any
  /// credential, same origin) and `/api/auth/me` with our token reports the
  /// `loopback` identity. Gated (OAuth/cookie/Webapp) Dashboards, native
  /// envelopes, odd answers and every failure are `false`: no fallback.
  Future<bool> _isVerifiedLoopbackTokenMode() async {
    if (_hasNativeEnvelope) return false;
    try {
      final status = await _http
          .within(const Duration(seconds: 10))
          .get(Uri.parse('$_baseUrl/api/status'));
      if (status.statusCode != 200) return false;
      final decoded = jsonDecode(status.body);
      if (decoded is! Map || decoded['auth_required'] != false) return false;
      final me = await apiGet('auth/me');
      return me['provider'] == 'loopback';
    } on Object {
      return false;
    }
  }

  /// [credentialEpoch] under which [_isVerifiedLoopbackTokenMode] said yes.
  /// Only a yes is remembered: a no is asked again on the next ticket.
  int? _agentsLoopbackEpoch;

  /// One request to the Dashboard plugin `console-agents`, signed like every
  /// other `/api` call of this connection (native bearer, session cookie,
  /// page token, proxy Basic Auth). A native login or a verified loopback
  /// token goes as `Authorization: Bearer`, which a service-mode plugin
  /// needs to pass it on ([consoleAgentsBearer]); every other mode goes as
  /// it is and the plugin decides.
  ///
  /// [url] must be on this Dashboard's origin under the plugin's path: the
  /// sign-in goes nowhere else, and no redirect is followed
  /// ([OriginBoundHttpClient]). [mayCarry] is asked before the sign-in is
  /// obtained (a password login sends the password) and again right before
  /// each send; null when it said no. A 401 renews the sign-in and resends
  /// once, as for any Dashboard route; the plugin's own `bearer_required`
  /// is returned as it is.
  ///
  /// Throws [DashboardAuthException] when there is no sign-in left.
  Future<http.Response?> consoleAgentsRequest(
    String method,
    Uri url, {
    required Future<bool> Function() mayCarry,
    bool retried = false,
  }) async {
    if (sshGateway ||
        url.origin != Uri.parse(_baseUrl).origin ||
        !url.path.startsWith('/api/plugins/console-agents/') ||
        url.pathSegments.contains('..')) {
      throw ArgumentError('Not the Console Agents plugin of this Dashboard');
    }
    _requireOpen();
    if (!await mayCarry()) return null;
    final bearer = await consoleAgentsBearer(forceRefresh: retried);
    final headers = bearer != null
        ? <String, String>{'Authorization': 'Bearer $bearer'}
        : Map<String, String>.of(await _authHeaders());
    headers.remove('Content-Type');
    headers['Accept'] = 'application/json';
    _requireOpen();
    if (!await mayCarry()) return null;
    final request = http.Request(method, url)
      ..followRedirects = false
      ..headers.addAll(headers);
    final response = await _http
        .send(request)
        .then(http.Response.fromStream)
        .timeout(_kTimeout);
    _ingestSetCookie(response, sentCookie: headers['Cookie']);
    if (response.statusCode == 401 &&
        !response.body.contains('"bearer_required"')) {
      if (bearer != null) {
        // [consoleAgentsBearer] renews on the next pass.
        if (!retried) {
          return consoleAgentsRequest(
            method,
            url,
            mayCarry: mayCarry,
            retried: true,
          );
        }
      } else {
        final nextRetried = _unauthorizedRetry(
          sentCookie: headers['Cookie'],
          sentAuthorization: headers['Authorization'],
          retried: retried,
        );
        if (nextRetried != null) {
          return consoleAgentsRequest(
            method,
            url,
            mayCarry: mayCarry,
            retried: nextRetried,
          );
        }
      }
    }
    return response;
  }

  /// The Bearer Console Agents accepts for this connection (1.5.0 plan F4b
  /// and §3.4; `console_agents/agents_bearer.dart`):
  /// - native login (browser OAuth or native password): the access token of
  ///   the stored envelope, renewed once with [forceRefresh] after a 401;
  /// - a verified standalone loopback Dashboard: its page token, which
  ///   `_has_valid_session_token` also takes as a Bearer;
  /// - anything else (cookie Webapp login, Basic proxy, unverified token,
  ///   no sign-in): null. Sending such a token would only spend the service's
  ///   per-address auth budget.
  ///
  /// The token is never logged or stored by this method.
  Future<String?> consoleAgentsBearer({bool forceRefresh = false}) async {
    if (sshGateway) return null;
    _requireOpen();
    await _ensureSecrets();
    _requireOpen();
    if (_hasNativeEnvelope) {
      try {
        final access = await _nativeAccess();
        if (!forceRefresh) return access.accessToken;
        // Renewed through the coordinator directly: the refusal came from
        // Console Agents, not from this Dashboard, so this client's own
        // refused/dead sets stay as they are.
        final fresh = await NativeSessionCoordinator.instance.ensureAccess(
          _nativeOwner,
          _baseUrl,
          forceRefresh: true,
          rejectedAccess: access.accessToken,
        );
        return fresh.accessToken;
      } on DashboardAuthException {
        return null;
      } on MobileOAuthException {
        return null;
      }
    }
    // A user name and password is either the cookie Webapp login or a Basic
    // proxy: neither has a Bearer `/api/auth/me` answers on its own.
    if (_hasPasswordCreds) return null;
    final epoch = credentialEpoch;
    if (forceRefresh || _agentsLoopbackEpoch != epoch) {
      _agentsLoopbackEpoch = null;
      if (!await _isVerifiedLoopbackTokenMode()) return null;
      _requireOpen();
      _agentsLoopbackEpoch = epoch;
    }
    if (forceRefresh && (_manualToken?.isEmpty ?? true)) {
      // A scraped page token may have rotated with a Dashboard restart.
      _token = null;
      _tokenFromSharedCache = false;
    }
    try {
      return await _getToken(allowShared: !forceRefresh);
    } on Exception {
      return null;
    }
  }

  /// Resuelve la autenticación que espera `/api/ws`, el mismo endpoint usado
  /// por Hermes Desktop. Prefiere tickets de 30 s en Dashboards con login y
  /// degrada al token de sesión únicamente para instalaciones heredadas.
  Future<DashboardWebSocketAuth> webSocketAuth() async {
    if (sshGateway) {
      throw const SshGatewayException(SshGatewayFailure.unsupportedFeature);
    }
    try {
      final ticket = await mintWsTicket();
      final basic = _basicAuthHeader;
      final headers = <String, dynamic>{};
      if (basic != null) headers['Authorization'] = basic;
      if (ticket != null && ticket.isNotEmpty) {
        return DashboardWebSocketAuth(
          queryName: 'ticket',
          credential: ticket,
          headers: headers,
        );
      }
      if (_hasNativeEnvelope) {
        throw const DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
        );
      }
      return DashboardWebSocketAuth(
        queryName: 'token',
        credential: await _getToken(allowShared: false),
        headers: headers,
      );
    } on DashboardWebSocketAuthException {
      rethrow;
    } on DashboardAuthException {
      rethrow;
    } on Exception {
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
      );
    }
  }

  Future<Map<String, dynamic>> _decodeMapResponse(http.Response res) async {
    final trimmed = res.body.trim();
    if (trimmed.isEmpty) return <String, dynamic>{};
    // N10g: a large transcript page must not block the main isolate.
    final decoded = await decodeJsonOffMain(trimmed);
    if (decoded is Map<String, dynamic>) return decoded;
    return {'data': decoded};
  }

  Future<Map<String, dynamic>> apiGet(
    String endpoint, {
    bool retried = false,
  }) => apiGetWithin(endpoint, timeout: _kTimeout, retried: retried);

  /// [apiGet] with its own deadline, for a route whose server work may take
  /// longer than the default (Git: Desktop's 30 s fetch deadline).
  Future<Map<String, dynamic>> apiGetWithin(
    String endpoint, {
    required Duration timeout,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireOpen();
    final res = await _http
        .within(timeout)
        .get(Uri.parse('$_baseUrl/api/$endpoint'), headers: headers);
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiGetWithin(endpoint, timeout: timeout, retried: nextRetried);
      }
    }
    if (res.statusCode != 200) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return await _decodeMapResponse(res);
  }

  @visibleForTesting
  static Future<bool> Function() vpnProbe = vpnInterfaceActive;
  Future<bool> _vpnActive() => vpnProbe();

  /// A background read spends one request only: already saved/live credentials,
  /// without login, token scraping, renewal or an automatic 401 retry.
  Future<Map<String, dynamic>> notificationRead(
    String endpoint, {
    required Duration timeout,
    int maxBytes = 512 * 1024,
  }) async {
    if (sshGateway) throw const BackgroundTransportRefused();
    // Nobody is looking at the phone: it may be on a rogue Wi-Fi. Credentials
    // only go over TLS, loopback or a Tailscale tunnel that is really up.
    if (!TransportPrivacy.isEncryptedPath(_baseUrl,
        overlayActive: await _vpnActive())) {
      throw const BackgroundTransportRefused();
    }
    await _ensureSecrets();
    _requireOpen();
    final headers = <String, String>{};
    if (_hasNativeEnvelope) {
      final raw = await SecureStorage().readDashboardSecret(_nativeOwner, 'token');
      final native = MobileOAuthSession.decode(raw, _nativeOwner, _baseUrl);
      if (native == null ||
          native.expiresAt <= _now().millisecondsSinceEpoch ~/ 1000) {
        throw const MobileOAuthException();
      }
      headers['Authorization'] = 'Bearer ${native.accessToken}';
    } else {
      final token = _manualToken ?? _token ?? _sharedPageTokens[_pageTokenKey];
      final cookie = _hasPasswordCreds
          ? _cookieHeaderFor(_sharedPasswordSession.cookies)
          : _cookieHeader;
      if (cookie != null) {
        headers['Cookie'] = cookie;
      } else if (token != null && token.isNotEmpty) {
        headers['X-Hermes-Session-Token'] = token;
        final basic = _basicAuthHeader;
        if (basic != null) headers['Authorization'] = basic;
      } else {
        throw const DashboardAuthException(DashboardAuthFailureCode.loginRequired);
      }
    }
    return _apiGetBoundedWithin(endpoint, maxBytes: maxBytes,
        timeout: timeout, notificationHeaders: headers);
  }

  /// Total time a bounded read may take, body included: 30 s plus a second
  /// per 256 KiB it may carry, at most 60 s (Desktop's fetch timeout is
  /// 30 s). A full 4 MiB transcript page gets 46 s instead of 10 s.
  @visibleForTesting
  static Duration boundedReadDeadline(int maxBytes) =>
      Duration(seconds: (30 + maxBytes ~/ (256 * 1024)).clamp(30, 60));

  /// [apiGet] for a caller with a byte budget (a capped transcript read): it
  /// gives up with [SessionTranscriptTooLargeException] as soon as the body
  /// passes [maxBytes], by the declared length or by what has arrived,
  /// without buffering the rest. Same session, retry and errors as
  /// [apiGet], with [boundedReadDeadline] for the whole read; a rotated
  /// cookie is kept even when the body is refused.
  Future<Map<String, dynamic>> apiGetBounded(
    String endpoint, {
    required int maxBytes,
    bool retried = false,
  }) => apiGetBoundedWithin(
    endpoint,
    maxBytes: maxBytes,
    timeout: boundedReadDeadline(maxBytes),
    retried: retried,
  );

  /// [apiGetBounded] with its own deadline for the whole read (see
  /// [apiGetWithin]); [apiGetBounded] passes [boundedReadDeadline].
  Future<Map<String, dynamic>> apiGetBoundedWithin(
    String endpoint, {
    required int maxBytes,
    required Duration timeout,
    bool retried = false,
  }) => _apiGetBoundedWithin(endpoint, maxBytes: maxBytes,
      timeout: timeout, retried: retried);

  Future<Map<String, dynamic>> _apiGetBoundedWithin(
    String endpoint, {
    required int maxBytes,
    required Duration timeout,
    bool retried = false,
    Map<String, String>? notificationHeaders,
  }) async {
    final headers = notificationHeaders ?? await _authHeaders();
    _requireOpen();
    final request = http.Request('GET', Uri.parse('$_baseUrl/api/$endpoint'))
      ..headers.addAll(headers);
    final streamed = await _http.within(timeout).send(request);
    _ingestSetCookie(
      http.Response('', streamed.statusCode, headers: streamed.headers),
      sentCookie: headers['Cookie'],
    );
    if (streamed.statusCode != 200) {
      if (notificationHeaders != null) {
        await _cancelResponseStream(streamed.stream);
        throw DashboardHttpException(streamed.statusCode);
      }
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 401 && notificationHeaders == null) {
        final nextRetried = _unauthorizedRetry(
          sentCookie: headers['Cookie'],
          sentAuthorization: headers['Authorization'],
          retried: retried,
        );
        if (nextRetried != null) {
          return apiGetBoundedWithin(
            endpoint,
            maxBytes: maxBytes,
            timeout: timeout,
            retried: nextRetried,
          );
        }
      }
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    final declared = streamed.contentLength;
    if (declared != null && declared > maxBytes) {
      await _cancelResponseStream(streamed.stream);
      throw const SessionTranscriptTooLargeException();
    }
    // Packed bytes, not a growing List<int> (4 to 8 times their size).
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in streamed.stream) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) {
        throw const SessionTranscriptTooLargeException();
      }
    }
    return await _decodeMapResponse(
      http.Response.bytes(bytes.takeBytes(), 200, headers: streamed.headers),
    );
  }

  Future<List<dynamic>> apiGetList(
    String endpoint, {
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    final res = await _http
        .within(_kTimeout)
        .get(Uri.parse('$_baseUrl/api/$endpoint'), headers: headers);
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiGetList(endpoint, retried: nextRetried);
      }
    }
    if (res.statusCode != 200) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    final decoded = jsonDecode(res.body);
    if (decoded is List<dynamic>) return decoded;
    if (decoded is Map<String, dynamic> && decoded['data'] is List<dynamic>) {
      return decoded['data'] as List<dynamic>;
    }
    throw Exception('Expected list response');
  }

  Future<Map<String, dynamic>> apiPost(
    String endpoint, {
    Map<String, dynamic>? body,
    bool retried = false,
    Duration timeout = _kTimeout,
  }) async {
    final headers = await _authHeaders();
    _requireWriteAuthority();
    final res = await _http
        .within(timeout)
        .post(
          Uri.parse('$_baseUrl/api/$endpoint'),
          headers: headers,
          body: body != null ? jsonEncode(body) : null,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiPost(
          endpoint,
          body: body,
          retried: nextRetried,
          timeout: timeout,
        );
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return await _decodeMapResponse(res);
  }

  /// Envía un único fichero mediante multipart conservando exactamente la
  /// misma autenticación, cookies rotatorias y reintento 401 que el resto del
  /// Dashboard. El caller decide y valida el límite de dominio antes de red.
  Future<Map<String, dynamic>> apiPostMultipartFile(
    String endpoint, {
    required String fieldName,
    required String filePath,
    required String filename,
    Map<String, String> fields = const {},
    bool retried = false,
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final authHeaders = await _authHeaders();
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$_baseUrl/api/$endpoint'),
    );
    request.headers.addAll({
      for (final entry in authHeaders.entries)
        if (entry.key.toLowerCase() != 'content-type') entry.key: entry.value,
    });
    request.fields.addAll(fields);
    request.files.add(
      await http.MultipartFile.fromPath(
        fieldName,
        filePath,
        filename: filename,
      ),
    );
    final streamed = await _http.send(request).timeout(timeout);
    final responseMetadata = http.Response(
      '',
      streamed.statusCode,
      headers: streamed.headers,
    );
    _ingestSetCookie(responseMetadata, sentCookie: request.headers['Cookie']);
    if (streamed.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: request.headers['Cookie'],
        sentAuthorization: request.headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        await _cancelResponseStream(streamed.stream);
        return apiPostMultipartFile(
          endpoint,
          fieldName: fieldName,
          filePath: filePath,
          filename: filename,
          fields: fields,
          retried: nextRetried,
          timeout: timeout,
        );
      }
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      final errorBytes = await _readResponseStream(
        streamed.stream,
        maxBytes: 2048,
        truncate: true,
      );
      throw DashboardHttpException(
        streamed.statusCode,
        body: utf8.decode(errorBytes, allowMalformed: true),
      );
    }
    // La respuesta oficial es un JSON diminuto con metadata. Un Dashboard
    // manipulado no debe poder anular el límite del adjunto devolviendo un body
    // ilimitado después de aceptar el upload.
    final responseBytes = await _readResponseStream(
      streamed.stream,
      maxBytes: 256 * 1024,
    );
    final res = http.Response.bytes(
      responseBytes,
      streamed.statusCode,
      headers: streamed.headers,
    );
    return await _decodeMapResponse(res);
  }

  /// Descarga autenticada y acotada. Se valida Content-Length cuando existe y
  /// también cada chunk, por lo que una respuesta maliciosa no puede forzar a
  /// Android a reservar memoria ilimitada.
  Future<DashboardBinaryResponse> apiDownload(
    String endpoint, {
    required int maxBytes,
    bool retried = false,
    Duration timeout = const Duration(minutes: 2),
  }) async {
    if (maxBytes < 1) {
      throw RangeError.range(maxBytes, 1, null, 'maxBytes');
    }
    final request = http.Request('GET', Uri.parse('$_baseUrl/api/$endpoint'));
    request.followRedirects = false;
    request.headers.addAll(await _authHeaders());
    final streamed = await _http.send(request).timeout(timeout);
    final responseMetadata = http.Response(
      '',
      streamed.statusCode,
      headers: streamed.headers,
    );
    _ingestSetCookie(responseMetadata, sentCookie: request.headers['Cookie']);
    if (streamed.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: request.headers['Cookie'],
        sentAuthorization: request.headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        await _cancelResponseStream(streamed.stream);
        return apiDownload(
          endpoint,
          maxBytes: maxBytes,
          retried: nextRetried,
          timeout: timeout,
        );
      }
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      final errorBytes = await _readResponseStream(
        streamed.stream,
        maxBytes: 2048,
        truncate: true,
      );
      throw DashboardHttpException(
        streamed.statusCode,
        body: utf8.decode(errorBytes, allowMalformed: true),
      );
    }
    final declaredLength = streamed.contentLength;
    if (declaredLength != null && declaredLength > maxBytes) {
      await _cancelResponseStream(streamed.stream);
      throw StateError('Dashboard download exceeds $maxBytes bytes');
    }
    final bytes = await _readResponseStream(
      streamed.stream,
      maxBytes: maxBytes,
    );
    return DashboardBinaryResponse(
      bytes: bytes,
      headers: Map<String, String>.unmodifiable(streamed.headers),
    );
  }

  static bool _isInlineHtml(Map<String, String> headers) {
    String? header(String name) {
      for (final e in headers.entries) {
        if (e.key.toLowerCase() == name) return e.value;
      }
      return null;
    }

    final type = (header('content-type') ?? '').toLowerCase();
    if (!type.startsWith('text/html') &&
        !type.startsWith('application/xhtml')) {
      return false;
    }
    return !(header('content-disposition') ?? '').toLowerCase().contains(
      'attachment',
    );
  }

  /// Longest a download's body may go without a single byte before the read
  /// is given up with a [TimeoutException] (and its partial file deleted).
  /// It bounds silence, not size: a slow download that keeps arriving goes
  /// on.
  @visibleForTesting
  static Duration bodyIdleTimeout = const Duration(seconds: 30);

  /// Streams an authenticated download directly to [target]. Unlike
  /// [apiDownload], this keeps memory bounded for generated videos while
  /// preserving the same auth retry and response-size limits.
  ///
  /// [timeout] bounds the wait for the answer's headers. [deadline], when
  /// set, bounds the whole download, body included: past it the stream is
  /// cancelled, the partial file deleted and a [TimeoutException] thrown.
  Future<Map<String, String>> apiDownloadToFile(
    String endpoint,
    File target, {
    required int maxBytes,
    String? profile,
    bool retried = false,
    Duration timeout = const Duration(minutes: 3),
    Duration? deadline,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (maxBytes < 1) {
      throw RangeError.range(maxBytes, 1, null, 'maxBytes');
    }
    if (isCancelled?.call() ?? false) {
      throw const DashboardDownloadCancelled();
    }
    // The Dashboard has no `/p/<profile>/` prefix (Gateway only): the named
    // profile travels as `profile=`, which routes that accept it honour.
    final owner = _explicitRestProfile(profile);
    var uri = Uri.parse('$_baseUrl/api/$endpoint');
    if (owner != null) {
      uri = uri.replace(
        queryParameters: {...uri.queryParameters, 'profile': owner},
      );
    }
    // One end time for the whole download: headers, an error body, a retry
    // after a 401 and the body all count against it.
    final until = deadline == null ? null : _now().add(deadline);
    Duration? left() => until?.difference(_now());
    final request = http.Request('GET', uri);
    request.followRedirects = false;
    request.headers.addAll(await _authHeaders());
    final headerLeft = left();
    final wait = headerLeft != null && headerLeft < timeout
        ? headerLeft
        : timeout;
    final streamed = await _http.send(request).timeout(wait);
    final responseMetadata = http.Response(
      '',
      streamed.statusCode,
      headers: streamed.headers,
    );
    _ingestSetCookie(responseMetadata, sentCookie: request.headers['Cookie']);
    if (streamed.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: request.headers['Cookie'],
        sentAuthorization: request.headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        await _cancelResponseStream(streamed.stream);
        return apiDownloadToFile(
          endpoint,
          target,
          maxBytes: maxBytes,
          profile: profile,
          retried: nextRetried,
          timeout: timeout,
          deadline: left(),
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
      }
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      final errorRead = _readResponseStream(
        streamed.stream,
        maxBytes: 2048,
        truncate: true,
      );
      final errorBytes = await errorRead.timeout(left() ?? timeout);
      throw DashboardHttpException(
        streamed.statusCode,
        body: utf8.decode(errorBytes, allowMalformed: true),
      );
    }
    final declaredLength = streamed.contentLength;
    if (declaredLength != null && declaredLength > maxBytes) {
      await _cancelResponseStream(streamed.stream);
      throw StateError('Dashboard download exceeds $maxBytes bytes');
    }
    // A file route answers with the file as an attachment. An HTML page
    // without that disposition is the SPA catch-all (it can carry the session
    // token): never write it as the requested file.
    if (_isInlineHtml(streamed.headers)) {
      await _cancelResponseStream(streamed.stream);
      throw const DashboardNotAFileException();
    }

    // [timeout] only covered the headers: a body that stops arriving (a
    // half-open connection after a Wi-Fi to mobile hand-off) left the read
    // waiting for ever, with the card's spinner and its download slot.
    final iterator = StreamIterator<List<int>>(
      streamed.stream.timeout(bodyIdleTimeout),
    );
    // Past the deadline the stream is cancelled: a pending moveNext then
    // answers false and the loop below ends.
    var expired = false;
    final bodyLeft = left();
    final timer = bodyLeft == null
        ? null
        : Timer(bodyLeft, () {
            expired = true;
            unawaited(iterator.cancel());
          });
    IOSink? sink;
    var completed = false;
    var received = 0;
    try {
      sink = target.openWrite(mode: FileMode.writeOnly);
      while (await iterator.moveNext()) {
        if (isCancelled?.call() ?? false) {
          throw const DashboardDownloadCancelled();
        }
        final chunk = iterator.current;
        received += chunk.length;
        if (received > maxBytes) {
          throw StateError('Dashboard download exceeds $maxBytes bytes');
        }
        sink.add(chunk);
        onProgress?.call(received, declaredLength);
        if (isCancelled?.call() ?? false) {
          throw const DashboardDownloadCancelled();
        }
      }
      if (expired) {
        throw TimeoutException('Dashboard download took too long', deadline);
      }
      if (declaredLength != null && received != declaredLength) {
        throw StateError('Dashboard download ended before Content-Length');
      }
      await sink.flush();
      await sink.close();
      sink = null;
      completed = true;
      return Map<String, String>.unmodifiable(streamed.headers);
    } finally {
      timer?.cancel();
      await iterator.cancel();
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // Preserve the original transport/write failure.
        }
      }
      if (!completed) {
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {
          // Best effort: caller also owns cleanup of its temporary destination.
        }
      }
    }
  }

  Future<void> _cancelResponseStream(Stream<List<int>> stream) async {
    final subscription = stream.listen((_) {});
    await subscription.cancel();
  }

  Future<Uint8List> _readResponseStream(
    Stream<List<int>> stream, {
    required int maxBytes,
    bool truncate = false,
  }) async {
    final iterator = StreamIterator<List<int>>(
      stream.timeout(bodyIdleTimeout),
    );
    final builder = BytesBuilder(copy: false);
    var received = 0;
    try {
      while (await iterator.moveNext()) {
        final chunk = iterator.current;
        final remaining = maxBytes - received;
        if (chunk.length > remaining) {
          if (!truncate) {
            throw StateError('Dashboard download exceeds $maxBytes bytes');
          }
          if (remaining > 0) builder.add(chunk.sublist(0, remaining));
          break;
        }
        builder.add(chunk);
        received += chunk.length;
      }
      return builder.takeBytes();
    } finally {
      await iterator.cancel();
    }
  }

  Future<void> apiDelete(
    String endpoint, {
    Map<String, dynamic>? body,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireWriteAuthority();
    final res = await _http
        .within(_kTimeout)
        .delete(
          Uri.parse('$_baseUrl/api/$endpoint'),
          headers: body != null
              ? {...headers, 'Content-Type': 'application/json'}
              : headers,
          body: body != null ? jsonEncode(body) : null,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiDelete(endpoint, body: body, retried: nextRetried);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
  }

  /// DELETE /api/sessions/{id}[?profile=]: unlike [apiDelete] it returns the
  /// JSON body (`{ok: true[, already_absent: true]}`). A body that is not a
  /// JSON object comes back empty, which callers read as "not deleted".
  Future<Map<String, dynamic>> deleteSession(
    String sessionId, {
    String? profile,
    Map<String, Object>? identity,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireWriteAuthority();
    final res = await _http
        .within(_kTimeout)
        .delete(
          Uri.parse(
            '$_baseUrl/api/sessions/${Uri.encodeComponent(sessionId)}'
            '${_profileQuery(profile)}'
            '${_identityQuery(identity, first: _profileQuery(profile).isEmpty)}',
          ),
          headers: headers,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return deleteSession(
          sessionId,
          profile: profile,
          identity: identity,
          retried: nextRetried,
        );
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    try {
      final data = jsonDecode(res.body);
      return data is Map<String, dynamic> ? data : const {};
    } on FormatException {
      return const {};
    }
  }

  Future<Map<String, dynamic>> apiPut(
    String endpoint, {
    Map<String, dynamic>? body,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireWriteAuthority();
    final res = await _http
        .within(_kTimeout)
        .put(
          Uri.parse('$_baseUrl/api/$endpoint'),
          headers: headers,
          body: body != null ? jsonEncode(body) : null,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiPut(endpoint, body: body, retried: nextRetried);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return await _decodeMapResponse(res);
  }

  Future<Map<String, dynamic>> apiPatch(
    String endpoint, {
    Map<String, dynamic>? body,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireWriteAuthority();
    final res = await _http
        .within(_kTimeout)
        .patch(
          Uri.parse('$_baseUrl/api/$endpoint'),
          headers: headers,
          body: body != null ? jsonEncode(body) : null,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return apiPatch(endpoint, body: body, retried: nextRetried);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return await _decodeMapResponse(res);
  }

  Future<MemoryInfo> getMemoryInfo({
    String? profile,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    final res = await _http
        .within(_kTimeout)
        .get(
          Uri.parse('$_baseUrl/api/memory${_profileQuery(profile)}'),
          headers: headers,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return getMemoryInfo(profile: profile, retried: nextRetried);
      }
    }
    if (res.statusCode != 200) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return MemoryInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// The fence of a session DELETE rides in the query (Desktop sessions.ts).
  static String _identityQuery(
    Map<String, Object>? identity, {
    required bool first,
  }) {
    if (identity == null || identity.isEmpty) return '';
    final pairs = [
      for (final e in identity.entries)
        '${e.key}=${Uri.encodeQueryComponent('${e.value}')}',
    ].join('&');
    return '${first ? '?' : '&'}$pairs';
  }

  /// Sufijo `?profile=<name>` para escalar una llamada a un perfil concreto.
  /// Vacío para el perfil por defecto (sin scoping). El servidor admite este
  /// parámetro en model/*, skills, config y env.
  String? _explicitRestProfile(String? profile) =>
      sshGateway && profile?.trim().toLowerCase() == 'default'
      ? 'default'
      : validateCronProfile(profile);

  String _profileQuery(String? profile, {String sep = '?'}) {
    if (profile == null ||
        profile.isEmpty ||
        (!sshGateway && profile == 'default')) {
      return '';
    }
    return '${sep}profile=${Uri.encodeQueryComponent(profile)}';
  }

  /// GET /api/model/info — con auth (cookie de sesión o token). Escalable por
  /// perfil. Antes iba sin cabeceras y fallaba con 401 en Dashboards con login.
  Future<ModelActiveInfo> getModelInfo({
    String? profile,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    final res = await _http
        .within(_kTimeout)
        .get(
          Uri.parse('$_baseUrl/api/model/info${_profileQuery(profile)}'),
          headers: headers,
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return getModelInfo(profile: profile, retried: nextRetried);
      }
    }
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    return ModelActiveInfo.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// GET /api/model/options — requiere auth Dashboard.
  Future<List<ModelProvider>> getModelOptions({
    String? profile,
    bool explicitOnly = false,
    bool refresh = false,
  }) async {
    final params = <String>[
      if (explicitOnly) 'explicit_only=1',
      // Busts the server's per-provider model cache, like Desktop's
      // "Refresh Models" (`/api/model/options?refresh=1`).
      if (refresh) 'refresh=1',
      if (profile != null && profile.isNotEmpty && profile != 'default')
        'profile=${Uri.encodeQueryComponent(profile)}',
    ];
    final suffix = params.isEmpty ? '' : '?${params.join('&')}';
    final Map<String, dynamic> data;
    try {
      data = await apiGet('model/options$suffix');
    } on DashboardHttpException catch (error) {
      _noteRestartRequired(error);
      rethrow;
    }
    final rawProviders = data['providers'];
    final providers = rawProviders is Map
        ? rawProviders.entries.map((entry) {
            final provider = entry.value;
            if (provider is Map) {
              return {
                'slug': entry.key.toString(),
                ...provider.cast<String, dynamic>(),
              };
            }
            return {'slug': entry.key.toString(), 'name': provider.toString()};
          })
        : (rawProviders as List? ?? const []).whereType<Map>().map(
            (provider) => provider.cast<String, dynamic>(),
          );
    final result = providers.map(ModelProvider.fromJson).toList();
    // Only a catalog the server actually sent counts as it being well again:
    // a map, or a list in which every entry is a provider. An absent member,
    // another type or a list with a bad entry is not a validated catalog.
    final wellFormed =
        rawProviders is Map ||
        (rawProviders is List && rawProviders.every((entry) => entry is Map));
    if (wellFormed) _noteRestartRecovered();
    return result;
  }

  /// GET /api/model/auxiliary — asignaciones por función + principal.
  Future<Map<String, dynamic>> getAuxiliaryModels({String? profile}) =>
      apiGet('model/auxiliary${_profileQuery(profile)}');

  /// POST /api/model/set with the server's whole answer. Besides `ok` it may
  /// carry `confirm_required` + `confirm_message` (a model that needs an
  /// explicit acknowledgement: resend with [confirmExpensiveModel]) and, for
  /// the main slot, the `provider`/`model` it actually stored.
  Future<Map<String, dynamic>> assignModel({
    required String providerSlug,
    required String modelId,
    String scope = 'main',
    String task = '',
    String baseUrl = '',
    String? profile,
    bool confirmExpensiveModel = false,
  }) async {
    final Map<String, dynamic> res;
    try {
      res = await apiPost(
        'model/set${_profileQuery(profile)}',
        body: {
          'provider': providerSlug,
          'model': modelId,
          'scope': scope,
          if (task.isNotEmpty) 'task': task,
          if (baseUrl.isNotEmpty) 'base_url': baseUrl,
          if (confirmExpensiveModel) 'confirm_expensive_model': true,
        },
      );
    } on DashboardHttpException catch (error) {
      _noteRestartRequired(error);
      rethrow;
    }
    if (res['ok'] == true) _noteRestartRecovered();
    return res;
  }

  /// POST /api/model/set — requiere auth Dashboard. Escalable por perfil.
  Future<bool> setActiveModel({
    required String providerSlug,
    required String modelId,
    String scope = 'main',
    String task = '',
    String baseUrl = '',
    String apiKey = '',
    String? profile,
    bool updateReasoningEffort = false,
    String? reasoningEffort,
  }) async {
    final Map<String, dynamic> res;
    try {
      res = await apiPost(
        'model/set${_profileQuery(profile)}',
        body: {
          'provider': providerSlug,
          'model': modelId,
          'scope': scope,
          if (task.isNotEmpty) 'task': task,
          if (baseUrl.isNotEmpty) 'base_url': baseUrl,
          if (apiKey.isNotEmpty) 'api_key': apiKey,
          if (updateReasoningEffort) 'reasoning_effort': reasoningEffort,
        },
      );
    } on DashboardHttpException catch (error) {
      _noteRestartRequired(error);
      rethrow;
    }
    final accepted = (res['ok'] as bool?) ?? false;
    if (accepted) _noteRestartRecovered();
    return accepted;
  }

  /// Passive: a good model call clears the note a 503 left (no request).
  void _noteRestartRecovered() =>
      ServerRestartSignals.noteHealthy(Uri.parse(_baseUrl).host);

  /// Passive: remembers a 503 `Restart required:` the model calls report so
  /// Diagnostics can say it. Never makes a request of its own.
  void _noteRestartRequired(DashboardHttpException error) =>
      ServerRestartSignals.noteHttp(
        Uri.parse(_baseUrl).host,
        error.statusCode,
        error.body,
      );

  /// Prueba un endpoint OpenAI-compatible desde el servidor Hermes.
  ///
  /// Hacer esta sonda en el Dashboard, como Hermes Desktop, es importante:
  /// el endpoint puede estar ligado a loopback o a una red accesible desde el
  /// servidor pero no directamente desde el teléfono.
  Future<Map<String, dynamic>> validateExternalProvider({
    required String baseUrl,
    String apiKey = '',
  }) => apiPost(
    'providers/validate',
    body: {'key': 'OPENAI_BASE_URL', 'value': baseUrl, 'api_key': apiKey},
  );

  /// POST /api/providers/validate — the server's own check of a provider key
  /// before it is stored. `{ok, reachable, message}`: `ok` false with
  /// `reachable` true is a key the provider rejected; `reachable` false means
  /// no verdict (no check for that provider, or the provider did not answer).
  Future<Map<String, dynamic>> validateProviderKey(
    String key,
    String value, {
    String? profile,
  }) => apiPost(
    'providers/validate${_profileQuery(profile?.trim())}',
    body: {'key': key, 'value': value},
  );

  /// GET /api/model/moa → receta del Mixture of Agents (spec 029). Lanza si el
  /// Dashboard no está accesible/autenticado → la pantalla degrada a solo-lectura.
  Future<MoaConfig> getMoa({String? profile}) async {
    final data = await apiGet('model/moa${_profileQuery(profile)}');
    return MoaConfig.fromJson(data);
  }

  /// PUT /api/model/moa → persiste la receta (forma con presets: reenvía todos
  /// para no perder los ajenos). Devuelve true si el servidor confirmó.
  Future<bool> setMoa(MoaConfig config, {String? profile}) async {
    final res = await apiPut(
      'model/moa${_profileQuery(profile)}',
      body: config.toJson(),
    );
    return (res['ok'] as bool?) ?? true;
  }

  // ── OAuth nativo del dashboard (device_code) ─────────────────────────────
  // Más limpio que `hermes auth add` por terminal: JSON directo con url+código.
  // `provider` debe ser el id del CLI (p.ej. nous, openai-codex, xai-oauth).

  /// `GET /api/providers/oauth` → lista de providers OAuth con su `flow`
  /// (device_code/loopback/external/…). Devuelve {slug: flow}. El `flow` decide
  /// si el login es viable in-app (device_code/loopback/minimax) o requiere un
  /// CLI externo (external).
  Future<Map<String, String>> getOAuthFlows() async {
    final res = await apiGet('providers/oauth');
    final list = (res['providers'] as List?) ?? const [];
    final out = <String, String>{};
    for (final p in list) {
      if (p is Map) {
        final id = (p['id'] ?? '').toString();
        final flow = (p['flow'] ?? '').toString();
        if (id.isNotEmpty) out[id] = flow;
      }
    }
    return out;
  }

  /// `POST /api/providers/oauth/{provider}/start` → inicia el flujo y devuelve
  /// {session_id, flow, user_code, verification_url, poll_interval, expires_in}.
  Future<Map<String, dynamic>> startProviderOAuth(String provider) =>
      apiPost('providers/oauth/$provider/start', body: const {});

  /// `GET /api/providers/oauth/{provider}/poll/{session_id}` → {status,
  /// error_message}. status "pending" mientras se espera; terminal al completar.
  Future<Map<String, dynamic>> pollProviderOAuth(
    String provider,
    String sessionId,
  ) => apiGet('providers/oauth/$provider/poll/$sessionId');

  /// Resetea todos los slots auxiliares a automático (scope=auxiliary,
  /// task=__reset__).
  Future<bool> resetAuxiliaryModels({String? profile}) => setActiveModel(
    providerSlug: 'auto',
    modelId: '',
    scope: 'auxiliary',
    task: '__reset__',
    profile: profile,
  );

  // ── Perfiles de agente (NOUS Profile Builder) ────────────────────────
  // Cada perfil es un home aislado (~/.hermes/profiles/<name>/). Todo vía la
  // Dashboard API existente: cero cambios en el servidor o en el bridge.

  /// GET /api/profiles — lista de perfiles con su configuración resumida.
  Future<List<AgentProfile>> getProfiles() async {
    final data = await apiGet('profiles');
    final list = (data['profiles'] as List?) ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(AgentProfile.fromJson)
        .toList();
  }

  /// POST /api/profiles — crea un perfil. `name` es el único requerido
  /// (regex `[a-z0-9][a-z0-9_-]{0,63}`). [cloneFrom] hereda config/skills/env
  /// de un perfil existente.
  Future<Map<String, dynamic>> createProfile({
    required String name,
    String? cloneFrom,
    String? description,
  }) => apiPost(
    'profiles',
    body: {
      'name': name,
      if (cloneFrom != null && cloneFrom.isNotEmpty) 'clone_from': cloneFrom,
      if (description != null && description.isNotEmpty)
        'description': description,
    },
  );

  /// PATCH /api/profiles/{name} — renombra el perfil (`new_name` requerido).
  Future<Map<String, dynamic>> renameProfile(String name, String newName) =>
      apiPatch('profiles/$name', body: {'new_name': newName});

  /// DELETE /api/profiles/{name} — elimina el perfil.
  Future<void> deleteProfile(String name) => apiDelete('profiles/$name');

  /// GET /api/profiles/{name}/soul → {content, exists}.
  Future<Map<String, dynamic>> getProfileSoul(String name) =>
      apiGet('profiles/$name/soul');

  /// PUT /api/profiles/{name}/soul {content} — escribe el SOUL del perfil.
  Future<Map<String, dynamic>> setProfileSoul(String name, String content) =>
      apiPut('profiles/$name/soul', body: {'content': content});

  // ── Actualización de Hermes (hermes update) ──────────────────────────

  /// GET /api/hermes/update/check → {install_method, current_version, behind,
  /// update_available, can_apply, update_command}.
  Future<Map<String, dynamic>> checkUpdate({bool force = false}) =>
      apiGet(force ? 'hermes/update/check?force=true' : 'hermes/update/check');

  /// POST /api/hermes/update — LANZA `hermes update` en segundo plano y
  /// responde enseguida con `{ok, pid, action_id}` (o `already_running`). La
  /// actualización real tarda minutos y termina reiniciando gateway y
  /// Dashboard, así que una respuesta 2xx NO significa "actualizado": el
  /// llamador debe seguir la acción con [getUpdateActionStatus]. Si el socket
  /// se corta o vence el timeout, el POST pudo quedar aceptado igualmente.
  Future<DashboardUpdateApplyResult> applyUpdate({
    Duration timeout = _kTimeout,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    late final http.Response res;
    try {
      res = await _http
          .within(timeout)
          .post(Uri.parse('$_baseUrl/api/hermes/update'), headers: headers);
    } on TimeoutException {
      return const DashboardUpdateApplyResult.transportUncertain();
    } on SocketException {
      return const DashboardUpdateApplyResult.transportUncertain();
    } on http.ClientException {
      return const DashboardUpdateApplyResult.transportUncertain();
    }
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return applyUpdate(timeout: timeout, retried: nextRetried);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}: ${res.body}');
    }
    Map<String, dynamic> body = const {};
    try {
      body = await _decodeMapResponse(res);
    } on FormatException {
      body = const {};
    }
    if (body['ok'] == false) {
      final message = (body['message'] ?? body['error'] ?? '').toString();
      throw DashboardUpdateRefused(
        message.trim().isEmpty ? 'Hermes rejected the update' : message,
      );
    }
    final rawId = (body['action_id'] ?? '').toString().trim();
    DateTime? serverDate;
    try {
      final date = res.headers['date'];
      if (date != null) serverDate = HttpDate.parse(date);
    } on FormatException {
      serverDate = null;
    } on HttpException {
      serverDate = null;
    }
    return DashboardUpdateApplyResult.confirmed(
      actionId: RegExp(r'^[0-9a-f]{32}$').hasMatch(rawId) ? rawId : null,
      alreadyRunning: body['already_running'] == true,
      serverDate: serverDate,
    );
  }

  /// GET /api/actions/hermes-update/status → `{running, exit_code, pid,
  /// lines, action_id?, receipt?}`. Estado del proceso `hermes update` y cola
  /// de su log. 404 en servidores antiguos sin este endpoint.
  Future<Map<String, dynamic>> getUpdateActionStatus({int lines = 400}) =>
      apiGet('actions/hermes-update/status?lines=$lines');

  /// POST /api/ops/config-migrate — migra el esquema de config.yaml al último
  /// (lanza `hermes config migrate` en segundo plano). Migración ADITIVA: añade
  /// claves nuevas con su default y sube `_config_version`; no borra ni cambia
  /// valores existentes. Devuelve {ok, pid, name} de inmediato (es detached).
  Future<Map<String, dynamic>> migrateConfig() => apiPost('ops/config-migrate');

  // ── Estado del servidor / diagnóstico ────────────────────────────────

  /// GET /api/status → {version, release_date, gateway_running, gateway_state,
  /// gateway_pid, gateway_platforms (plat -> {state,error}), active_sessions,
  /// config_version, latest_config_version, auth_required, ...}. Solo lectura.
  Future<Map<String, dynamic>> getServerStatus() => apiGet('status');

  /// Liveness for the status line: `GET /api/status` without credentials.
  /// The route is public on the Dashboard (Hermes `PUBLIC_API_PATHS`) and is
  /// Desktop's own probe. Only an answer from the server counts: no login,
  /// login cooldown or stored token can stand in for it. Pixel QA of 1.4.1:
  /// with Tailscale off, a login that failed for want of a network armed the
  /// login cooldown, and the next probes met that cooldown's
  /// [DashboardAuthException] without any request and read «reachable».
  /// Returns the HTTP status; throws when the server does not answer.
  Future<int> publicStatusCode({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    _requireOpen();
    final res = await _http
        .within(timeout)
        .get(Uri.parse('$_baseUrl/api/status'));
    return res.statusCode;
  }

  /// Transcript almacenado por el Dashboard, con aislamiento por perfil.
  /// El API gateway de :8642 no acepta `profile`; las sesiones de perfiles
  /// secundarios deben leerse por este endpoint igual que Hermes Desktop.
  Future<List<Map<String, dynamic>>> getSessionMessages(
    String sessionId, {
    String profile = '',
  }) async {
    final normalizedProfile = profile.trim();
    final query = normalizedProfile.isEmpty
        ? ''
        : '?${Uri(queryParameters: {'profile': normalizedProfile}).query}';
    final data = await apiGet(
      'sessions/${Uri.encodeComponent(sessionId)}/messages$query',
    );
    final raw = data['messages'] ?? data['data'];
    return _strictTranscriptMessages(raw);
  }

  /// GET /api/sessions/{id}?profile= — the persisted session row of any
  /// profile, read the way Hermes Desktop does. The API server's
  /// `/p/<profile>/` route would demand that profile's own key.
  Future<Session> getSessionDetail(
    String sessionId, {
    String profile = '',
  }) async {
    final normalizedProfile = profile.trim();
    final query = normalizedProfile.isEmpty
        ? ''
        : '?${Uri(queryParameters: {'profile': normalizedProfile}).query}';
    final data = await apiGet(
      'sessions/${Uri.encodeComponent(sessionId)}$query',
    );
    final row = data['session'];
    return Session.fromJson(row is Map<String, dynamic> ? row : data);
  }

  /// Variante paginada (`order=latest`, offset hacia atrás desde el mensaje
  /// más reciente) del transcript Dashboard, igual que
  /// [ApiClient.getMessagesPage]. Dashboards antiguos responden sin metadata
  /// `pagination`: el llamador lo trata como transcript completo.
  ///
  /// [oldestFirst] pages from the start (Desktop `getSessionMessages` with
  /// `order: 'oldest'`). [inlineImages] false asks Hermes to send `[image]`
  /// for an inline image instead of its bytes. [maxBodyBytes] bounds the
  /// read: a larger page throws [SessionTranscriptTooLargeException].
  Future<SessionMessagesPage> getSessionMessagesPage(
    String sessionId, {
    String profile = '',
    int limit = 120,
    int offset = 0,
    bool oldestFirst = false,
    bool inlineImages = true,
    int? maxBodyBytes,
  }) async {
    final normalizedProfile = profile.trim();
    final boundedLimit = limit.clamp(1, 500);
    final query = Uri(
      queryParameters: {
        'limit': '$boundedLimit',
        'order': oldestFirst ? 'oldest' : 'latest',
        'offset': '$offset',
        'include_compacted': 'true',
        if (!inlineImages) 'inline_images': 'false',
        if (normalizedProfile.isNotEmpty) 'profile': normalizedProfile,
      },
    ).query;
    final endpoint =
        'sessions/${Uri.encodeComponent(sessionId)}/messages?$query';
    final data = maxBodyBytes == null
        ? await apiGet(endpoint)
        : await apiGetBounded(endpoint, maxBytes: maxBodyBytes);
    final raw = data.containsKey('messages') ? data['messages'] : data['data'];
    final resolved = data['session_id'];
    return SessionMessagesPage.fromRaw(
      rawMessages: raw,
      pagination: data['pagination'],
      paginationProvided: data.containsKey('pagination'),
      requestedLimit: boundedLimit,
      requestedOffset: offset,
      resolvedTipId: resolved is String && resolved.trim().isNotEmpty
          ? resolved.trim()
          : null,
      coverage: const {
        CoreReadCoverage.tipOnly,
        CoreReadCoverage.metadataPartial,
      },
    );
  }

  /// POST /api/gateway/restart — reinicia el gateway (acción de mantenimiento
  /// independiente de la actualización; útil para reconectar plataformas).
  Future<Map<String, dynamic>> restartGateway() => apiPost('gateway/restart');

  /// GET /api/config — configuración efectiva del servidor. No se presupone
  /// que todos los plugins redacten sus campos: cada consumidor debe extraer
  /// únicamente las rutas que necesita y descartar el resto. [profile]
  /// mantiene el mismo aislamiento que Hermes Desktop.
  Future<Map<String, dynamic>> getServerConfig({String? profile}) =>
      apiGet('config${_profileQuery(profile)}');

  /// GET /api/config/schema. Aunque el schema actual es global, conservar el
  /// scope en la petición evita mezclar una lectura con otro perfil si el
  /// Dashboard lo hace profile-aware en una versión posterior.
  Future<Map<String, dynamic>> getServerConfigSchema({String? profile}) =>
      apiGet('config/schema${_profileQuery(profile)}');

  /// GET /api/config/defaults — Hermes' built-in defaults, global like in
  /// Hermes Desktop (`getHermesConfigDefaults`, api/config.ts:165-170). Tells
  /// a value the user set apart from the default `/api/config` merges in.
  Future<Map<String, dynamic>> getServerConfigDefaults() =>
      apiGet('config/defaults');

  /// PUT /api/config con el registro completo leído y editado en memoria.
  ///
  /// Compatibilidad para editores completos. Las superficies acotadas deben
  /// preferir [putServerConfigPatch] para no reenviar configuración ajena.
  Future<Map<String, dynamic>> putServerConfigRecord(
    Map<String, dynamic> config, {
    String? profile,
    bool retried = false,
  }) => _putServerConfig(config, profile: profile, retried: retried);

  /// Aplica un fragmento de configuración mediante el deep-merge oficial del
  /// Dashboard. Es la ruta preferida para superficies acotadas: evita reenviar
  /// al móvil o de vuelta al servidor campos ajenos al ajuste que se edita.
  Future<Map<String, dynamic>> putServerConfigPatch(
    Map<String, dynamic> patch, {
    String? profile,
    bool retried = false,
  }) => _putServerConfig(patch, profile: profile, retried: retried);

  Future<Map<String, dynamic>> _putServerConfig(
    Map<String, dynamic> config, {
    String? profile,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    _requireOpen();
    _requireWriteAuthority();
    final res = await _http
        .within(_kTimeout)
        .put(
          Uri.parse('$_baseUrl/api/config${_profileQuery(profile)}'),
          headers: headers,
          body: jsonEncode({'config': config}),
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return _putServerConfig(config, profile: profile, retried: nextRetried);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DashboardHttpException(res.statusCode, body: res.body);
    }
    return await _decodeMapResponse(res);
  }

  /// POST /api/audio/speak — sintetiza mediante el proveedor TTS ya configurado
  /// en Hermes (Edge, MiniMax, etc.) y devuelve un data URL de audio.
  /// Ninguna clave de proveedor sale del servidor.
  Future<Map<String, dynamic>> synthesizeSpeech(
    String text, {
    String? profile,
    Duration? timeout,
  }) => apiPost(
    'audio/speak${_profileQuery(profile)}',
    body: {'text': text},
    timeout: timeout ?? audioSpeakRequestTimeout(text),
  );

  /// POST /api/audio/transcribe — transcribe un clip de voz con el proveedor
  /// STT ya configurado en Hermes (el mismo que usa Desktop). El clip viaja
  /// como data URL base64; ninguna clave de proveedor sale del servidor.
  Future<Map<String, dynamic>> transcribeAudio(
    String dataUrl, {
    String mimeType = 'audio/wav',
    String? profile,
    Duration? timeout,
  }) => apiPost(
    'audio/transcribe${_profileQuery(profile)}',
    body: {'data_url': dataUrl, 'mime_type': mimeType},
    timeout: timeout ?? audioTranscribeRequestTimeout(dataUrl),
  );

  /// GET /api/audio/voice-config — the profile's STT/TTS resolution for
  /// client-direct voice (Hermes Desktop `voice-client-direct.ts`). Unlike the
  /// other audio routes the answer can carry the provider's key: callers keep
  /// it in memory only (`VoiceClientConfigCache`) and never log the body.
  Future<Map<String, dynamic>> getVoiceClientConfig({String? profile}) =>
      apiGet('audio/voice-config${_profileQuery(profile)}');

  /// POST /api/audio/tts-lease — señal de precalentamiento/liberación del
  /// motor TTS, igual que los interruptores de voz de Desktop. Hermes informa
  /// de un fallo de precarga en el cuerpo, nunca como error HTTP.
  Future<Map<String, dynamic>> setTtsLease(
    String lease, {
    required bool active,
    String? profile,
  }) => apiPost(
    'audio/tts-lease${_profileQuery(profile)}',
    body: {'lease': lease, 'active': active},
    timeout: audioTtsLeaseRequestTimeout,
  );

  /// Adquirir puede cargar un modelo local en el servidor; Desktop usa 180 s.
  static const Duration audioTtsLeaseRequestTimeout = Duration(seconds: 180);

  /// POST /api/audio/stt-lease — warm-up / release of the host's local STT
  /// model for a voice-input session (Desktop `setSttLease`,
  /// `api/system.ts:241-261`). A failed pre-load comes in the body, never as
  /// an HTTP error.
  Future<Map<String, dynamic>> setSttLease(
    String lease, {
    required bool active,
    String? profile,
  }) => apiPost(
    'audio/stt-lease${_profileQuery(profile)}',
    body: {'lease': lease, 'active': active},
    timeout: audioSttLeaseRequestTimeout,
  );

  /// Desktop `AUDIO_STT_LEASE_REQUEST_TIMEOUT_MS` (180 s): the first use
  /// can download and load the model.
  static const Duration audioSttLeaseRequestTimeout = Duration(seconds: 180);

  /// Sonda sin efectos de una ruta de audio (spec 048/US5), por el MISMO
  /// camino autenticado que el resto del Dashboard. Es un `POST` con cuerpo
  /// vacío a propósito: el web server tiene un catch-all `GET /{path}` para
  /// servir el frontend, así que un GET autenticado devuelve 404 aunque la
  /// ruta POST exista (verificado contra Hermes Agent). Con POST vacío:
  /// 422/400 = la
  /// ruta existe y validó el cuerpo; 405 = solo el catch-all GET conoce esa
  /// ruta (no existe); 404 = no existe. Sin efectos: la validación corta
  /// antes de tocar STT/TTS.
  Future<int> probeAudioEndpoint(String name, {String? profile}) async {
    try {
      await apiPost('audio/$name${_profileQuery(profile)}', body: const {});
      return 200;
    } on DashboardHttpException catch (e) {
      return e.statusCode;
    }
  }

  /// Catálogo dinámico del TTS que ofrece el mismo configurador oficial de
  /// Hermes Desktop. Incluye plugins, credenciales requeridas (solo `is_set`),
  /// proveedor activo y preparación opcional.
  Future<Map<String, dynamic>> getVoiceToolsetConfig(
    String toolset, {
    String? profile,
  }) => apiGet(
    'tools/toolsets/${_voiceToolset(toolset)}/config${_profileQuery(profile)}',
  );

  Future<Map<String, dynamic>> getTtsToolsetConfig({String? profile}) =>
      getVoiceToolsetConfig('tts', profile: profile);

  Future<Map<String, dynamic>> getSttToolsetConfig({String? profile}) =>
      getVoiceToolsetConfig('stt', profile: profile);

  /// Selecciona un proveedor por el nombre exacto anunciado por el catálogo.
  /// El servidor valida la fila y persiste `tts.provider` por su camino
  /// canónico; la app nunca escribe config.yaml.
  Future<Map<String, dynamic>> setVoiceToolsetProvider(
    String toolset,
    String providerName, {
    String? profile,
  }) => apiPut(
    'tools/toolsets/${_voiceToolset(toolset)}/provider${_profileQuery(profile)}',
    body: {'provider': providerName},
  );

  Future<Map<String, dynamic>> setTtsToolsetProvider(
    String providerName, {
    String? profile,
  }) => setVoiceToolsetProvider('tts', providerName, profile: profile);

  Future<Map<String, dynamic>> setSttToolsetProvider(
    String providerName, {
    String? profile,
  }) => setVoiceToolsetProvider('stt', providerName, profile: profile);

  /// Envía claves nuevas al almacén `.env` de Hermes. Los nombres permitidos
  /// los valida el servidor contra el catálogo TTS; los valores no se leen de
  /// vuelta ni se guardan en el móvil.
  Future<Map<String, dynamic>> setVoiceToolsetCredentials(
    String toolset,
    Map<String, String> values, {
    String? profile,
  }) => apiPut(
    'tools/toolsets/${_voiceToolset(toolset)}/env${_profileQuery(profile)}',
    body: {'env': values},
  );

  Future<Map<String, dynamic>> setTtsToolsetCredentials(
    Map<String, String> values, {
    String? profile,
  }) => setVoiceToolsetCredentials('tts', values, profile: profile);

  Future<Map<String, dynamic>> setSttToolsetCredentials(
    Map<String, String> values, {
    String? profile,
  }) => setVoiceToolsetCredentials('stt', values, profile: profile);

  /// Inicia una preparación declarada por el proveedor (KittenTTS, Piper…).
  /// `key` se valida de nuevo server-side contra la allowlist oficial.
  Future<Map<String, dynamic>> startVoiceToolsetPostSetup(
    String toolset,
    String key, {
    String? profile,
  }) => apiPost(
    'tools/toolsets/${_voiceToolset(toolset)}/post-setup${_profileQuery(profile)}',
    body: {'key': key},
  );

  Future<Map<String, dynamic>> startTtsToolsetPostSetup(
    String key, {
    String? profile,
  }) => startVoiceToolsetPostSetup('tts', key, profile: profile);

  Future<Map<String, dynamic>> startSttToolsetPostSetup(
    String key, {
    String? profile,
  }) => startVoiceToolsetPostSetup('stt', key, profile: profile);

  static String _voiceToolset(String value) {
    if (value == 'tts' || value == 'stt') return value;
    throw ArgumentError.value(value, 'toolset', 'Expected tts or stt');
  }

  /// Estado de una acción larga del Dashboard, con `running`, `exit_code` y
  /// últimas líneas. [name] solo se usa con nombres definidos por Hermes.
  Future<Map<String, dynamic>> getActionStatus(String name) =>
      apiGet('actions/${Uri.encodeComponent(name)}/status');

  /// GET /api/env — credenciales conocidas del perfil, configuradas o no
  /// (Desktop `getEnvVars(profile)`). Solo se usan metadatos y `is_set`; los
  /// valores redactados nunca se guardan ni se registran.
  Future<Map<String, dynamic>> getEnvVars({String? profile}) =>
      apiGet('env${_profileQuery(profile?.trim())}');

  /// PUT /api/env — fija una variable de entorno (p.ej. la API key de un
  /// proveedor). El servidor rechaza nombres peligrosos (denylist).
  Future<bool> setEnvVar(String key, String value, {String? profile}) async {
    final target = profile?.trim() ?? '';
    final res = await apiPut(
      'env',
      body: {
        'key': key,
        'value': value,
        if (target.isNotEmpty && target != 'default') 'profile': target,
      },
    );
    return (res['ok'] as bool?) ?? false;
  }

  /// POST /api/env/reveal — el valor real de UNA variable del `.env`, solo a
  /// petición explícita del usuario (hoja de Keys, «Mostrar valor»). El
  /// servidor exige su token de sesión, limita a 5 por 30 s y lo audita. El
  /// valor sale solo por el retorno: nunca se guarda, se cachea ni se registra
  /// aquí. Sin [profile] (o `default`) el servidor usa su perfil por defecto,
  /// igual que [setEnvVar].
  Future<String?> revealEnvVar(String key, {String? profile}) async {
    final target = profile?.trim() ?? '';
    final res = await apiPost(
      'env/reveal',
      body: {
        'key': key,
        if (target.isNotEmpty && target != 'default') 'profile': target,
      },
    );
    final value = res['value'];
    return value is String ? value : null;
  }

  /// DELETE /api/env — borra una variable de entorno (p.ej. la API key de un
  /// proveedor) para desconfigurarlo. Sin [profile] el servidor actúa sobre el
  /// perfil por defecto, así que la pantalla debe pasar siempre el suyo
  /// (Desktop `deleteEnvVar(key, profile)`).
  Future<void> deleteEnvVar(String key, {String? profile}) {
    final target = profile?.trim() ?? '';
    return apiDelete(
      'env${_profileQuery(target)}',
      body: {
        'key': key,
        if (target.isNotEmpty && target != 'default') 'profile': target,
      },
    );
  }

  /// DELETE /api/providers/oauth/{id} — desconecta un proveedor OAuth del
  /// perfil indicado (Desktop `disconnectOAuthProvider(id, profile)`).
  Future<void> disconnectOAuth(String providerId, {String? profile}) =>
      apiDelete(
        'providers/oauth/${Uri.encodeComponent(providerId)}'
        '${_profileQuery(profile?.trim())}',
      );

  /// POST /api/providers/oauth/{id}/start — inicia el login OAuth (device_code).
  /// [profile] renueva la credencial de ese perfil del gateway, no la del
  /// perfil principal (Desktop `startManualProviderOAuth(provider, profile)`).
  Future<Map<String, dynamic>> startOAuth(
    String providerId, {
    String? profile,
  }) => apiPost(
    'providers/oauth/${Uri.encodeComponent(providerId)}/start'
    '${_profileQuery(profile)}',
  );

  /// DELETE /api/providers/oauth/sessions/{session} — cancels a pending
  /// device-code sign-in on the server, so an approval that lands later in
  /// the browser is not saved after the person gave up here.
  Future<void> cancelOAuthSession(String sessionId, {String? profile}) =>
      apiDelete(
        'providers/oauth/sessions/${Uri.encodeComponent(sessionId)}'
        '${_profileQuery(profile)}',
      );

  /// GET /api/providers/oauth/{id}/poll/{session} — estado del login OAuth.
  Future<Map<String, dynamic>> pollOAuth(
    String providerId,
    String sessionId, {
    String? profile,
  }) => apiGet(
    'providers/oauth/${Uri.encodeComponent(providerId)}/poll/'
    '${Uri.encodeComponent(sessionId)}${_profileQuery(profile)}',
  );

  /// GET /api/providers/oauth — the Accounts catalog of [profile]: one row per
  /// provider with `id`, `name`, `flow` (device_code / external),
  /// `cli_command` and `status.logged_in`.
  Future<List<Map<String, dynamic>>> getOAuthProviders({
    String? profile,
  }) async {
    final res = await apiGet('providers/oauth${_profileQuery(profile)}');
    final list = res['providers'];
    if (list is! List) return const [];
    return [
      for (final row in list)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  Future<List<Map<String, dynamic>>> getSkills({String? profile}) async {
    final data = await apiGetList('skills${_profileQuery(profile)}');
    return data.whereType<Map<String, dynamic>>().toList();
  }

  /// GET /api/logs — tail del log elegido con filtros server-side.
  /// Contrato (web_server.py): file ∈ {agent,errors,gateway,gui,desktop},
  /// lines ≤ 500, level/search opcionales. Devuelve {file, lines: [String]}.
  /// [component] ∈ {gateway,agent,tools,cli,cron,gui} (otro valor: 400);
  /// [profile] elige los logs de ese perfil en servidores que lo admiten (los
  /// anteriores ignoran el parámetro). Sin ellos el servidor no filtra.
  Future<List<String>> getLogs({
    String file = 'agent',
    int lines = 200,
    String? level,
    String? search,
    String? component,
    String? profile,
  }) async {
    final scopedProfile = profile?.trim() ?? '';
    final params = <String, String>{
      'file': file,
      'lines': '$lines',
      if (level != null && level.isNotEmpty) 'level': level,
      if (search != null && search.isNotEmpty) 'search': search,
      if (component != null && component.isNotEmpty) 'component': component,
      if (scopedProfile.isNotEmpty && scopedProfile != 'default')
        'profile': scopedProfile,
    };
    final query = params.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    final data = await apiGet('logs?$query');
    return (data['lines'] as List? ?? []).whereType<String>().toList();
  }

  // ── Cron job management ──────────────────────────────────────────────

  /// Elimina un cron de forma idempotente dentro de un único ámbito. Un perfil
  /// nombrado nunca puede provocar además un DELETE global/default; sin perfil
  /// se conserva la ruta histórica sin query.
  Future<void> deleteCronJob(String jobId, {String? profile}) async {
    final id = validateCronJobId(jobId);
    final scopedProfile = validateCronProfile(profile);
    final endpoint = 'cron/jobs/${Uri.encodeComponent(id)}';
    final deleted = await _deleteCronEndpoint(
      '$endpoint${_profileQuery(sshGateway ? scopedProfile ?? 'default' : scopedProfile)}',
      profile: scopedProfile ?? 'default',
    );
    if (!deleted) {
      throw const CronDeleteRejectedException();
    }
  }

  Future<bool> _deleteCronEndpoint(
    String endpoint, {
    required String profile,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    final res = await _http
        .within(_kTimeout)
        .delete(Uri.parse('$_baseUrl/api/$endpoint'), headers: headers);
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return _deleteCronEndpoint(
          endpoint,
          profile: profile,
          retried: nextRetried,
        );
      }
    }
    // 404: the job is not in that profile, so nothing was removed. Reporting
    // it as deleted hid a delete sent to the wrong profile.
    if (res.statusCode == 404) throw CronJobNotFoundException(profile);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}');
    }
    final body = res.body.trim();
    if (body.isEmpty) return true;
    try {
      final decoded = jsonDecode(body);
      return decoded is! Map || decoded['deleted'] != false;
    } on FormatException {
      // Algunos Dashboards antiguos devuelven texto/HTML con 2xx. Conservamos
      // la compatibilidad previa: solo `deleted:false` JSON es un rechazo.
      return true;
    }
  }

  Future<Map<String, dynamic>> createJob({
    required String prompt,
    required String schedule,
    String name = '',
    String deliver = 'local',
    String? profile,
  }) => apiPost(
    'cron/jobs${_profileQuery(profile)}',
    body: {
      'prompt': prompt,
      'schedule': schedule,
      'name': name,
      'deliver': deliver,
    },
  );

  static Map<String, dynamic> buildCronUpdateBody(
    Map<String, dynamic> updates,
  ) => {'updates': updates};

  Future<Map<String, dynamic>> updateJob(
    String jobId,
    Map<String, dynamic> updates, {
    String? profile,
    bool retried = false,
  }) async {
    final headers = await _authHeaders();
    final res = await _http
        .within(_kTimeout)
        .put(
          Uri.parse('$_baseUrl/api/cron/jobs/$jobId${_profileQuery(profile)}'),
          headers: headers,
          body: jsonEncode(buildCronUpdateBody(updates)),
        );
    _ingestSetCookie(res, sentCookie: headers['Cookie']);
    if (res.statusCode == 401) {
      final nextRetried = _unauthorizedRetry(
        sentCookie: headers['Cookie'],
        sentAuthorization: headers['Authorization'],
        retried: retried,
      );
      if (nextRetried != null) {
        return updateJob(
          jobId,
          updates,
          profile: profile,
          retried: nextRetried,
        );
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  void _requireOpen() {
    if (_closed) throw http.ClientException('Dashboard client is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _http.close();
  }
}

/// `timeout | transport | auth | http(code) | other`; never a URL or a body.
String classifyRestFailure(Object error) {
  if (error is DashboardAuthException) return 'auth';
  if (error is DashboardHttpException) {
    final code = error.statusCode;
    return code == 401 || code == 403 ? 'auth' : 'http($code)';
  }
  return classifyTransportFailure(error);
}

/// A background read refused because its transport is not encrypted. The
/// notification falls back to its generic text.
class BackgroundTransportRefused implements Exception {
  const BackgroundTransportRefused();

  @override
  String toString() => 'BackgroundTransportRefused';
}
