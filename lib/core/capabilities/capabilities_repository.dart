// Capabilities hub — one repository over the profile's own backend.
//
// Endpoints are the ones Hermes Desktop's Capabilities area calls:
//   skills   GET /api/skills · PUT /api/skills/toggle
//            GET|PUT /api/skills/content · POST /api/skills   (read, rewrite, create)
//            GET /api/skills/hub/{official,sources,search}
//            POST /api/skills/hub/{install,uninstall,update}
//            GET /api/actions/{name}/status        (background action poll)
//   plugins  GET /api/dashboard/plugins/{catalog,hub}
//            POST /api/dashboard/agent-plugins/install · …/{n}/{enable,disable,update}
//            DELETE /api/dashboard/agent-plugins/{n}
//   MCP      GET /api/mcp/{catalog,servers} · POST /api/mcp/catalog/install
//            PUT /api/mcp/servers/{n}/enabled · DELETE /api/mcp/servers/{n}
//            POST /api/mcp/servers[/{n}/test|/{n}/auth] · GET /api/mcp/oauth/flows/{id}
//   MCP live RPC mcp.servers.status · GET /api/logs (on demand, one read)
//   hosted   RPC connectors.{list,catalog,accounts,connect,operation.status,
//            operation.wake,accounts.remove,tools,policy.get,policy.set}
//            · connection.respond
//
// No "teach a skill" flow is wired: the server exposes no route for it, so it
// stays unverified and unimplemented.
//
// Every capability is detected per server: a 404/405 (REST) or -32601 (RPC)
// marks it unsupported for this repository's lifetime and the UI hides it
// with an honest note. Nothing is ever faked.
import 'dart:async';

import '../models/admin_integrations.dart';
import '../models/desktop_control_center.dart';
import '../services/connection_manager.dart'
    show DashboardAuthException, DashboardHttpException;
import '../services/desktop_control_gateway.dart';
import '../services/tui_gateway_client.dart'
    show TuiGatewayRpcError, TuiGatewayRpcFailureKind;
import 'capability_models.dart';
import 'connector_policy.dart';
import 'mcp_log_filter.dart';
import 'mcp_runtime_status.dart';

/// Minimal REST surface (implemented by `DashboardClient`).
abstract interface class CapabilitiesRest {
  Future<Map<String, dynamic>> get(String endpoint);
  Future<Map<String, dynamic>> post(
    String endpoint, {
    Map<String, dynamic>? body,
    Duration? timeout,
  });
  Future<Map<String, dynamic>> put(String endpoint, Map<String, dynamic> body);
  Future<void> delete(String endpoint);
}

/// Gateway JSON-RPC call (implemented by `TuiGatewayClient`).
typedef CapabilitiesRpc =
    Future<Map<String, dynamic>> Function(
      String method,
      Map<String, dynamic> params,
    );

/// Server features the hub probes.
enum CapabilityFeature {
  skillsList,
  skillToggle,
  officialSkills,
  hubSearch,
  skillInstall,
  skillPreview,
  skillScan,
  skillContent,
  skillWrite,
  skillCreate,
  envSet,
  skillsUpdate,
  pluginCatalog,
  pluginInstalled,
  pluginMutations,
  pluginsManage,
  mcpCatalog,
  mcpServers,
  mcpStatus,
  mcpLogs,
  hostedConnectors,
  connectorPolicy,
  connectorTools,
}

enum CapabilityFailureKind {
  unsupported,
  forbidden,
  rejected,
  unavailable,
  blockedByScan,

  /// The request may still have landed (client timeout): refresh, never retry.
  uncertain,
  invalidResponse,
}

final class CapabilityFailure implements Exception {
  final CapabilityFailureKind kind;

  /// Short, sanitised server detail (last log line / error reason). Never a
  /// secret: only emitted for action logs and connector reasons.
  final String detail;

  /// High-risk finding count of a blocked skill install, when stated.
  final int? findings;

  const CapabilityFailure(this.kind, {this.detail = '', this.findings});

  @override
  String toString() => 'CapabilityFailure(${kind.name})';
}

/// Cooperative cancel / pause handle for the action loop. A cancelled loop
/// ends with [CapabilityActionAbandoned]; a paused one (app in background,
/// route covered) makes no reads until [resume], which reads exactly once.
final class CapabilityActionToken {
  bool _cancelled = false;
  Completer<void>? _gate;

  bool get cancelled => _cancelled;
  bool get paused => _gate != null;

  void cancel() {
    _cancelled = true;
    _release();
  }

  void pause() {
    if (!_cancelled) _gate ??= Completer<void>();
  }

  void resume() => _release();

  void _release() {
    final gate = _gate;
    _gate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  Future<void> _untilResumed() async {
    while (_gate != null) {
      await _gate!.future;
    }
  }
}

/// The action loop was cancelled: not a success and not a failure to report.
final class CapabilityActionAbandoned implements Exception {
  const CapabilityActionAbandoned();

