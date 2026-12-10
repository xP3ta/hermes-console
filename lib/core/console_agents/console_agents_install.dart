// «Activar» in Settings › Agents: installs and enables the Hermes plugin
// `console-agents` through the Dashboard's own plugin API, with the
// connection's ordinary Dashboard sign-in:
//
// - `GET /api/dashboard/plugins/hub`: is the plugin installed already
//   (enabled or not)?
// - `POST /api/dashboard/agent-plugins/install
//   {identifier, ref, enable: false, force: true}` when it is not;
// - `POST /api/dashboard/agent-plugins/console-agents/enable`.
//
// Hermes 0.23.x `hermes_cli/web_routers/dashboard_ui.py` and
// `hermes_cli/plugins_cmd_install.py`. Where the plugin comes from is not in
// the app: the source and the pinned commit are an advanced setting that
// starts empty, or the values given at build time
// (`CONSOLE_AGENTS_PLUGIN_SOURCE` and `CONSOLE_AGENTS_PLUGIN_REF`). The app
// writes neither a server path nor a public address of its own.
//
// Hermes' install scan marks this plugin «caution» (it starts processes and
// agents): without `force` the install is refused with «Security scan blocked
// plugin install: Requires confirmation», and `force` is how a client gives
// that confirmation (0.23.6, checked on an isolated Dashboard). Installing
// runs code on the server, so it is asked for on an explicit tap, confirmed
// with the source and its commit named and the scan's verdict said, and only
// over a path the sign-in may travel on for Console Agents (TLS, loopback, or
// Tailscale with the tunnel up). Only then «Activate» sends `force: true`.
//
// Hermes scans before it looks at what is installed, and a forced install
// over an installed plugin replaces it, so «Activate» reads the list of
// plugins first: an installed plugin is only enabled, never replaced. Without
// that list nothing is forced, and the scan's refusal is said as such.
//
// «Update» is the same install with `force: true` and no list, the way Hermes
// moves a pinned plugin to another commit (`hermes plugins update` does not).
// The running Dashboard keeps the old code until it is restarted, which the
// app cannot do.
//
// Whether to offer «Update» is decided on opening, without a tap
// ([consoleAgentsPluginOffer]). Hermes 0.23.x gives no installed commit the
// app can read (the plugin list and the plugin's `/v1/status` carry only the
// `version:` of its plugin.yaml, its install record is not served), so the
// build's plugin version (`CONSOLE_AGENTS_PLUGIN_VERSION`, the version at
// `CONSOLE_AGENTS_PLUGIN_REF`) stands for its commit, and the commit last
// installed from this phone is remembered. A new commit with the same
// version is not seen.
library;

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../services/connection_manager.dart';
import 'console_agents_auth.dart';
import 'console_agents_bridge_contract.dart';
import 'console_agents_endpoint.dart';
import 'console_agents_hub.dart';

/// Where the plugin is installed from: what Hermes can clone (`identifier`)
/// pinned to one full commit (`ref`).
final class ConsoleAgentsPluginSource {
  ConsoleAgentsPluginSource(String identifier, String ref)
    : identifier = identifier.trim(),
      ref = ref.trim().toLowerCase();

  /// The build's values; both empty unless given with `--dart-define`.
  factory ConsoleAgentsPluginSource.build() => ConsoleAgentsPluginSource(
    const String.fromEnvironment('CONSOLE_AGENTS_PLUGIN_SOURCE'),
    const String.fromEnvironment('CONSOLE_AGENTS_PLUGIN_REF'),
  );

  /// The plugin's `version:` at the build's commit; empty unless given.
  static const String buildVersion = String.fromEnvironment(
    'CONSOLE_AGENTS_PLUGIN_VERSION',
  );

  final String identifier;
  final String ref;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{40}$');

  bool get hasIdentifier =>
      identifier.isNotEmpty && !identifier.contains(RegExp(r'[\x00-\x20]'));

  bool get pinned => _sha.hasMatch(ref);

  /// Hermes accepts only a full commit for `ref`.
  bool get valid => hasIdentifier && pinned;

  /// The commit as people read it (Hermes' own messages use 12).
  String get shortRef => ref.length <= 12 ? ref : ref.substring(0, 12);
}

/// The person's source for one connection, kept on this phone. Not a secret.
final class ConsoleAgentsPluginSourceStore {
  const ConsoleAgentsPluginSourceStore(
    this.prefs,
    this.connectionId, {
    this.givenBuild,
  });