  @override
  String toString() => 'CapabilityActionAbandoned';
}

class CapabilitiesRepository implements HermesMcpProvisioningGateway {
  final CapabilitiesRest rest;
  final CapabilitiesRpc? rpc;
  final String profile;
  final Duration actionPollInterval;
  final Duration actionTimeout;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _clock;
  final Map<CapabilityFeature, bool> _support = {};

  CapabilitiesRepository({
    required this.rest,
    this.rpc,
    this.profile = '',
    this.actionPollInterval = const Duration(milliseconds: 1200),
    this.actionTimeout = const Duration(minutes: 10),
    Future<void> Function(Duration)? sleep,
    DateTime Function()? clock,
  }) : _sleep = sleep ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now;

  /// `true` supported, `false` unsupported, `null` not probed yet.
  bool? supports(CapabilityFeature feature) => _support[feature];

  /// What this repository has probed so far, to keep with a cached read.
  Map<CapabilityFeature, bool> get probedSupport => Map.unmodifiable(_support);

  /// Takes what another repository of the same server probed (a cached
  /// read shown without loading), never overriding its own probes.
  void adoptSupport(Map<CapabilityFeature, bool> probed) {
    for (final entry in probed.entries) {
      _support.putIfAbsent(entry.key, () => entry.value);
    }
  }

  String get _q {
    final value = profile.trim();
    if (value.isEmpty || value == 'default') return '';
    return 'profile=${Uri.encodeQueryComponent(value)}';
  }

  String _withProfile(String endpoint) {
    final q = _q;
    if (q.isEmpty) return endpoint;
    return endpoint.contains('?') ? '$endpoint&$q' : '$endpoint?$q';
  }

  Map<String, dynamic> _profileBody([Map<String, dynamic>? body]) {
    final value = profile.trim();
    return {
      ...?body,
      if (value.isNotEmpty && value != 'default') 'profile': value,
    };
  }

  Future<T> _call<T>(
    CapabilityFeature feature,
    Future<T> Function() run,
  ) async {
    if (_support[feature] == false) {
      throw const CapabilityFailure(CapabilityFailureKind.unsupported);
    }
    try {
      final result = await run();
      _support[feature] = true;
      return result;
    } on CapabilityFailure {
      rethrow;
    } on DashboardAuthException {
      throw const CapabilityFailure(CapabilityFailureKind.forbidden);
    } on DashboardHttpException catch (error) {
      final status = error.statusCode;
      // A 404 that names its reason is the route answering, not a missing
      // route: an unknown `?profile=` («Profile 'x' does not exist.») must
      // read as a failure with that reason, never latch the feature off for
      // the repository's lifetime as an empty «unsupported» list.
      final detail = _detailOf(error.body);
      if (status == 404 && detail.isNotEmpty && detail != 'Not Found') {
        throw CapabilityFailure(CapabilityFailureKind.rejected, detail: detail);
      }
      if (status == 404 || status == 405) {
        _support[feature] = false;
        throw const CapabilityFailure(CapabilityFailureKind.unsupported);
      }
      if (status == 401 || status == 403) {
        throw const CapabilityFailure(CapabilityFailureKind.forbidden);
      }
      if (status >= 400 && status < 500) {
        throw CapabilityFailure(
          CapabilityFailureKind.rejected,
          detail: _detailOf(error.body),
        );
      }
      throw const CapabilityFailure(CapabilityFailureKind.unavailable);
    } on TuiGatewayRpcError catch (error) {
      if (error.code == -32601) {
        _support[feature] = false;
        throw const CapabilityFailure(CapabilityFailureKind.unsupported);
      }
      throw CapabilityFailure(
        CapabilityFailureKind.rejected,
        detail: error.reason ?? '',
      );
    } on TypeError {
      throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
    } on FormatException {
      throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
    } on TimeoutException {
      throw const CapabilityFailure(CapabilityFailureKind.unavailable);
    } on Exception {
      // The dashboard could not be reached (socket error, no dashboard).
      throw const CapabilityFailure(CapabilityFailureKind.unavailable);
    }
  }

  static String _detailOf(String body) {
    final match = RegExp(r'"detail"\s*:\s*"([^"]{1,240})"').firstMatch(body);
    return match?.group(1) ?? '';
  }

  static List<Map<String, dynamic>> _list(Object? value) => value is List
      ? value
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList(growable: false)
      : throw const FormatException('list expected');

  static String _seg(String value) {
    final clean = value.trim();
    if (clean.isEmpty ||
        clean.length > 200 ||
        clean.contains('..') ||
        clean.contains('\\') ||
        clean.contains('\u0000')) {
      throw const CapabilityFailure(CapabilityFailureKind.rejected);
    }
    return Uri.encodeComponent(clean);
  }

  // ── Skills ──────────────────────────────────────────────────────────────

  Future<List<CapabilityItem>> installedSkills() =>
      _call(CapabilityFeature.skillsList, () async {
        final result = await rest.get(_withProfile('skills'));
        return _list(result['data'] ?? result['skills'])
            .map(CapabilityItem.installedSkill)
            .whereType<CapabilityItem>()
            .toList(growable: false);
      });

  Future<List<CapabilityItem>> officialSkills() =>
      _call(CapabilityFeature.officialSkills, () async {
        final result = await rest.get(_withProfile('skills/hub/official'));
        return _list(result['skills'])
            .map((row) => CapabilityItem.hubSkill(row, official: true))
            .whereType<CapabilityItem>()
            .toList(growable: false);
      });

  Future<List<CapabilityItem>> searchHub(String query) {
    final q = query.trim();
    if (q.length < 2) return Future.value(const []);
    return _call(CapabilityFeature.hubSearch, () async {
      final result = await rest.get(
        _withProfile(
          'skills/hub/search?q=${Uri.encodeQueryComponent(q)}&limit=30',
        ),
      );
      final installed = result['installed'] is Map
          ? (result['installed'] as Map).keys.map((k) => '$k').toSet()
          : const <String>{};
      return _list(result['results'])
          .map(
            (row) =>
                CapabilityItem.hubSkill(row, installedIdentifiers: installed),
          )
          .whereType<CapabilityItem>()
          .toList(growable: false);
    });
  }

  Future<SkillPreview> skillPreview(
    String identifier,
  ) => _call(CapabilityFeature.skillPreview, () async {
    final result = await rest.get(
      _withProfile(
        'skills/hub/preview?identifier=${Uri.encodeQueryComponent(identifier.trim())}',
      ),
    );
    return SkillPreview.fromJson(result);
  });

  /// Install-time security scan, without installing.
  Future<SkillScan> skillScan(
    String identifier,
  ) => _call(CapabilityFeature.skillScan, () async {
    final result = await rest.get(
      _withProfile(
        'skills/hub/scan?identifier=${Uri.encodeQueryComponent(identifier.trim())}',
      ),
    );
    return SkillScan.fromJson(result);
  });

  /// A 404 whose detail names the skill is a missing *skill*; a bare "Not
  /// Found" is a missing *route* (`_call` then marks the feature unsupported).
  static CapabilityFailure? _skillMissing(DashboardHttpException error) {
    if (error.statusCode != 404) return null;
    final detail = _detailOf(error.body);
    if (!detail.startsWith("Skill '")) return null;
    return CapabilityFailure(CapabilityFailureKind.rejected, detail: detail);
  }

  /// The raw SKILL.md of an installed skill, exactly as stored.
  Future<SkillDocument> skillContent(String name) =>
      _call(CapabilityFeature.skillContent, () async {
        try {
          final result = await rest.get(
            _withProfile(
              'skills/content?name=${Uri.encodeQueryComponent(name.trim())}',
            ),
          );
          return SkillDocument.fromJson(result);
        } on DashboardHttpException catch (error) {
          throw _skillMissing(error) ?? error;
        }
      });

  /// Replaces the SKILL.md of an existing skill (full rewrite).
  Future<void> updateSkillContent(String name, String content) => _call(
    CapabilityFeature.skillWrite,
    () async {
      try {
        final result = await rest.put(
          _withProfile('skills/content'),
          _profileBody({'name': name.trim(), 'content': content}),
        );
        if (result['success'] != true && result['ok'] != true) {
          throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
        }
      } on DashboardHttpException catch (error) {
        throw _skillMissing(error) ?? error;
      }
    },
  );

  /// Creates a skill. A server without the route answers 405 (the path exists
  /// for reading), which marks creation unsupported for this repository.
  Future<void> createSkill(
    String name,
    String content, {
    String category = '',
  }) => _call(CapabilityFeature.skillCreate, () async {
    final result = await rest.post(
      _withProfile('skills'),
      body: _profileBody({
        'name': name.trim(),
        'content': content,
        if (category.trim().isNotEmpty) 'category': category.trim(),
      }),
      timeout: const Duration(seconds: 45),
    );
    if (result['success'] != true && result['ok'] != true) {
      throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
    }
  });

  Future<void> setSkillEnabled(String name, bool enabled) =>
      _call(CapabilityFeature.skillToggle, () async {
        final result = await rest.put(
          _withProfile('skills/toggle'),
          _profileBody({'name': name.trim(), 'enabled': enabled}),
        );
        if (result['ok'] != true) {
          throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
        }
      });

  /// Starts `hermes skills install` on the server and waits for its exit.
  Future<CapabilityActionStatus> installSkill(
    String identifier, {
    void Function(CapabilityActionStatus)? onProgress,
    CapabilityActionToken? token,
  }) => _runAction(
    CapabilityFeature.skillInstall,
    'skills/hub/install',
    _profileBody({'identifier': identifier.trim()}),
    onProgress,
    token,
  );

  Future<CapabilityActionStatus> uninstallSkill(
    String name, {
    void Function(CapabilityActionStatus)? onProgress,
    CapabilityActionToken? token,
  }) => _runAction(
    CapabilityFeature.skillInstall,
    'skills/hub/uninstall',
    _profileBody({'name': name.trim()}),
    onProgress,
    token,
  );

  Future<CapabilityActionStatus> updateSkills({
    void Function(CapabilityActionStatus)? onProgress,
    CapabilityActionToken? token,
  }) => _runAction(
    CapabilityFeature.skillsUpdate,
    'skills/hub/update',
    _profileBody(),
    onProgress,
    token,
  );