  /// Removed with the connection (`ConnectionManager._connScopedPrefixes`
  /// lists each `<keyPrefix><field>_`: a new field is added there too, or
  /// the start-up prune removes it).
  static const String keyPrefix = 'console_agents_plugin_';

  final SharedPreferences prefs;
  final String connectionId;

  /// The build's source when given (tests); else [build] is the
  /// `--dart-define` values.
  final ConsoleAgentsPluginSource? givenBuild;

  ConsoleAgentsPluginSource get build =>
      givenBuild ?? ConsoleAgentsPluginSource.build();

  String get _source => '${keyPrefix}source_$connectionId';
  String get _ref => '${keyPrefix}ref_$connectionId';
  String get _installed => '${keyPrefix}installed_$connectionId';

  /// The commit last installed from this phone on this connection, if any.
  String? installedRef() => prefs.getString(_installed);

  Future<void> writeInstalledRef(String ref) =>
      prefs.setString(_installed, ref);

  /// What was typed, else the build's. A field stored empty or blank is
  /// none: it never hides the build's value.
  ConsoleAgentsPluginSource read() {
    final build = this.build;
    String field(String key, String fallback) {
      final stored = prefs.getString(key)?.trim();
      return stored == null || stored.isEmpty ? fallback : stored;
    }

    return ConsoleAgentsPluginSource(
      field(_source, build.identifier),
      field(_ref, build.ref),
    );
  }

  /// A field left as the build's value, or empty, is not stored, so a newer
  /// build's value applies.
  Future<void> write(ConsoleAgentsPluginSource source) async {
    final build = this.build;
    Future<void> keep(String key, String value, String fallback) async {
      if (value.isEmpty || value == fallback) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, value);
      }
    }

    await keep(_source, source.identifier, build.identifier);
    await keep(_ref, source.ref, build.ref);
  }
}

/// What Settings › Agents offers for an installed plugin: one button or none.
enum ConsoleAgentsPluginOffer {
  /// Compared, or installed from here: nothing to do («Up to date»).
  current,

  /// Nothing the app can compare: only its version, and no button.
  unknown,

  /// «Update».
  update,
}

/// [serverVersion] is the plugin's on the server (`installed_version`, else
/// `plugin_version`); [wanted] the source to install (written in Advanced,
/// else the build's); [installedFromHere] the commit last installed from
/// this phone. A version that cannot be compared offers nothing and says
/// nothing ([ConsoleAgentsPluginOffer.unknown]).
ConsoleAgentsPluginOffer consoleAgentsPluginOffer({
  required String? serverVersion,
  required bool statesMode,
  required ConsoleAgentsPluginSource wanted,
  ConsoleAgentsPluginSource? build,
  String buildVersion = ConsoleAgentsPluginSource.buildVersion,
  String? installedFromHere,
}) {
  // One from before the personal mode cannot be configured from the app.
  if (!statesMode) return ConsoleAgentsPluginOffer.update;
  if (!wanted.valid) return ConsoleAgentsPluginOffer.unknown;
  if (wanted.ref == installedFromHere) return ConsoleAgentsPluginOffer.current;
  final built = build ?? ConsoleAgentsPluginSource.build();
  if (wanted.identifier != built.identifier || wanted.ref != built.ref) {
    // Another commit, written by the person.
    return ConsoleAgentsPluginOffer.update;
  }
  return switch (_newerVersion(buildVersion, serverVersion)) {
    true => ConsoleAgentsPluginOffer.update,
    false => ConsoleAgentsPluginOffer.current,
    null => ConsoleAgentsPluginOffer.unknown,
  };
}

/// Whether [a] is a later `major.minor.patch` than [b]; null when either
/// is not one.
bool? _newerVersion(String? a, String? b) {
  List<int>? parts(String? v) {
    final m = RegExp(r'^\s*v?(\d+(?:\.\d+)*)').firstMatch(v ?? '');
    return m?.group(1)!.split('.').map(int.parse).toList();
  }

  final x = parts(a);
  final y = parts(b);
  if (x == null || y == null) return null;
  for (var i = 0; i < x.length || i < y.length; i++) {
    final p = i < x.length ? x[i] : 0;
    final q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  return false;
}

enum ConsoleAgentsActivationFailure {
  /// The connection is read-only.
  readOnly,

  /// The sign-in may not travel there now: nothing was sent.
  insecurePath,

  /// The Dashboard refused the sign-in.
  signIn,

  /// The source installed something that is not `console-agents`; it was
  /// left switched off.
  wrongPlugin,

  /// Hermes refused ([ConsoleAgentsActivation.detail] says why).
  refused,

  /// Hermes' scan asked for the confirmation, but the list of plugins could
  /// not be read to know whether one is installed: nothing was forced.
  scanUnconfirmed,

  /// This Dashboard has no plugin API.
  unsupported,

  /// Network error, timeout or an answer that is not Hermes'.
  unreachable,
}

/// The result of one activation.
final class ConsoleAgentsActivation {
  const ConsoleAgentsActivation.done({
    this.restartRequired = false,
    this.alreadyInstalled = false,
    this.warnings = const [],
  }) : failure = null,
       detail = '';

  const ConsoleAgentsActivation.failed(this.failure, [this.detail = ''])
    : restartRequired = false,
      alreadyInstalled = false,
      warnings = const [];

  /// «Activate» found the plugin installed and only enabled it: the version
  /// on the server is the one that was there.
  final bool alreadyInstalled;

  final ConsoleAgentsActivationFailure? failure;

  /// Hermes' own message for a refusal, clipped.
  final String detail;

  /// Hermes says the running Dashboard cannot load the plugin: it loads after
  /// a restart.
  final bool restartRequired;
  final List<String> warnings;

  bool get ok => failure == null;
}

/// Installs and enables the plugin (tests inject a fake Dashboard).
class ConsoleAgentsInstaller {
  ConsoleAgentsInstaller({
    DashboardClient Function(SavedConnection connection)? dashboard,
    Future<bool> Function()? overlayProbe,
  }) : _dashboard = dashboard ?? DashboardClient.lazy,
       _overlayProbe = overlayProbe ?? ConsoleAgentsTicketIssuer.overlayActive;

  final DashboardClient Function(SavedConnection) _dashboard;
  final Future<bool> Function() _overlayProbe;

  /// A clone plus the plugin's Python dependencies.
  static const Duration installTimeout = Duration(minutes: 3);
  static const Duration enableTimeout = Duration(minutes: 5);

  static const int _detailLimit = 400;

  Future<ConsoleAgentsActivation> activate(
    SavedConnection connection,
    ConsoleAgentsPluginSource source,
  ) => _installAndEnable(connection, source, replace: false);

  /// Replaces the installed plugin with [source] (the person confirmed it).
  Future<ConsoleAgentsActivation> update(
    SavedConnection connection,
    ConsoleAgentsPluginSource source,
  ) => _installAndEnable(connection, source, replace: true);

  Future<ConsoleAgentsActivation> _installAndEnable(
    SavedConnection connection,
    ConsoleAgentsPluginSource source, {
    required bool replace,
  }) async {
    if (connection.readOnly) {
      return const ConsoleAgentsActivation.failed(
        ConsoleAgentsActivationFailure.readOnly,
      );
    }
    if (connection.sshGateway || !source.valid) {
      return const ConsoleAgentsActivation.failed(
        ConsoleAgentsActivationFailure.unsupported,
      );
    }
    final client = _dashboard(connection);
    try {
      final target = ConsoleAgentsEndpoint.bridge(
        ConsoleAgentsHub.dashboardOriginOf(connection),
      );
      Future<bool> mayCarry() => target.mayCarryCredentials(_overlayProbe);
      if (!await mayCarry()) {
        return const ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.insecurePath,
        );
      }
      final warnings = <String>[];
      var restart = false;
      // Only «Activate» asks: «Update» replaces whatever is there.
      final installed = replace ? false : await _installed(client);
      var already = installed == true;
      if (!already) {
        if (!await mayCarry()) {
          return const ConsoleAgentsActivation.failed(
            ConsoleAgentsActivationFailure.insecurePath,
          );
        }
        try {
          final answer = await client.apiPost(
            'dashboard/agent-plugins/install',
            body: {
              'identifier': source.identifier,
              'ref': source.ref,
              'enable': false,
              // The person confirmed the scan's «caution»; not known to be
              // absent, nothing is forced.
              'force': replace || installed == false,
            },
            timeout: installTimeout,
          );
          if (answer['ok'] == false) {
            return ConsoleAgentsActivation.failed(
              ConsoleAgentsActivationFailure.refused,
              _clip(answer['error']),
            );
          }
          final name = answer['plugin_name'];
          if (name is String &&
              name != ConsoleAgentsBridgeContract.pluginName) {
            return ConsoleAgentsActivation.failed(
              ConsoleAgentsActivationFailure.wrongPlugin,
              _clip(name),
            );
          }
          _collect(answer['warnings'], warnings);
        } on DashboardHttpException catch (error) {
          final detail = _detailOf(error.body);
          // The scan asked for the confirmation that was not given: the list
          // that would have said whether to give it could not be read.
          if (!replace &&
              error.statusCode == 400 &&
              detail.startsWith('Security scan blocked plugin install')) {
            return const ConsoleAgentsActivation.failed(
              ConsoleAgentsActivationFailure.scanUnconfirmed,
            );
          }
          // Already there (a Hermes that does not scan, or one whose list
          // could not be read): only enabling is left. Nothing is
          // overwritten.
          if (replace ||
              error.statusCode != 400 ||
              !detail.contains('already exists')) {
            rethrow;
          }
          already = true;
        }
      }
      if (!await mayCarry()) {
        return const ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.insecurePath,
        );
      }
      final enabled = await client.apiPost(
        'dashboard/agent-plugins/'
        '${ConsoleAgentsBridgeContract.pluginName}/enable',
        timeout: enableTimeout,
      );
      if (enabled['ok'] == false) {
        return ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.refused,
          _clip(enabled['error']),
        );
      }
      restart = _mustRestart(enabled);
      _collect(enabled['warnings'], warnings);
      return ConsoleAgentsActivation.done(
        restartRequired: restart,
        alreadyInstalled: already,
        warnings: warnings,
      );
    } on DashboardHttpException catch (error) {
      return switch (error.statusCode) {
        401 || 403 => const ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.signIn,
        ),
        404 || 405 => const ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.unsupported,
        ),
        _ => ConsoleAgentsActivation.failed(
          ConsoleAgentsActivationFailure.refused,
          _clip(_detailOf(error.body)),
        ),
      };
    } on DashboardAuthException {
      return const ConsoleAgentsActivation.failed(
        ConsoleAgentsActivationFailure.signIn,
      );
    } on Object {
      return const ConsoleAgentsActivation.failed(
        ConsoleAgentsActivationFailure.unreachable,
      );
    } finally {
      client.close();
    }
  }

  /// Whether the plugin is installed, enabled or not
  /// (`GET /api/dashboard/plugins/hub`, every 0.23.x); null when the list
  /// cannot be read. A refused sign-in is final.
  Future<bool?> _installed(DashboardClient client) async {
    final Map<String, dynamic> hub;
    try {
      hub = await client.apiGet('dashboard/plugins/hub');
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) rethrow;
      return null;
    }
    final rows = hub['plugins'];
    if (rows is! List) return null;
    return rows.any(
      (row) =>
          row is Map && row['name'] == ConsoleAgentsBridgeContract.pluginName,
    );
  }

  /// Whether the running Dashboard cannot load what the enable brought. Hermes'
  /// `restart_required` alone also means «no messaging gateway answered»,
  /// which this plugin's routes do not need (Console Code's `mustRestart`).
  /// An update over an enabled plugin answers `unchanged` with no
  /// `activation`: there `/v1/status` says whether to restart.
  static bool _mustRestart(Map<String, dynamic> answer) {
    final activation = answer['activation'];
    if (activation is! Map) return false;
    final error = activation['load_error'];
    final missing = activation['missing_in'];
    return (error != null && error != false && error != '') ||
        (missing is List && missing.contains('backend'));
  }

  static void _collect(Object? raw, List<String> into) {
    if (raw is! List) return;
    for (final w in raw.take(5)) {
      final text = _clip(w);
      if (text.isNotEmpty) into.add(text);
    }
  }

  /// FastAPI's `{"detail": "…"}`.
  static String _detailOf(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] is String) {
        return decoded['detail'] as String;
      }
    } on Object {
      // Not JSON (a proxy page): nothing to show.
    }
    return '';
  }

  static String _clip(Object? value) {
    final text = value is String ? value.trim() : '';
    return text.length <= _detailLimit
        ? text
        : '${text.substring(0, _detailLimit)}…';
  }
}