  Future<CapabilityActionStatus> _runAction(
    CapabilityFeature feature,
    String endpoint,
    Map<String, dynamic> body,
    void Function(CapabilityActionStatus)? onProgress,
    CapabilityActionToken? token,
  ) async {
    await _gate(token);
    final started = await _call(
      feature,
      () => rest.post(_withProfile(endpoint), body: body),
    );
    final name = '${started['name'] ?? ''}'.trim();
    if (started['ok'] != true || name.isEmpty) {
      throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
    }
    return (await _followAction(
      feature,
      name,
      onProgress,
      null,
      token: token,
    ))!;
  }

  /// Every request of an action waits here first: cancelled → abandoned,
  /// paused → held until resumed (or cancelled).
  Future<void> _gate(CapabilityActionToken? token) async {
    if (token == null) return;
    if (token.cancelled) throw const CapabilityActionAbandoned();
    await token._untilResumed();
    if (token.cancelled) throw const CapabilityActionAbandoned();
  }

  /// Polls `GET actions/{name}/status` until the action exits, on the one
  /// shared cadence. [shouldStop] is asked before every read: once true the
  /// follow ends with `null` and no further request (the server process keeps
  /// running). The loop never outlives its [token]: cancelled → abandoned,
  /// paused → no reads until resumed (then one read, and on only while still
  /// running). Gives up after [actionTimeout] of the repository clock or of
  /// accumulated poll intervals, whichever comes first.
  Future<CapabilityActionStatus?> _followAction(
    CapabilityFeature feature,
    String name,
    void Function(CapabilityActionStatus)? onProgress,
    bool Function()? shouldStop, {
    bool throwOnFailure = true,
    CapabilityActionToken? token,
  }) async {
    final deadline = _clock().add(actionTimeout);
    var elapsed = Duration.zero;
    var silent = 0;
    while (true) {
      if (shouldStop?.call() ?? false) return null;
      await _gate(token);
      final CapabilityActionStatus status;
      try {
        status = await _call(
          feature,
          () async => CapabilityActionStatus.fromJson(
            await rest.get('actions/${_seg(name)}/status?lines=200'),
          ),
        );
        silent = 0;
      } on CapabilityFailure catch (error) {
        // The server keeps running the action when the phone loses the line
        // for a moment. Ask again a couple of times; if it stays silent the
        // action may have finished, so it is "uncertain", never "failed".
        if (error.kind != CapabilityFailureKind.unavailable) rethrow;
        if (++silent >= 3) {
          throw const CapabilityFailure(CapabilityFailureKind.uncertain);
        }
        await _sleep(actionPollInterval);
        elapsed += actionPollInterval;
        continue;
      }
      if (token?.cancelled ?? false) throw const CapabilityActionAbandoned();
      onProgress?.call(status);
      if (!status.running) {
        if (status.succeeded || !throwOnFailure) return status;
        throw CapabilityFailure(
          status.blockedByScan
              ? CapabilityFailureKind.blockedByScan
              : CapabilityFailureKind.rejected,
          detail: status.tail,
          findings: status.scanFindings,
        );
      }
      if (_clock().isAfter(deadline) || elapsed >= actionTimeout) {
        throw const CapabilityFailure(CapabilityFailureKind.unavailable);
      }
      await _sleep(actionPollInterval);
      elapsed += actionPollInterval;
    }
  }

  // ── Plugins ─────────────────────────────────────────────────────────────

  Future<List<CapabilityItem>> pluginCatalog() =>
      _call(CapabilityFeature.pluginCatalog, () async {
        final result = await rest.get('dashboard/plugins/catalog');
        final removed = result['removed'] is List
            ? _list(result['removed'])
            : const <Map<String, dynamic>>[];
        return _list(result['entries'])
            .map(CapabilityItem.catalogPlugin)
            .whereType<CapabilityItem>()
            .map((item) => _markRemoved(item, removed))
            .toList(growable: false);
      });

  static String _repoKey(Object? value) => '${value ?? ''}'
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'/+$'), '')
      .replaceAll(RegExp(r'\.git$'), '');

  /// The catalog's blocklist is enforced by the installer; Console shows the
  /// reason and offers no install for a listed name or repo.
  static CapabilityItem _markRemoved(
    CapabilityItem item,
    List<Map<String, dynamic>> removed,
  ) {
    final repo = _repoKey(item.disclosure.repo);
    for (final row in removed) {
      final byName = '${row['name'] ?? ''}'.trim() == item.installId;
      final byRepo = repo.isNotEmpty && _repoKey(row['repo']) == repo;
      if (!byName && !byRepo) continue;
      final reason = '${row['reason'] ?? ''}'.trim();
      return item.copyWith(
        disclosure: item.disclosure.withRemoved(
          reason.isEmpty ? 'removed' : reason,
        ),
      );
    }
    return item;
  }

  Future<List<CapabilityItem>> installedPlugins() =>
      _call(CapabilityFeature.pluginInstalled, () async {
        final result = await rest.get(_withProfile('dashboard/plugins/hub'));
        final rows = _list(result['plugins']);
        _hiddenPlugins = {
          for (final row in rows)
            if (row['user_hidden'] == true) '${row['name'] ?? ''}'.trim(),
        };
        return rows
            .where((row) => row['user_hidden'] != true)
            .map(CapabilityItem.installedPlugin)
            .whereType<CapabilityItem>()
            .toList(growable: false);
      });

  /// Plugins the dashboard hides (`dashboard.hidden_plugins`), by name, as
  /// of the last [installedPlugins] read: a list built from
  /// `plugins.manage` leaves them out too.
  Set<String> get hiddenPlugins => _hiddenPlugins;
  Set<String> _hiddenPlugins = const {};

  /// `true` when the hub is on the default/unscoped profile, where the
  /// server's launch-profile REST flags are authoritative.
  bool get usesDefaultProfile => _defaultProfile;

  bool get _defaultProfile {
    final value = profile.trim();
    return value.isEmpty || value == 'default';
  }

  /// `plugins.manage` list: the installed state of the hub profile.
  Future<List<InstalledPluginRow>> installedPluginsRpc() =>
      _call(CapabilityFeature.pluginsManage, () async {
        final result = await _rpc('plugins.manage', {'action': 'list'});
        return _list(result['plugins'])
            .map(InstalledPluginRow.tryParse)
            .whereType<InstalledPluginRow>()
            .toList(growable: false);
      });

  /// Runs a plugin mutation on the hub profile through `plugins.manage`.
  /// Without the method, the REST routes (server launch profile) are used
  /// only when the hub is on the default profile; otherwise the mutation is
  /// unsupported and the UI hides it.
  Future<T> _pluginMutation<T>(
    Map<String, dynamic> params,
    T Function(Map<String, dynamic>) parse,
    Future<T> Function() viaRest,
  ) async {
    final call = rpc;
    if (call != null && _support[CapabilityFeature.pluginsManage] != false) {
      try {
        final result = await _call(CapabilityFeature.pluginsManage, () async {
          try {
            return await _rpc('plugins.manage', params);
          } on TuiGatewayRpcError catch (error) {
            if (error.failureKind == TuiGatewayRpcFailureKind.timeout) {
              throw const CapabilityFailure(CapabilityFailureKind.uncertain);
            }
            rethrow;
          }
        });
        _support[CapabilityFeature.pluginMutations] = true;
        return parse(result);
      } on CapabilityFailure catch (error) {
        if (error.kind != CapabilityFailureKind.unsupported) rethrow;
      }
    }
    if (!_defaultProfile) {
      _support[CapabilityFeature.pluginMutations] = false;
      throw const CapabilityFailure(CapabilityFailureKind.unsupported);
    }
    return _call(CapabilityFeature.pluginMutations, viaRest);
  }

  PluginMutationResult _checked(PluginMutationResult result) {
    if (result.scanBlocked) {
      // Never retried with `force`: that needs an explicit user decision.
      throw CapabilityFailure(
        CapabilityFailureKind.blockedByScan,
        detail: [
          if (result.scanVerdict.isNotEmpty) result.scanVerdict,
          ...result.scanFindingLines,
        ].join('\n'),
        findings: result.scanFindingCount == 0 ? null : result.scanFindingCount,
      );
    }
    if (!result.ok && !result.consentRequired) {
      throw const CapabilityFailure(CapabilityFailureKind.rejected);
    }
    return result;
  }

  /// Installs a catalog plugin. It lands disabled: switching it on is a
  /// separate, explicit step (portable packages are installed disabled by the
  /// server in any case).
  Future<PluginMutationResult> installPlugin(String catalogName) {
    final name = catalogName.trim();
    return _pluginMutation(
      {
        'action': 'install',
        'catalog_name': name,
        'enable': false,
        'force': false,
      },
      (json) => _checked(PluginMutationResult.fromJson(json)),
      () async => _checked(
        PluginMutationResult.fromJson(
          await rest.post(
            'dashboard/agent-plugins/install',
            body: {
              'identifier': '',
              'catalog_name': name,
              'force': false,
              'enable': false,
            },
            timeout: const Duration(minutes: 3),
          ),
        ),
      ),
    );
  }

  Future<PluginMutationResult> updatePlugin(
    String name, {
    bool acceptCapabilities = false,
  }) => _pluginMutation(
    {
      'action': 'update',
      'name': name.trim(),
      if (acceptCapabilities) 'accept_capabilities': true,
    },
    (json) => _checked(PluginMutationResult.fromJson(json)),
    () async => _checked(
      PluginMutationResult.fromJson(
        await rest.post(
          'dashboard/agent-plugins/${_seg(name)}/update',
          body: acceptCapabilities ? {'accept_capabilities': true} : null,
          timeout: const Duration(minutes: 3),
        ),
      ),
    ),
  );

  /// Toggles by canonical [key] (Desktop sends the key only). [name] is used
  /// only by the REST fallback.
  Future<PluginMutationResult> setPluginEnabled(
    String name,
    bool enabled, {
    String key = '',
  }) async {
    final canonical = key.trim();
    // Names collide across categories (`image_gen/fal`, `video_gen/fal`): a
    // keyless row is read-only for the profile-aware path, as on Desktop.
    if (canonical.isEmpty &&
        rpc != null &&
        _support[CapabilityFeature.pluginsManage] != false) {
      throw const CapabilityFailure(CapabilityFailureKind.rejected);
    }
    return _pluginMutation(
      {'action': 'toggle', 'key': canonical, 'enable': enabled},
      (json) => _checked(PluginMutationResult.fromJson(json)),
      () async {
        final result = await rest.post(
          'dashboard/agent-plugins/${_seg(name)}/${enabled ? 'enable' : 'disable'}',
        );
        if (result['ok'] != true) {
          throw const CapabilityFailure(CapabilityFailureKind.rejected);
        }
        return const PluginMutationResult(ok: true);
      },
    );
  }

  Future<void> removePlugin(String name) async {
    await _pluginMutation(
      {'action': 'remove', 'name': name.trim()},
      (json) => _checked(PluginMutationResult.fromJson(json)),
      () async {
        await rest.delete('dashboard/agent-plugins/${_seg(name)}');
        return const PluginMutationResult(ok: true);
      },
    );
  }

  // ── MCP ─────────────────────────────────────────────────────────────────

  Future<List<CapabilityItem>> mcpCatalog() =>
      _call(CapabilityFeature.mcpCatalog, () async {
        final result = await rest.get(_withProfile('mcp/catalog'));
        return _list(result['entries'] ?? result['servers'])
            .map(CapabilityItem.catalogMcp)
            .whereType<CapabilityItem>()
            .toList(growable: false);
      });

  Future<List<CapabilityItem>> mcpServers() =>
      _call(CapabilityFeature.mcpServers, () async {
        final result = await rest.get(_withProfile('mcp/servers'));
        return _list(result['servers'])
            .map(CapabilityItem.mcpServer)
            .whereType<CapabilityItem>()
            .toList(growable: false);
      });

  /// Installs a catalog MCP entry through the server's secret path.
  ///
  /// [environment] values are secrets: only keys in [declaredEnv] are sent
  /// (when given), values never reach an error, log or notice, and a git
  /// bootstrap (`background: true`) is followed to its exit.
  /// Cached runtime state per configured server, keyed by name. One RPC;
  /// `-32601` marks it unsupported and callers keep today's static rows.
  Future<Map<String, McpRuntimeRow>> mcpRuntimeStatus() =>
      _call(CapabilityFeature.mcpStatus, () async {
        final result = await _rpc(
          'mcp.servers.status',
          const {},
          feature: CapabilityFeature.mcpStatus,
        );
        final servers = result['servers'];
        if (servers is! List) throw const FormatException('list expected');
        return {
          for (final row in servers.map(McpRuntimeRow.tryParse).nonNulls)
            row.name: row,
        };
      });

  /// One read of the server's log for [server]. stdio servers log into the
  /// shared MCP stderr file (cut to their own sections); others are found in
  /// the agent log by name. Lines are returned to the caller and never kept.
  Future<List<String>> mcpLogLines(String server, {required bool stdio}) =>
      _call(CapabilityFeature.mcpLogs, () async {
        final query = stdio
            ? 'logs?file=mcp&lines=500'
            : 'logs?file=agent&lines=300'
                  '&search=${Uri.encodeQueryComponent(server)}';
        final result = await rest.get(_withProfile(query));
        final lines = result['lines'];
        if (lines is! List) throw const FormatException('list expected');
        final text = lines.whereType<String>().toList(growable: false);
        return stdio ? filterStdioSections(text, server) : text;
      });

  Future<void> installMcp(
    String name, {
    Map<String, String> environment = const {},
    List<String>? declaredEnv,
    void Function(CapabilityActionStatus)? onProgress,
    CapabilityActionToken? token,
  }) async {
    await _gate(token);
    final env = <String, String>{};
    for (final entry in environment.entries) {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$').hasMatch(entry.key)) {
        throw const CapabilityFailure(CapabilityFailureKind.rejected);
      }
      if (declaredEnv != null && !declaredEnv.contains(entry.key)) continue;
      env[entry.key] = entry.value;
    }
    final Map<String, dynamic> result;
    try {
      result = await _call(
        CapabilityFeature.mcpCatalog,
        () => rest.post(
          _withProfile('mcp/catalog/install'),
          body: _profileBody({
            'name': name.trim(),
            'env': Map<String, String>.of(env),
            'enable': true,
          }),
          timeout: const Duration(minutes: 2),
        ),
      );
    } on CapabilityFailure catch (error) {
      throw CapabilityFailure(
        error.kind,
        detail: _redact(error.detail, env.values),
      );
    } finally {
      env.clear();
    }
    if (result['ok'] != true) {
      throw const CapabilityFailure(CapabilityFailureKind.rejected);
    }
    final action = '${result['action'] ?? ''}'.trim();
    if (result['background'] == true && action.isNotEmpty) {
      await _followAction(
        CapabilityFeature.mcpCatalog,
        action,
        onProgress,
        null,
        token: token,
      );
    }
  }

  static String _redact(String text, Iterable<String> secrets) {
    var out = text;
    for (final secret in secrets) {
      if (secret.isNotEmpty) out = out.replaceAll(secret, '…');
    }
    return out;
  }

  /// Sets the credentials a plugin install reported as missing, one
  /// `PUT /api/env {key, value, profile}` per declared name. Values are
  /// secrets: undeclared names are dropped and no error carries a value.
  Future<void> setPluginEnv(
    Map<String, String> values, {
    required List<String> declared,
  }) async {
    final pending = <String, String>{
      for (final entry in values.entries)
        if (declared.contains(entry.key) &&
            RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$').hasMatch(entry.key))
          entry.key: entry.value,
    };
    try {
      for (final entry in pending.entries) {
        await _call(CapabilityFeature.envSet, () async {
          final result = await rest.put('env', {
            'key': entry.key,
            'value': entry.value,
            if (!_defaultProfile) 'profile': profile.trim(),
          });
          if (result['ok'] != true) {
            throw const CapabilityFailure(CapabilityFailureKind.rejected);
          }
        });
      }
    } on CapabilityFailure catch (error) {
      throw CapabilityFailure(
        error.kind,
        detail: _redact(error.detail, pending.values),
      );
    } finally {
      pending.clear();
    }
  }

  Future<void> setMcpEnabled(String name, bool enabled) =>
      _call(CapabilityFeature.mcpServers, () async {
        final result = await rest.put(
          _withProfile('mcp/servers/${_seg(name)}/enabled'),
          {'enabled': enabled},
        );
        if (result['ok'] != true) {
          throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
        }
      });

  Future<void> removeMcp(String name) => _call(
    CapabilityFeature.mcpServers,
    () => rest.delete(_withProfile('mcp/servers/${_seg(name)}')),
  );

  Future<DesktopMcpProbeResult> testMcp(String name) =>
      _call(CapabilityFeature.mcpServers, () async {
        final result = await rest.post(
          _withProfile('mcp/servers/${_seg(name)}/test'),
          timeout: const Duration(minutes: 1),
        );
        if (result['ok'] is! bool) {
          throw const CapabilityFailure(CapabilityFailureKind.invalidResponse);
        }
        return DesktopMcpProbeResult.fromJson(result);
      });

  @override
  Future<DesktopMcpServerEntry> addMcpServer(McpServerDraft draft) =>
      _mcpProvision(() async {
        final result = await rest.post(
          _withProfile('mcp/servers'),
          body: _profileBody(draft.toRequestJson()),
          timeout: const Duration(minutes: 1),
        );
        final parsed = DesktopMcpServerEntry.tryParse(result);
        if (parsed == null) {
          throw const DesktopControlFailure(
            DesktopControlFailureKind.invalidResponse,
          );
        }
        return parsed;
      });

  @override
  Future<McpOAuthFlow> startMcpOAuth(String name) => _mcpProvision(
    () async => McpOAuthFlow.fromJson(
      await rest.post(
        _withProfile('mcp/servers/${_seg(name)}/auth'),
        timeout: const Duration(seconds: 45),
      ),
    ),
  );

  @override
  Future<McpOAuthFlow> mcpOAuthFlow(String flowId) => _mcpProvision(
    () async => McpOAuthFlow.fromJson(
      await rest.get('mcp/oauth/flows/${_seg(flowId)}'),
    ),
  );

  /// The shared OAuth surface speaks `DesktopControlFailure`; map to it.
  Future<T> _mcpProvision<T>(Future<T> Function() run) async {
    try {
      return await _call(CapabilityFeature.mcpServers, run);
    } on CapabilityFailure catch (error) {
      throw DesktopControlFailure(switch (error.kind) {
        CapabilityFailureKind.unsupported =>
          DesktopControlFailureKind.unsupported,
        CapabilityFailureKind.forbidden => DesktopControlFailureKind.forbidden,
        CapabilityFailureKind.rejected || CapabilityFailureKind.blockedByScan =>
          DesktopControlFailureKind.rejected,
        CapabilityFailureKind.invalidResponse =>
          DesktopControlFailureKind.invalidResponse,
        CapabilityFailureKind.unavailable || CapabilityFailureKind.uncertain =>
          DesktopControlFailureKind.unavailable,
      });
    }
  }

  // ── Hosted connectors (Nous account) ────────────────────────────────────

  static const Map<String, String> _account = {'type': 'account'};

  Future<Map<String, dynamic>> _rpc(
    String method,
    Map<String, dynamic> p, {
    CapabilityFeature feature = CapabilityFeature.hostedConnectors,
  }) {
    final call = rpc;
    if (call == null) {
      _support[feature] = false;
      throw const CapabilityFailure(CapabilityFailureKind.unsupported);
    }
    final value = profile.trim();
    return call(method, {
      ...p,
      if (value.isNotEmpty && value != 'default') 'profile': value,
    });
  }

  Future<HostedConnectorsSnapshot> hostedConnectors() async {
    try {
      return await _call(CapabilityFeature.hostedConnectors, () async {
        // The catalog and the accounts are asked beside the list, not
        // after it (the owner, 8 dic: two portal trips in series before the
        // page painted), as Desktop's three independent queries
        // (apps/desktop/src/app/capabilities/connectors/data/queries.ts:86,
        // :93, :100). Each failure is its own: the page joins what came.
        final listing = _rpc('connectors.list', {'owner': _account});
        Future<Map<String, dynamic>> optional(String method) =>
            _rpc(method, const {}).then<Map<String, dynamic>>(
              (value) => value,
              onError: (Object _) => <String, dynamic>{},
            );
        final extras = Future.wait([
          optional('connectors.catalog'),
          optional('connectors.accounts'),
        ]);
        final list = await listing;
        if (list['available'] != true) {
          return const HostedConnectorsSnapshot(
            availability: ConnectorAvailability.unavailable,
          );
        }
        final extra = await extras;
        return HostedConnectorsSnapshot.join(
          list: list,
          catalog: extra[0],
          accounts: extra[1],
        );
      });
    } on CapabilityFailure catch (error) {
      if (error.kind == CapabilityFailureKind.unsupported) {
        return const HostedConnectorsSnapshot(
          availability: ConnectorAvailability.unsupported,
        );
      }
      if (error.detail == 'NEEDS_NOUS_AUTH') {
        return const HostedConnectorsSnapshot(
          availability: ConnectorAvailability.signedOut,
        );
      }
      if (error.detail == 'CONNECTORS_UNAVAILABLE' ||
          error.detail == 'UNSUPPORTED_RUNTIME') {
        return const HostedConnectorsSnapshot(
          availability: ConnectorAvailability.unavailable,
        );
      }
      rethrow;
    }
  }

  Future<ConnectOperation> connectAccount(
    String slug, {
    bool reconnect = false,
  }) => _call(
    CapabilityFeature.hostedConnectors,
    () async => ConnectOperation.fromJson(
      await _rpc('connectors.connect', {
        'connectors': [slug.trim()],
        'owner': _account,
        'reconnect': reconnect,
      }),
    ),
  );

  Future<ConnectOperation> operationStatus(String opId) => _call(
    CapabilityFeature.hostedConnectors,
    () async => ConnectOperation.fromJson(
      await _rpc('connectors.operation.status', {
        'op_id': opId,
        'owner': _account,
      }),
    ),
  );

  /// The browser leg came back: ask the server to read the accounts now.
  Future<void> wakeOperation(String opId) => _call(
    CapabilityFeature.hostedConnectors,
    () => _rpc('connectors.operation.wake', {'op_id': opId, 'owner': _account}),
  );

  /// "Stop waiting": settle the operation as `continue` (Desktop `giveUp`).
  Future<void> abandonOperation(String opId) => _call(
    CapabilityFeature.hostedConnectors,
    () => _rpc('connection.respond', {
      'op_id': opId,
      'owner': _account,
      'result': {'settled_by': 'continue'},
    }),
  );

  Future<void> disconnectAccount(String connectionId) => _call(
    CapabilityFeature.hostedConnectors,
    () => _rpc('connectors.accounts.remove', {'connection_id': connectionId}),
  );

  // ── Connector policy (member rules, org locks) ──────────────────────────

  Future<ConnectorPolicy> connectorPolicy() =>
      _call(CapabilityFeature.connectorPolicy, () async {
        final result = await _rpc(
          'connectors.policy.get',
          const {},
          feature: CapabilityFeature.connectorPolicy,
        );
        return ConnectorPolicy.fromJson(result);
      });

  Future<List<ConnectorTool>> connectorTools(String slug) =>
      _call(CapabilityFeature.connectorTools, () async {
        final result = await _rpc('connectors.tools', {
          'slug': slug.trim(),
        }, feature: CapabilityFeature.connectorTools);
        final tools = result['tools'];
        if (tools is! List) throw const FormatException('list expected');
        return [
          for (final row in tools.whereType<Map>())
            ConnectorTool.fromJson(Map<String, dynamic>.from(row)),
        ].where((tool) => tool.slug.isNotEmpty).toList(growable: false);
      });

  /// Saves the member's full `disabled_tools` list for [slug]. Returns the
  /// member layer's new revision. A stale [expectedRevision] fails with
  /// detail `POLICY_CONFLICT`.
  Future<String> setConnectorTools(
    String slug,
    List<String> disabledTools, {
    required String expectedRevision,
  }) => _policySet({
    'type': 'tools',
    'connector': slug.trim(),
    'disabled_tools': disabledTools,
  }, expectedRevision);

  Future<String> setConnectorEnabled(
    String slug,
    bool enabled, {
    required String expectedRevision,
  }) => _policySet({
    'type': 'connector',
    'connector': slug.trim(),
    'enabled': enabled,
  }, expectedRevision);

  Future<String> _policySet(
    Map<String, dynamic> change,
    String expectedRevision,
  ) => _call(CapabilityFeature.connectorPolicy, () async {
    final result = await _rpc('connectors.policy.set', {
      'change': change,
      'expected_revision': expectedRevision,
    }, feature: CapabilityFeature.connectorPolicy);
    final revision = result['revision'];
    if (revision is! String || revision.isEmpty) {
      throw const FormatException('revision expected');
    }
    return revision;
  });
}
