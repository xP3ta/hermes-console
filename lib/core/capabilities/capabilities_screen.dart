// Extensions: ONE screen for skills, plugins and MCP servers, read from the
// profile's own server. Three tabs, each self-sufficient: search, «N
// installed · M active», the status filter, flat rows with the switch at the
// end, and a «+» menu with the tab's own actions.
// «Conectores» is a page of its own ([CapabilitiesHub.connectors]), as the
// official app keeps MCP and Connections apart (owner, 28 nov: «conectores
// debe ir separado como hace la app oficial»; its section list,
// `defpackage/op9.java`: … Skills, Memory, Toolsets, Plugins, MCP,
// ConnectedAccounts("Connections") …). It is Hermes Desktop's Connectors
// look: the Nous managed apps and the server's own `gh`/`glab` as cards in
// groups with a filter and a search (see `connectors_model.dart`), then the
// agents' sign-ins and messaging. No MCP server is a card there.
// The hubs (Skill Hub, Plugin Hub, MCP catalog) open as a stacked page whose
// back button returns to the same tab. The ⋯ menu of the header carries what
// is about the whole server: Tools and Webhooks / server status.
import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/ssh_gateway_unavailable_page.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/console_agents_directory.dart';
import '../console_agents/work_webhook_editor.dart';
import '../design/hermes_design.dart';
import '../models/connection.dart';
import '../services/command_risk.dart';
import '../services/connection_manager.dart' show DashboardClient;
import '../services/screen_snapshots.dart';
import '../services/shared_gateway_pool.dart';
import '../theme/app_theme.dart';
import '../widgets/action_approval.dart';
import '../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;
import '../widgets/hermes_premium_ui.dart'
    as premium
    show HermesListRow, HermesListSection;
import '../widgets/form_page.dart' show pushHermesFormPage;
import '../widgets/hermes_row_switch.dart';
import '../widgets/mcp_provisioning_surface.dart'
    show McpServerDraftSurface, showMcpOAuthFlowSurface;
import '../screens/admin_integrations_screen.dart'
    show AdminIntegrationsScreen, AdminIntegrationsSection;
import '../screens/extensions_tools_screen.dart' show ExtensionsToolsScreen;
import '../models/admin_integrations.dart'
    show McpAuthMode, McpOAuthFlow, McpServerDraft;
import '../services/desktop_control_gateway.dart'
    show DesktopControlFailure, DesktopControlFailureKind;
import '../console_agents/console_agents_hub.dart';
import '../console_agents/ui/work/work_chrome.dart' show WorkChip, WorkChips;
import '../console_agents/ui/work/work_connections_screen.dart'
    show openWorkWebPage;
import '../models/agent_profile.dart';
import '../screens/nous_account_screen.dart';
import '../services/bot_roster_store.dart';
import '../widgets/profile_scope.dart'
    show activeProfileDisplayLabel, profileDisplayLabel;
import 'capabilities_adapters.dart';
import 'capabilities_kept.dart';
import 'capabilities_repository.dart';
import 'connector_forge_screen.dart';
import 'connector_forges.dart';
import 'connectors_model.dart';
import 'connectors_status_list.dart';
import 'hosted_connect_flow.dart';
import 'capability_detail_screen.dart';
import 'capability_models.dart';
import 'capability_ui.dart';
import 'connector_detail_screen.dart';
import 'mcp_runtime_status.dart';
import 'capability_plain_rows.dart';
import 'las_chat.dart' show LasChatLauncher;
import 'las_learn_screen.dart';
import 'las_request.dart';
import 'plugin_source_install.dart';
import 'skill_create_screen.dart';
import 'spp_copy.dart';
import 'spp_safety.dart';
import '../widgets/console_loader.dart';
import '../feedback/feedback_policy.dart';

/// The three tabs of the Extensions screen.
enum ExtensionsTab { skills, plugins, mcp }

/// Where the screens that used to be separate now live. Kept so that every
/// older caller still lands in the right place:
///
/// * `installed` opens the tab of [CapabilitiesScreen.initialKind] (Skills
///   when none),
/// * `connectors` opens the MCP tab (the accounts are listed under the
///   servers),
/// * `catalog` opens the hub page of that kind (a stacked page over a tab).
enum CapabilitiesSegment { catalog, installed, connectors }

extension on CapabilityKind {
  ExtensionsTab get tab => switch (this) {
    CapabilityKind.skill => ExtensionsTab.skills,
    CapabilityKind.plugin => ExtensionsTab.plugins,
    CapabilityKind.mcp => ExtensionsTab.mcp,
  };
}

extension on ExtensionsTab {
  CapabilityKind get kind => switch (this) {
    ExtensionsTab.skills => CapabilityKind.skill,
    ExtensionsTab.plugins => CapabilityKind.plugin,
    ExtensionsTab.mcp => CapabilityKind.mcp,
  };
}

/// Everything the hub shows, loaded in one pass. Sources that the server
/// does not publish are simply absent; sources that failed are counted so
/// the page can say so honestly.
final class CapabilitiesSnapshot {
  final List<CapabilityItem> catalog;
  final List<CapabilityItem> installed;
  final List<CapabilityItem> mcpServers;

  /// Live MCP state by server name; empty when the server lacks it.
  final Map<String, McpRuntimeRow> mcpRuntime;
  final HostedConnectorsSnapshot? connectors;

  /// `connectors.policy.get` answered: hosted rows may open their detail.
  final bool connectorPolicyReadable;
  final bool connectorsFailed;
  final bool partial;
  final bool skillsUpdatable;

  /// `false` for the early skills-only snapshot: plugins, MCP and connectors
  /// are still loading, so their absence is not an empty answer.
  final bool complete;

  /// The kinds whose own list has answered (or failed) in an incomplete
  /// snapshot: their tab shows rows, or its failure, instead of a spinner.
  /// A complete snapshot has answered every list.
  final Set<CapabilityKind> listed;

  /// The failure of a tab's own list (installed skills, the plugins hub, the
  /// MCP servers), so an empty tab says why and offers a retry instead of
  /// claiming that nothing is installed.
  final Map<CapabilityKind, Object> listFailures;

  /// `plugins.manage` has not answered yet in this incomplete snapshot: a
  /// plugin without its key is still being checked, not unswitchable.
  final bool pluginStatePending;

  /// The plugin catalog (titles, the Plugin Hub) answered in this read.
  /// False by default: a snapshot built anywhere else asks nothing of the
  /// catalog in [covers].
  final bool pluginCatalogRead;

  /// Everything [shown] has, this has too: the lists of the three tabs, the
  /// plugins' state (keys), the catalog titles and MCP's live state and tool
  /// counts. A newer read that does not cover what is on screen waits, so
  /// nothing on screen goes back to loading.
  bool covers(CapabilitiesSnapshot shown) =>
      const [
        CapabilityKind.skill,
        CapabilityKind.plugin,
        CapabilityKind.mcp,
      ].every((kind) => !shown.hasListed(kind) || hasListed(kind)) &&
      (shown.pluginStatePending || !pluginStatePending) &&
      (!shown.pluginCatalogRead || pluginCatalogRead) &&
      (shown.mcpRuntime.isEmpty || mcpRuntime.isNotEmpty);

  const CapabilitiesSnapshot({
    this.catalog = const [],
    this.installed = const [],
    this.mcpServers = const [],
    this.mcpRuntime = const {},
    this.connectors,
    this.connectorPolicyReadable = false,
    this.connectorsFailed = false,
    this.partial = false,
    this.skillsUpdatable = false,
    this.complete = true,
    this.listed = const {},
    this.listFailures = const {},
    this.pluginStatePending = false,
    this.pluginCatalogRead = false,
  });

  /// Whether [kind]'s own list has answered.
  bool hasListed(CapabilityKind kind) => complete || listed.contains(kind);

  /// The same snapshot with the enabled flag of every installed [kind] item
  /// named [installedName] set to [enabled]: a confirmed switch is patched in
  /// place, without reading everything again. With [key] only the item with
  /// that canonical key changes (two plugins may share a name).
  CapabilitiesSnapshot withEnabled(
    CapabilityKind kind,
    String installedName,
    bool enabled, {
    String key = '',
  }) {
    bool same(CapabilityItem item) => key.isNotEmpty
        ? item.installedKey == key
        : item.installedName == installedName;
    List<CapabilityItem> patch(List<CapabilityItem> items) => [
      for (final item in items)
        item.kind == kind && item.installed && same(item)
            ? item.copyWith(enabled: enabled)
            : item,
    ];
    return CapabilitiesSnapshot(
      catalog: patch(catalog),
      installed: patch(installed),
      mcpServers: patch(mcpServers),
      mcpRuntime: mcpRuntime,
      connectors: connectors,
      connectorPolicyReadable: connectorPolicyReadable,
      connectorsFailed: connectorsFailed,
      partial: partial,
      skillsUpdatable: skillsUpdatable,
      complete: complete,
      listed: listed,
      listFailures: listFailures,
      pluginStatePending: pluginStatePending,
      pluginCatalogRead: pluginCatalogRead,
    );
  }

  /// How long one optional gateway read (`plugins.manage` list, the MCP live
  /// state, the tool groups, the Nous apps, their policy) may hold the page.
  /// Past it the read counts as failed and the lists stay as REST gave them.
  static Duration enrichmentWait = const Duration(seconds: 15);

  /// Where each read of [load] reports when it arrived, counted from the
  /// start of its load: `[extensiones] #<load> <read> t=<ms>ms ok|fallo`.
  /// The reads not asked at the start (the deferred catalog and the gateway
  /// reads) also say when they were asked (`#<load> <read> pedida t=<ms>ms`),
  /// so the wait of every endpoint (network included) is the difference; the
  /// load ends with `#<load> completa t=<ms>ms` or `#<load> fallida t=<ms>ms`.
  /// The load number tells a tab that closes (its reads fail) from the one
  /// that opens. On the phone it lands in logcat. Only read names and times:
  /// nothing the server sent.
  static void Function(String line) readTimingLog = _printTiming;

  static void _printTiming(String line) => debugPrint(line);

  static int _timedLoads = 0;

  static Future<T> _bounded<T>(Future<T> Function() read) =>
      Future.sync(read).timeout(enrichmentWait);

  /// Loads every source, each read started at once. [onLists] receives an
  /// incomplete snapshot every time one more source answers, so each tab
  /// paints as soon as its own lists are in and never waits for the others
  /// (the owner, 7 dic: «Extensiones tarda mucho»; Plugins waited for the skills
  /// and for the 2917-entry plugin catalog, MCP for the plugins, and the
  /// plugin switches for the MCP live state):
  /// - Skills: the installed list and the official catalog, each on its
  ///   own (Desktop queries installed skills independently).
  /// - Plugins: the dashboard's installed list, then the key and per-profile
  ///   state from `plugins.manage`; the catalog only adds what the Plugin
  ///   Hub page shows (titles, pins, tools), never a tab row's name.
  /// - MCP: the configured servers, then their live state and tool counts.
  /// The gateway reads run side by side, each bounded by [enrichmentWait].
  /// [onSkills] is the older name of the same callback.
  ///
  /// With [deferPluginCatalog] the plugin catalog is asked only once the
  /// other lists have answered: measured on the owner's server (7 dic) it is
  /// 11 MB of uncompressed JSON and ~0.8 s of the dashboard's one Python
  /// process, and asked with the rest it held the plugin list back until it
  /// was done (hub ready at 1.8-2.1 s warm / 8.3 s cold with it, 0.8-1.1 s /
  /// 7.1 s without). Only titles and the Plugin Hub page need it.
  static Future<CapabilitiesSnapshot> load(
    CapabilitiesRepository repo, {
    void Function(CapabilitiesSnapshot skillsOnly)? onSkills,
    void Function(CapabilitiesSnapshot lists)? onLists,
    bool deferPluginCatalog = false,
  }) async {
    final failures = <Object>[];
    final listFailures = <CapabilityKind, Object>{};
    var attempted = 0;
    final watch = Stopwatch()..start();
    final timed = ++_timedLoads;
    void timing(String what) => readTimingLog(
      '[extensiones] #$timed $what t=${watch.elapsedMilliseconds}ms',
    );
    void arrived(String read, {bool ok = true}) => readTimingLog(
      '[extensiones] #$timed $read t=${watch.elapsedMilliseconds}ms '
      '${ok ? 'ok' : 'fallo'}',
    );
    // The first list that answers says the server is there: only then are
    // the gateway reads asked, and only then is anything painted (a server
    // that fails everything shows its error, not empty tabs).
    final reachable = Completer<void>();
    Future<List<CapabilityItem>> guard(
      String read,
      Future<List<CapabilityItem>> Function() run, {
      CapabilityKind? listOf,
    }) async {
      attempted++;
      try {
        final value = await run();
        arrived(read);
        if (!reachable.isCompleted) reachable.complete();
        return value;
      } catch (error) {
        arrived(read, ok: false);
        failures.add(error);
        // A server without the route says so with an honest note elsewhere;
        // any other failure is the tab's to show.
        if (listOf != null &&
            capabilityFailureKindOf(error) !=
                CapabilityFailureKind.unsupported) {
          listFailures[listOf] = error;
        }
        return const [];
      }
    }

    List<Object> realFailures() => failures
        .where(
          (e) =>
              capabilityFailureKindOf(e) != CapabilityFailureKind.unsupported,
        )
        .toList();

    // What has answered so far; null = still pending.
    List<CapabilityItem>? installedSkillsAnswer;
    List<CapabilityItem>? officialSkillsAnswer;
    var installedSkillsOk = false;
    List<CapabilityItem>? pluginCatalogAnswer;
    var pluginCatalogOk = false;
    List<CapabilityItem>? pluginsAnswer;
    var pluginsOk = false;
    List<CapabilityItem>? mcpCatalogAnswer;
    List<CapabilityItem>? mcpServersAnswer;
    List<InstalledPluginRow>? pluginRows;
    var pluginRowsDone = false;
    var mcpRuntime = const <String, McpRuntimeRow>{};
    var finished = false;

    // Until the installed list has answered successfully, catalog rows carry
    // an unknown installed state, never "not installed", so no action relies
    // on it.
    List<CapabilityItem> skills() {
      final official = officialSkillsAnswer;
      final installed = installedSkillsOk ? installedSkillsAnswer : null;
      if (official == null) return installed ?? const [];
      if (installed == null) {
        return [
          for (final entry in official)
            entry.copyWith(
              installed: false,
              stateUnknown: true,
              enabled: false,
              updateAvailable: false,
            ),
        ];
      }
      return mergeSkills(installed: installed, official: official);
    }

    CapabilitiesSnapshot build({required bool complete}) {
      final skillItems = skills();
      // On a named profile the REST flags describe the launch profile, so a
      // missing list means the installed state is unknown, not "as REST
      // says" (and nothing is switchable until `plugins.manage` answers).
      final pluginStateUnknown = pluginRows == null && !repo.usesDefaultProfile;
      List<CapabilityItem> mergePlugins(List<CapabilityItem> catalog) =>
          _mergePlugins(
            catalog: catalog,
            installed: pluginsAnswer!,
            rows: pluginRows,
            stateUnknown: pluginStateUnknown,
            hidden: repo.hiddenPlugins,
            // Without the dashboard's list the hidden plugins are unknown:
            // the gateway's rows only complete what it lists.
            rowsListAll: pluginsOk,
          );
      final catalogPlugins = pluginCatalogAnswer ?? const <CapabilityItem>[];
      final plugins = pluginsAnswer == null
          ? const <CapabilityItem>[]
          : mergePlugins(catalogPlugins);
      // One order whatever has answered: the rows never jump when the
      // catalog or `plugins.manage` (keys) arrives later.
      final installedPlugins =
          _asInstalled(
            plugins,
            catalogPlugins.isEmpty || pluginsAnswer == null
                ? plugins
                : mergePlugins(const []),
            // Only `plugins.manage` rows can stand without the dashboard's.
            ownListsAll: pluginsOk || pluginRows == null,
          ).where((item) => item.installed).toList()..sort((a, b) {
            final byName = a.installedName.toLowerCase().compareTo(
              b.installedName.toLowerCase(),
            );
            return byName != 0
                ? byName
                : a.installedKey.compareTo(b.installedKey);
          });
      final real = realFailures();
      return CapabilitiesSnapshot(
        catalog: [
          ...skillItems.where((item) => item.installId.isNotEmpty),
          ...plugins.where((item) => item.installId.isNotEmpty),
          ...?mcpCatalogAnswer,
        ],
        installed: [
          ...skillItems.where((item) => item.installed),
          ...installedPlugins,
        ],
        mcpServers: mcpServersAnswer ?? const [],
        mcpRuntime: mcpRuntime,
        // While the gateway is still asked, «unknown» is not yet a failure.
        partial: real.isNotEmpty || (complete && pluginStateUnknown),
        skillsUpdatable:
            installedSkillsOk &&
            repo.supports(CapabilityFeature.skillsUpdate) != false &&
            skillItems.any((s) => s.installed && s.provenance == 'hub'),
        complete: complete,
        pluginStatePending: !complete && !pluginRowsDone,
        pluginCatalogRead: pluginCatalogOk,
        listed: complete
            ? const {
                CapabilityKind.skill,
                CapabilityKind.plugin,
                CapabilityKind.mcp,
              }
            : {
                if (installedSkillsAnswer != null) CapabilityKind.skill,
                if (pluginsAnswer != null) CapabilityKind.plugin,
                if (mcpServersAnswer != null) CapabilityKind.mcp,
              },
        listFailures: Map.unmodifiable(listFailures),
      );
    }

    final paint = onLists ?? onSkills;
    void emit() {
      if (finished || paint == null || !reachable.isCompleted) return;
      final snapshot = build(complete: false);
      // Nothing to show yet: the page keeps its own loader.
      if (snapshot.catalog.isEmpty &&
          snapshot.installed.isEmpty &&
          snapshot.mcpServers.isEmpty &&
          snapshot.listed.isEmpty &&
          snapshot.listFailures.isEmpty) {
        return;
      }
      paint(snapshot);
    }

    Future<List<CapabilityItem>> answer(
      Future<List<CapabilityItem>> read,
      void Function(List<CapabilityItem>) keep,
    ) => read.then((value) {
      keep(value);
      emit();
      return value;
    });

    Future<List<CapabilityItem>> readPluginCatalog() => answer(
      guard('dashboard/plugins/catalog', () async {
        final value = await repo.pluginCatalog();
        pluginCatalogOk = true;
        return value;
      }),
      (v) => pluginCatalogAnswer = v,
    );
    final restReads = <Future<List<CapabilityItem>>>[
      answer(
        guard('skills', () async {
          final value = await repo.installedSkills();
          installedSkillsOk = true;
          return value;
        }, listOf: CapabilityKind.skill),
        (value) => installedSkillsAnswer = value,
      ),
      answer(
        guard('skills/hub/official', repo.officialSkills),
        (v) => officialSkillsAnswer = v,
      ),
      if (!deferPluginCatalog) readPluginCatalog(),
      answer(
        guard('dashboard/plugins/hub', () async {
          final value = await repo.installedPlugins();
          pluginsOk = true;
          return value;
        }, listOf: CapabilityKind.plugin),
        (value) => pluginsAnswer = value,
      ),
      answer(
        guard('mcp/catalog', repo.mcpCatalog),
        (v) => mcpCatalogAnswer = v,
      ),
    ];
    final mcpServersRead = answer(
      guard('mcp/servers', repo.mcpServers, listOf: CapabilityKind.mcp),
      (value) => mcpServersAnswer = value,
    );
    restReads.add(mcpServersRead);
    if (deferPluginCatalog) {
      final others = List.of(restReads);
      restReads.add(
        Future.wait(others).then((_) {
          // Nothing answered: the server is down or hung, and its error
          // shows now, not after another (11 MB) read times out.
          if (!reachable.isCompleted) return const <CapabilityItem>[];
          timing('dashboard/plugins/catalog pedida');
          return readPluginCatalog();
        }),
      );
    }

    // Per-profile installed state and the canonical keys (Desktop rule); a
    // server without `plugins.manage` keeps the REST flags. Asked as soon as
    // the server answers, beside the REST lists still pending.
    final pluginRowsRead = reachable.future.then((_) async {
      timing('plugins.manage pedida');
      try {
        pluginRows = await _bounded(repo.installedPluginsRpc);
      } catch (_) {
        arrived('plugins.manage', ok: false);
        pluginRows = null;
      }
      if (pluginRows != null) arrived('plugins.manage');
      pluginRowsDone = true;
      emit();
    });

    // Optional MCP enrichment, asked once per load as soon as the servers
    // are known: any failure keeps the static rows and is not counted as a
    // failed source. Its live state and tool counts come from
    // `mcp.servers.status`, as in Hermes Desktop: `tools.list` is not asked
    // (Desktop never does; the server refuses `profile` in it with 4000 and,
    // without a session, counts the launch profile's tools).
    final mcpRead = mcpServersRead.then((servers) async {
      if (servers.isEmpty) return;
      timing('mcp.servers.status pedida');
      final Map<String, McpRuntimeRow> runtime;
      try {
        runtime = await _bounded(repo.mcpRuntimeStatus);
      } catch (_) {
        arrived('mcp.servers.status', ok: false);
        return;
      }
      arrived('mcp.servers.status');
      mcpRuntime = runtime;
      emit();
    });

    await Future.wait(restReads);
    if (failures.length == attempted) {
      finished = true;
      timing('fallida');
      // Nothing loaded: surface the most telling reason.
      final real = realFailures();
      throw real.isNotEmpty ? real.first : failures.first;
    }
    await Future.wait([pluginRowsRead, mcpRead]);
    finished = true;
    timing('completa');
    return build(complete: true);
  }

  /// «Conectores» reads only what it shows: the Nous apps (`connectors.*`)
  /// and whether their policy is readable, each bounded by
  /// [enrichmentWait]. The plugin and MCP lists are Extensions' (the
  /// official app keeps MCP and Connections apart).
  static Future<CapabilitiesSnapshot> loadConnectors(
    CapabilitiesRepository repo,
  ) async {
    HostedConnectorsSnapshot? connectors;
    var connectorsFailed = false;
    var connectorPolicyReadable = false;
    try {
      final read = await _bounded(repo.hostedConnectors);
      connectors = read;
      if (read.availability == ConnectorAvailability.available &&
          read.connectors.isNotEmpty) {
        try {
          await _bounded(repo.connectorPolicy);
          connectorPolicyReadable = true;
        } catch (_) {}
      }
    } catch (_) {
      connectorsFailed = true;
    }
    return CapabilitiesSnapshot(
      connectors: connectors,
      connectorPolicyReadable: connectorPolicyReadable,
      connectorsFailed: connectorsFailed,
    );
  }

  /// The installed plugins of the tabs: the rows of [own] (the same lists
  /// without the catalog), the ones on screen before the deferred catalog
  /// arrives, so the catalog never adds, drops or renames a row. A row the
  /// catalog completed in [merged] takes what else it knows (where it comes
  /// from, its pin, its tools) and keeps its own name, text, version, origin
  /// and id. The installed lists carry no catalog title, so taking it renamed
  /// the row under the user's eyes (the owner, 7 dic: «blender» became «Blender»,
  /// and a plugin installed under another name took the catalog entry's).
  /// Without `plugins.manage` an entry the catalog calls installed but the
  /// installed lists do not have stays out; two entries that match one
  /// plugin give one row. The titles stay on the Plugin Hub page.
  ///
  /// When the dashboard's list failed but `plugins.manage` answered
  /// ([ownListsAll] false), [own] holds none of the gateway's rows that the
  /// catalog vouches for (not unknown); those come from [merged] once the
  /// catalog is in. Without either list the catalog's word adds nothing. Nothing of
  /// them was on screen before, so nothing is renamed; they still go by
  /// their installed name, like every row of the tab.
  static List<CapabilityItem> _asInstalled(
    List<CapabilityItem> merged,
    List<CapabilityItem> own, {
    bool ownListsAll = true,
  }) {
    if (identical(merged, own)) return merged;
    String identity(CapabilityItem item) =>
        '${item.installedName}|${item.installedKey}';
    final completed = <String, CapabilityItem>{};
    for (final item in merged) {
      if (item.installed && item.installId.isNotEmpty) {
        completed.putIfAbsent(identity(item), () => item);
      }
    }
    final taken = <String>{};
    return [
      for (final mine in own)
        switch (completed[identity(mine)]) {
          final entry? when mine.installed && taken.add(identity(mine)) =>
            entry.copyWith(
              id: mine.id,
              name: mine.name,
              description: mine.description,
              version: mine.version,
              origin: mine.origin,
            ),
          _ => mine,
        },
      if (!ownListsAll)
        for (final entry in completed.entries)
          if (!taken.contains(entry.key))
            entry.value.copyWith(name: entry.value.installedName),
    ];
  }

  static List<CapabilityItem> _mergePlugins({
    required List<CapabilityItem> catalog,
    required List<CapabilityItem> installed,
    List<InstalledPluginRow>? rows,
    bool stateUnknown = false,
    Set<String> hidden = const {},
    bool rowsListAll = true,
  }) {
    final byName = <String, CapabilityItem>{};
    for (final p in installed) {
      byName.putIfAbsent(p.installedName, () => p);
    }
    final usedNames = <String>{};
    final usedRows = Set<InstalledPluginRow>.identity();
    final out = <CapabilityItem>[];
    for (final entry in catalog) {
      if (stateUnknown) {
        out.add(
          entry.copyWith(
            installed: false,
            stateUnknown: true,
            enabled: false,
            updateAvailable: false,
          ),
        );
        continue;
      }
      if (rows != null) {
        final row = rows.match(
          catalogName: entry.installId,
          name: entry.installedName,
        );
        if (row == null) {
          out.add(
            entry.copyWith(
              installed: false,
              enabled: false,
              updateAvailable: false,
            ),
          );
          continue;
        }
        final local = byName[row.name];
        usedRows.add(row);
        usedNames.add(row.name);
        out.add(
          entry.copyWith(
            installed: true,
            enabled: row.enabled,
            updateAvailable: row.updateAvailable,
            installedName: row.name,
            installedKey: row.key,
            canRemove: local?.canRemove ?? true,
            origin: row.source.isNotEmpty ? row.source : local?.origin,
            version: row.version.isNotEmpty
                ? row.version
                : (local?.version.isNotEmpty ?? false)
                ? local!.version
                : null,
          ),
        );
        continue;
      }
      final local = byName[entry.installedName];
      if (local != null) {
        usedNames.add(local.installedName);
        out.add(
          entry.copyWith(
            installed: true,
            enabled: local.enabled,
            canRemove: local.canRemove,
            installedKey: local.installedKey,
            origin: local.origin,
            version: local.version.isNotEmpty ? local.version : null,
          ),
        );
      } else {
        out.add(entry);
      }
    }
    final List<CapabilityItem> rest;
    if (rows != null && !stateUnknown && rowsListAll) {
      // Every installed plugin outside the catalog comes from its
      // `plugins.manage` row, the only one with the canonical key: bundled
      // backends and providers (self-hosted, fal, openai…) switch with it
      // like any other plugin (`plugins.manage` toggle takes their key).
      final perName = <String, int>{};
      for (final row in rows) {
        perName[row.name] = (perName[row.name] ?? 0) + 1;
      }
      rest = [
        for (final row in rows)
          if (!usedRows.contains(row) && !hidden.contains(row.name))
            CapabilityItem.fromPluginRow(
              row,
              // The dashboard's rows have no key: a shared name cannot say
              // which of them is this plugin, so none lends its fields.
              local: (perName[row.name] ?? 0) > 1 ? null : byName[row.name],
              sharedName: (perName[row.name] ?? 0) > 1,
            ),
      ];
    } else {
      // Without the gateway's list the dashboard's rows stand as they are.
      rest = [
        for (final p in installed)
          if (!usedNames.contains(p.installedName)) p,
      ];
    }
    // Two plugins of one name and no key are still two rows: one id each.
    final ids = {for (final item in out) item.id};
    for (final item in rest) {
      var id = item.id;
      for (var n = 2; !ids.add(id); n++) {
        id = '${item.id}#$n';
      }
      out.add(id == item.id ? item : item.copyWith(id: id));
    }
    return out;
  }
}

/// Route entry point: builds the transports for [connection] and owns them.
/// With [connectors] it is the «Conectores» page instead of Extensions.
class CapabilitiesHub extends StatefulWidget {
  final SavedConnection connection;
  final String profile;

  /// The tab shown first. Null falls back to the legacy [initialSegment] /
  /// [initialKind] pair (see [CapabilitiesSegment]).
  final ExtensionsTab? initialTab;

  /// Legacy way to say where to land; see [CapabilitiesSegment].
  final CapabilitiesSegment initialSegment;

  /// A type the legacy pair is about (the Plugin Hub is `catalog` + `plugin`).
  final CapabilityKind? initialKind;

  /// Opens the chat that learns a skill; null leaves the entry out.
  final LasChatLauncher? learnLauncher;

  /// The live conversation, when the screen was opened from one: its tool
  /// groups are then the conversation's, not the instance's.
  final String runtimeSessionId;

  /// The agents plugin's hub (Hilos); null uses the app's.
  final ConsoleAgentsHub? workHub;

  /// «Conectores»: its own page, apart from Skills · Plugins · MCP, as the
  /// official app keeps Connections apart from MCP (owner, 28 nov).
  final bool connectors;

  const CapabilitiesHub({
    super.key,
    required this.connection,
    this.profile = '',
    this.initialTab,
    this.initialSegment = CapabilitiesSegment.installed,
    this.initialKind,
    this.learnLauncher,
    this.runtimeSessionId = '',
    this.workHub,
    this.connectors = false,
  });

  @override
  State<CapabilitiesHub> createState() => _CapabilitiesHubScope();
}

/// Desktop `useCapabilityScope`: which profile the page reads and writes.
/// It starts at the caller's profile; a pick in the selector is this page's
/// own (never the app-wide active profile) and is dropped when the caller
/// changes profile.
class _CapabilitiesHubScope extends State<CapabilitiesHub> {
  String? _override;
  ExtensionsTab? _tab;

  @override
  void didUpdateWidget(CapabilitiesHub old) {
    super.didUpdateWidget(old);
    if (old.profile != widget.profile) _override = null;
  }

  String get _profile => _override ?? widget.profile;

  // Transports, repository and loaded state belong to one (connection,
  // access, profile) owner: when any of them changes the hub is rebuilt from
  // scratch instead of showing or mutating the previous owner's data.
  @override
  Widget build(BuildContext context) {
    final connection = widget.connection;
    if (connection.sshGateway) {
      return SshGatewayUnavailablePage(
        title: widget.connectors
            ? Strings.of(context).connTitle
            : Strings.of(context).extensionsCenterTitle,
      );
    }
    final profile = _profile;
    return _CapabilitiesHubBody(
      key: ValueKey((
        connection.id,
        connection.readOnly,
        profile.trim().isEmpty ? 'default' : profile.trim(),
      )),
      connection: connection,
      profile: profile,
      initialTab: _tab ?? widget.initialTab,
      initialSegment: widget.initialSegment,
      initialKind: widget.initialKind,
      learnLauncher: widget.learnLauncher,
      runtimeSessionId: widget.runtimeSessionId,
      workHub: widget.workHub,
      connectors: widget.connectors,
      onTabChanged: (tab) => _tab = tab,
      // Desktop's profile picker is part of its Connectors page.
      scopeSelector: widget.connectors
          ? CapabilityScopeSelector(
              connectionId: connection.id,
              profile: profile,
              onChanged: (next) => setState(() => _override = next),
            )
          : null,
    );
  }
}

/// Desktop `CapabilityScopeSelector`: «Configurando:» and the profile, when
/// the server has more than one.
class CapabilityScopeSelector extends StatelessWidget {
  const CapabilityScopeSelector({
    required this.connectionId,
    required this.profile,
    required this.onChanged,
    this.roster,
    super.key = const ValueKey('conn-scope'),
  });

  final String connectionId;
  final String profile;
  final ValueChanged<String> onChanged;
  final BotRosterRegistry? roster;

  static String _owner(AgentProfile p) => p.isDefault ? 'default' : p.name;

  @override
  Widget build(BuildContext context) {
    final store = (roster ?? BotRosterRegistry.shared).store(connectionId);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final profiles = store.profiles;
        if (profiles.length <= 1) return const SizedBox.shrink();
        final s = Strings.of(context);
        final colors = Theme.of(context).hermes;
        final current = profile.trim().isEmpty ? 'default' : profile.trim();
        final key = GlobalKey();
        return Row(
          children: [
            Text(
              s.connConfiguringProfile,
              style: HermesType.support.copyWith(color: colors.textTertiary),
            ),
            const SizedBox(width: HermesSpace.x1),
            Flexible(
              child: TextButton(
                key: key,
                style: TextButton.styleFrom(
                  minimumSize: const Size(HermesSpace.tap, HermesSpace.tap),
                ),
                onPressed: () async {
                  final chosen = await showHermesOptions<String>(
                    context: context,
                    anchorKey: key,
                    title: s.connConfiguringProfile,
                    selected: current,
                    options: [
                      for (final p in profiles)
                        HermesOption(
                          key: ValueKey('conn-scope-${_owner(p)}'),
                          value: _owner(p),
                          label: profileDisplayLabel(s, p),
                        ),
                    ],
                  );
                  if (chosen != null && chosen != current) onChanged(chosen);
                },
                child: Text(
                  '${activeProfileDisplayLabel(s, profile, profiles)} ▾',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _CapabilitiesHubBody extends StatefulWidget {
  final SavedConnection connection;
  final String profile;
  final ExtensionsTab? initialTab;
  final CapabilitiesSegment initialSegment;
  final CapabilityKind? initialKind;
  final LasChatLauncher? learnLauncher;
  final String runtimeSessionId;
  final ConsoleAgentsHub? workHub;
  final ValueChanged<ExtensionsTab>? onTabChanged;
  final Widget? scopeSelector;
  final bool connectors;

  const _CapabilitiesHubBody({
    super.key,
    required this.connection,
    required this.profile,
    required this.initialSegment,
    required this.runtimeSessionId,
    this.initialTab,
    this.initialKind,
    this.learnLauncher,
    this.workHub,
    this.onTabChanged,
    this.scopeSelector,
    this.connectors = false,
  });

  @override
  State<_CapabilitiesHubBody> createState() => _CapabilitiesHubState();
}

class _CapabilitiesHubState extends State<_CapabilitiesHubBody> {
  late final DashboardClient _dashboard = DashboardClient.lazy(
    widget.connection,
  );
  // The connection's shared gateway (Desktop keeps one gateway per backend):
  // reopening the hub reuses a warm socket instead of paying a new WebSocket
  // handshake per visit. The pool keys by connection, endpoint, credential
  // and read-only state, so a changed connection never inherits this socket.
  late final SharedGatewayLease _gatewayLease = SharedGatewayPool.instance
      .acquire(widget.connection);
  late final CapabilitiesRepository _repository = CapabilitiesRepository(
    rest: DashboardCapabilitiesRest(
      _dashboard,
      readOnly: widget.connection.readOnly,
    ),
    rpc: gatewayCapabilitiesRpc(_gatewayLease.client),
    profile: widget.profile,
  );

  @override
  void dispose() {
    _gatewayLease.release();
    _dashboard.close();
    super.dispose();
  }

  // The ⋯ menu and the install-from-source flow talk to the server itself,
  // through the same shared gateway (never closed by the pages that use it).
  @override
  Widget build(BuildContext context) => CapabilitiesScreen(
    repository: _repository,
    snapshotCache: CapabilitiesSnapshotCache.shared,
    // «Conectores» reads less than Extensions: its own entry, so neither
    // page ever paints the other's read as its own.
    snapshotKey: widget.connectors
        ? CapabilitiesSnapshotCache.connectorsKeyOf(
            widget.connection,
            widget.profile,
          )
        : CapabilitiesSnapshotCache.keyOf(widget.connection, widget.profile),
    connectorsOnly: widget.connectors,
    readOnly: widget.connection.readOnly,
    instanceId: widget.connection.id,
    destinationLabel:
        '${widget.connection.label} · ${widget.profile.trim().isEmpty ? 'default' : widget.profile.trim()}',
    initialTab: widget.initialTab,
    initialSegment: widget.initialSegment,
    initialKind: widget.initialKind,
    learnLauncher: widget.learnLauncher,
    toolsBuilder: (_) => ExtensionsToolsScreen(
      gateway: _gatewayLease.client,
      runtimeSessionId: widget.runtimeSessionId,
      readOnly: widget.connection.readOnly,
    ),
    serverBuilder: (context) => AdminIntegrationsScreen(
      gateway: _gatewayLease.client,
      webhookGateway: _gatewayLease.client.webhooksOf(widget.profile),
      // Edits that keep the secret, when the server's Console Agents plugin
      // offers `webhooks.update` (PROTOCOL §10.19).
      webhookEditor: ConsoleAgentsWebhookEditor(
        widget.connection,
        profile: widget.profile,
        hub: ConsoleAgentsDirectory.instance?.effectiveHub,
      ),
      mcpGateway: _gatewayLease.client.mcpProvisioningOf(widget.profile),
      readOnly: widget.connection.readOnly,
      initialSection: AdminIntegrationsSection.webhooks,
      title: Strings.of(context).exuMoreServer,
    ),
    sourceInstaller: _gatewayLease.client.installPlugin,
    connection: widget.connection,
    workHub: widget.workHub,
    scopeSelector: widget.scopeSelector,
    onTabChanged: widget.onTabChanged,
  );
}

/// The last complete hub read per connection and profile, in memory only.
///
/// Like Desktop's query cache, reopening Capabilities paints what it showed
/// last and refreshes behind (a thin progress line says so), unless the read
/// is younger than [freshFor]. A switch the server confirmed is patched into
/// the entry; any other change drops it before reloading, so a later open
/// never paints the pre-change state as current. Nothing is written to disk.
final class CapabilitiesSnapshotCache {
  CapabilitiesSnapshotCache({
    this.capacity = 8,
    this.freshFor = Duration.zero,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The app's cache. From Perfil each Extensions tab opens its own screen:
  /// a read this recent is shown as it is, without asking the server again
  /// (the owner, 7 dic: every tab paid the whole 7-11 s load again).
  static final shared = CapabilitiesSnapshotCache(
    freshFor: const Duration(seconds: 30),
  );

  final int capacity;

  /// How long a complete read stands without a new one; zero = always
  /// refresh behind the cached paint.
  final Duration freshFor;
  final DateTime Function() _clock;
  final Map<
    String,
    (CapabilitiesSnapshot, DateTime, Map<CapabilityFeature, bool>)
  >
  _entries = {};

  /// Another server, access level or profile is another key.
  static String keyOf(SavedConnection connection, String profile) {
    final owner = profile.trim().isEmpty ? 'default' : profile.trim();
    return '${connection.id}|${connection.baseUrl}|'
        '${connection.effectiveDashboardUrl}|${connection.readOnly}|$owner';
  }

  /// The «Conectores» page's entry for the same server and profile.
  static String connectorsKeyOf(SavedConnection connection, String profile) =>
      '${keyOf(connection, profile)}|connectors';

  CapabilitiesSnapshot? read(String key) => _entries[key]?.$1;

  /// The last read that is not complete yet, or had a source fail: shown at
  /// once by the next screen of the same key, which reads again behind it.
  /// Never fresh, never a count anywhere else.
  final Map<String, CapabilitiesSnapshot> _provisional = {};

  CapabilitiesSnapshot? readProvisional(String key) => _provisional[key];

  void writeProvisional(String key, CapabilitiesSnapshot snapshot) {
    // A complete entry is shown first and holds more: a half read written
    // behind it (a tab still mounted under another) would only come back,
    // older, once the entry leaves.
    if (_entries.containsKey(key)) return;
    _provisional.remove(key);
    _provisional[key] = snapshot;
    while (_provisional.length > capacity) {
      _provisional.remove(_provisional.keys.first);
    }
  }

  /// The entry was read less than [freshFor] ago.
  bool isFresh(String key) {
    final entry = _entries[key];
    if (entry == null || freshFor <= Duration.zero) return false;
    final age = _clock().difference(entry.$2);
    return !age.isNegative && age < freshFor;
  }

  /// What the server supported when the entry was read (see
  /// [CapabilitiesRepository.adoptSupport]).
  Map<CapabilityFeature, bool> supportOf(String key) =>
      _entries[key]?.$3 ?? const {};

  void write(
    String key,
    CapabilitiesSnapshot snapshot, {
    Map<CapabilityFeature, bool> support = const {},
  }) {
    if (!snapshot.complete || snapshot.partial) return;
    _provisional.remove(key);
    _entries.remove(key);
    _entries[key] = (snapshot, _clock(), support);
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// A change the server confirmed, patched into the entry: it keeps the
  /// time of the read it patches, so it ages like that read. A snapshot that
  /// cannot stand in for the entry drops it: never a pre-change read.
  void patch(String key, CapabilitiesSnapshot snapshot) {
    final entry = _entries[key];
    if (!snapshot.complete || snapshot.partial) {
      _entries.remove(key);
      if (entry != null || _provisional.containsKey(key)) {
        writeProvisional(key, snapshot);
      }
      return;
    }
    if (entry == null) {
      // No complete read to patch: a half read from before the change must
      // not be shown again.
      _provisional.remove(key);
      return;
    }
    _entries[key] = (snapshot, entry.$2, entry.$3);
  }

  void remove(String key) {
    _entries.remove(key);
    _provisional.remove(key);
  }
}

class CapabilitiesScreen extends StatefulWidget {
  final CapabilitiesRepository repository;

  /// Optional last-read cache; [snapshotKey] names this screen's entry.
  final CapabilitiesSnapshotCache? snapshotCache;
  final String snapshotKey;
  final bool readOnly;
  final String instanceId;

  /// `<server label> · <profile>` shown in install confirmations.
  final String destinationLabel;

  /// The tab shown first. Null falls back to the legacy pair below.
  final ExtensionsTab? initialTab;

  /// Legacy way to say where to land; see [CapabilitiesSegment]. `catalog`
  /// makes this a hub page (no tabs); the default opens the Skills tab.
  final CapabilitiesSegment initialSegment;

  /// With the `installed` segment, the tab to open; with `catalog`, the kind
  /// of the hub (`plugin` is the Plugin Hub, `mcp` the MCP catalog).
  final CapabilityKind? initialKind;
  final Duration searchDebounce;

  /// Opens the chat of the profile's agent that learns a skill; null (a
  /// read-only connection) leaves the menu entry out.
  final LasChatLauncher? learnLauncher;

  /// The tool groups page, under the ⋯ menu; null leaves the entry out.
  final WidgetBuilder? toolsBuilder;

  /// The webhooks and server status page, under the ⋯ menu; null leaves the
  /// entry out.
  final WidgetBuilder? serverBuilder;

  /// Installs a plugin from an owner/repo or Git URL; null leaves the entry
  /// out of the Plugins «+» menu.
  final PluginSourceInstaller? sourceInstaller;

  /// The server, for what «Conectores» reaches outside this repository: its
  /// Git forges and agents (the agents plugin), the Nous sign-in and
  /// messaging. Null leaves those out.
  final SavedConnection? connection;

  /// The agents plugin's hub; null uses the app's.
  final ConsoleAgentsHub? workHub;

  /// «Conectores» instead of Extensions: no tabs; the Nous apps, the
  /// server's GitHub/GitLab, the agents' sign-ins and messaging. MCP
  /// servers stay in Extensions' MCP tab.
  final bool connectorsOnly;

  /// Desktop's profile scope selector, beside the search («Conectores»).
  final Widget? scopeSelector;

  /// Told when the person changes tab.
  final ValueChanged<ExtensionsTab>? onTabChanged;

  /// Test seam: the server's forges (built from [connection] otherwise).
  final ConnectorForges? forges;

  const CapabilitiesScreen({
    super.key,
    required this.repository,
    this.snapshotCache,
    this.snapshotKey = '',
    this.readOnly = false,
    this.instanceId = '',
    this.destinationLabel = '',
    this.initialTab,
    this.initialSegment = CapabilitiesSegment.installed,
    this.initialKind,
    this.searchDebounce = const Duration(milliseconds: 450),
    this.learnLauncher,
    this.toolsBuilder,
    this.serverBuilder,
    this.sourceInstaller,
    this.connection,
    this.workHub,
    this.connectorsOnly = false,
    this.scopeSelector,
    this.onTabChanged,
    this.forges,
  });

  @override
  State<CapabilitiesScreen> createState() => _CapabilitiesScreenState();
}

enum _AddAction {
  skillHub,
  newSkill,
  learnSkill,
  updateSkills,
  pluginHub,
  installFromSource,
  mcpCatalog,
  addMcp,
}

enum _MoreAction { tools, server }

/// Which installed items a tab lists.
enum _StatusFilter { all, active, inactive }

/// Facet values offered by the filter surface.
sealed class _Facet {
  const _Facet();
}

final class _KindFacet extends _Facet {
  final CapabilityKind? kind;
  const _KindFacet(this.kind);
  @override
  bool operator ==(Object other) => other is _KindFacet && other.kind == kind;
  @override
  int get hashCode => kind.hashCode;
}

final class _TrustFacet extends _Facet {
  final CapabilityTrust? trust;
  const _TrustFacet(this.trust);
  @override
  bool operator ==(Object other) =>
      other is _TrustFacet && other.trust == trust;
  @override
  int get hashCode => trust.hashCode ^ 7;
}

final class _ActiveFacets extends _Facet {
  const _ActiveFacets();
}

class _CapabilitiesScreenState extends State<CapabilitiesScreen> {
  static const int _groupCap = 30;
  static const int _revealStep = 60;

  /// A hub page: the catalog of one kind (or of every kind), stacked over a
  /// tab. Without it this is the Extensions screen with its three tabs.
  late final bool _isHub =
      widget.initialTab == null &&
      widget.initialSegment == CapabilitiesSegment.catalog;

  late ExtensionsTab _tab =
      widget.initialTab ??
      (widget.initialSegment == CapabilitiesSegment.connectors
          ? ExtensionsTab.mcp
          : (widget.initialKind?.tab ?? ExtensionsTab.skills));
  CapabilitiesSnapshot? _snapshot;
  Object? _error;
  bool _loading = true;
  late CapabilityFilter _filter = CapabilityFilter(
    kind: _isHub ? widget.initialKind : null,
  );
  final TextEditingController _search = TextEditingController();
  final GlobalKey _moreKey = GlobalKey(debugLabel: 'cph-more');
  final GlobalKey _addKey = GlobalKey(debugLabel: 'exu-add');
  final GlobalKey _filterKey = GlobalKey(debugLabel: 'cph-filter');

  /// How many rows of a kind are on screen beyond the first [_groupCap]; a
  /// long list grows in steps, so opening 153 skills never builds them all.
  final Map<CapabilityKind, int> _shownRows = {};
  Timer? _debounce;
  List<CapabilityItem> _hubResults = const [];
  bool _hubFailed = false;
  bool _hubSearching = false;
  int _hubGeneration = 0;
  bool _busy = false;

  /// Switches with a request in flight, and what each one shows meanwhile.
  /// A failed request removes its entry, which is the rollback.
  final Set<String> _toggling = {};
  final Map<String, bool> _shown = {};

  /// Each tab keeps its own search text and status filter.
  final Map<ExtensionsTab, String> _queries = {};
  final Map<ExtensionsTab, _StatusFilter> _statuses = {};

  /// One scroll position per tab: switching tabs never lands the reader in
  /// the middle of another list.
  final ScrollController _scroll = ScrollController();
  final Map<ExtensionsTab, double> _offsets = {};

  /// A cached snapshot is on screen while the server answers again.
  bool _revalidating = false;

  /// The snapshot on screen is another tab's unfinished read.
  bool _fromProvisional = false;

  /// Skills that appeared while the learn chat was open: shown tinted for a
  /// few seconds, once.
  Set<String> _learned = const {};
  Timer? _learnedTimer;

  CapabilitiesRepository get _repo => widget.repository;

  _StatusFilter get _status => _statuses[_tab] ?? _StatusFilter.all;

  /// The catalog filtered to plugins: the Plugin Hub.
  bool get _hubMode => _isHub && _filter.kind == CapabilityKind.plugin;

  /// Opens the hub of [kind] as its own page over this tab; back returns to
  /// the same tab and reads the lists again, as something may have been
  /// installed there.
  Future<void> _openHub(CapabilityKind kind) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CapabilitiesScreen(
          repository: _repo,
          snapshotCache: widget.snapshotCache,
          snapshotKey: widget.snapshotKey,
          readOnly: widget.readOnly,
          instanceId: widget.instanceId,
          destinationLabel: widget.destinationLabel,
          initialSegment: CapabilitiesSegment.catalog,
          initialKind: kind,
          searchDebounce: widget.searchDebounce,
        ),
      ),
    );
    if (mounted) _reloadAfterChange();
  }

  /// A change was made: the cached read no longer describes the server.
  void _dropCached() => widget.snapshotCache?.remove(widget.snapshotKey);

  void _reloadAfterChange() {
    _dropCached();
    unawaited(_load());
  }

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened(
      widget.connectorsOnly ? 'connectors' : 'capabilities',
      owner: this,
    );
    // «Conectores» reads the server's forges (`forges.status`) from the
    // start, beside `connectors.*`: built with the cards, they were asked
    // only once the whole connectors read had landed (APK 14079: asked at
    // t≈2.3 s, GitHub's answer at t≈4 s).
    if (widget.connectorsOnly) _forges;
    final cache = widget.snapshotCache;
    final cached = cache?.read(widget.snapshotKey);
    final provisional = cached == null
        ? cache?.readProvisional(widget.snapshotKey)
        : null;
    if (provisional != null) {
      // Another tab left before its read was complete (or a source failed):
      // what it had is shown now and read again behind.
      _snapshot = provisional;
      _fromProvisional = true;
      _loading = false;
      _revalidating = true;
    } else if (cached != null) {
      _snapshot = cached;
      _loading = false;
      // Read a moment ago (another tab, the same server and profile): shown
      // as it is; pulling down still reads again.
      // «Conectores» always reads: a sign-in finished in the browser must
      // show at once.
      if (!widget.connectorsOnly && cache!.isFresh(widget.snapshotKey)) {
        _repo.adoptSupport(cache.supportOf(widget.snapshotKey));
        return;
      }
      _revalidating = true;
    } else {
      _paintKept();
    }
    unawaited(_load());
  }

  /// How this page keeps its last read on the phone; null keeps nothing (no
  /// connection to key it by, or a hub page, whose catalog is not kept).
  ScreenSnapshotKind<CapabilitiesSnapshot>? get _keptKind =>
      widget.connection == null || _isHub
      ? null
      : widget.connectorsOnly
      ? keptConnectors
      : keptExtensions;

  /// Nothing in memory (the first open after a relaunch, or of another
  /// profile): the last read kept on the phone for this server and profile,
  /// on this very frame when this process already holds it, else as soon as
  /// the phone gives it while nothing else is shown. The read refreshes it
  /// behind (el propietario, 8 dic: «abrir todo al toque»).
  void _paintKept() {
    final kind = _keptKind;
    final connection = widget.connection;
    if (kind == null || connection == null) return;
    final kept = ScreenSnapshots.peek(kind, connection, _repo.profile);
    if (kept != null) {
      _showKept(kept);
      return;
    }
    final generation = _loadGeneration;
    unawaited(
      ScreenSnapshots.load(kind, connection, _repo.profile).then((kept) {
        if (kept == null ||
            !mounted ||
            _snapshot != null ||
            !_loading ||
            _loadGeneration > generation + 1) {
          return;
        }
        setState(() => _showKept(kept));
      }),
    );
  }

  void _showKept(CapabilitiesSnapshot kept) {
    _snapshot = kept;
    _fromKept = true;
    // Like another tab's unfinished read: the first answer that has all it
    // shows replaces it, without waiting for the deferred catalog.
    _fromProvisional = true;
    _loading = false;
    _revalidating = true;
  }

  /// The next opening, after a relaunch too, paints [snapshot] at once.
  void _keep(CapabilitiesSnapshot snapshot) {
    final kind = _keptKind;
    final connection = widget.connection;
    if (kind == null || connection == null) return;
    ScreenSnapshots.save(
      kind,
      connection,
      _repo.profile,
      keptFormOf(snapshot, Strings.of(context)),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _learnedTimer?.cancel();
    _search.dispose();
    _scroll.dispose();
    _hostedFlow?.dispose();
    // Only the forges this screen built are its to close.
    if (widget.forges == null) _ownForges?.dispose();
    super.dispose();
  }

  int _loadGeneration = 0;

  /// «Conectores»: a read of this opening reached the Nous apps.
  bool _connectorsConfirmed = false;

  /// «Conectores»: a later read could not; the cards shown stay.
  bool _connectorsRefreshFailed = false;

  /// [_snapshot] came from the phone ([ScreenSnapshots]) and no read of
  /// this opening has confirmed it yet: painted, never acted on (its rows
  /// lack what a detail or a switch needs).
  bool _fromKept = false;

  /// Extensions: a read of this opening answered.
  bool _readConfirmed = false;

  /// Extensions: a later read failed; the rows shown stay, and a line says
  /// so.
  Object? _refreshFailure;

  /// Switches the server confirmed while the current load was in flight:
  /// its answers may predate them, so they are patched back in.
  final Map<String, (CapabilityKind, String, String, bool)> _confirmed = {};

  CapabilitiesSnapshot _withConfirmed(CapabilitiesSnapshot snapshot) {
    var out = snapshot;
    for (final (kind, name, key, enabled) in _confirmed.values) {
      out = out.withEnabled(kind, name, enabled, key: key);
    }
    return out;
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    bool current() => mounted && generation == _loadGeneration;
    var settled = false;
    // This load reads after every change made so far.
    _confirmed.clear();
    setState(() {
      _loading = _snapshot == null;
      _error = null;
    });
    // Early paints only while nothing complete is shown: a refresh keeps its
    // complete snapshot, and a late early answer never replaces the final
    // one.
    void early(CapabilitiesSnapshot early) {
      if (!current() || settled) return;
      final shown = _snapshot;
      if (_fromProvisional) {
        // A provisional read (complete with a source down, or half a read)
        // stays until this one has all it had: its lists, the plugins' keys,
        // the titles, MCP's live state. Nothing goes back to loading.
        if (shown != null && !early.covers(shown)) return;
      } else if (shown?.complete == true) {
        return;
      }
      _fromProvisional = false;
      final next = _withConfirmed(early);
      setState(() {
        _snapshot = next;
        _fromKept = false;
        _loading = false;
      });
      widget.snapshotCache?.writeProvisional(widget.snapshotKey, next);
    }

    try {
      final snapshot = widget.connectorsOnly
          ? await CapabilitiesSnapshot.loadConnectors(_repo)
          : await CapabilitiesSnapshot.load(
              _repo,
              onSkills: early,
              onLists: early,
              // The Plugin Hub page is the catalog: asked at once there.
              deferPluginCatalog:
                  !(_isHub &&
                      (widget.initialKind == null ||
                          widget.initialKind == CapabilityKind.plugin)),
            );
      settled = true;
      if (!current()) return;
      final shown = _withConfirmed(snapshot);
      // «Conectores»: `loadConnectors` never throws, so a read that could
      // not reach the Nous apps arrives as a snapshot. It never replaces
      // what is kept (it did, and the next opening painted the failure).
      // After a read of this opening that reached them, the cards stay and
      // a line says the refresh failed; a failed first read shows its
      // notice as before (what was kept is no proof the server answers).
      if (widget.connectorsOnly && shown.connectorsFailed) {
        final previous = _snapshot;
        setState(() {
          if (_connectorsConfirmed &&
              previous != null &&
              !previous.connectorsFailed) {
            _connectorsRefreshFailed = true;
          } else {
            _snapshot = shown;
            _fromKept = false;
          }
          _loading = false;
          _revalidating = false;
        });
        _fromProvisional = false;
        return;
      }
      setState(() {
        _snapshot = shown;
        _fromKept = false;
        _loading = false;
        _revalidating = false;
        if (widget.connectorsOnly) {
          _connectorsConfirmed = true;
          _connectorsRefreshFailed = false;
        } else {
          _readConfirmed = true;
          _refreshFailure = null;
        }
      });
      _fromProvisional = false;
      final cache = widget.snapshotCache;
      if (shown.complete && !shown.partial) {
        cache?.write(widget.snapshotKey, shown, support: _repo.probedSupport);
        _keep(shown);
      } else {
        cache?.writeProvisional(widget.snapshotKey, shown);
      }
    } catch (error) {
      settled = true;
      if (!current()) return;
      setState(() {
        _revalidating = false;
        if (_fromKept) {
          // What the phone kept is no proof the server answers: a failed
          // first read shows its failure as before.
          _snapshot = null;
          _fromKept = false;
          _fromProvisional = false;
          _error = error;
        } else if (_snapshot?.complete == false) {
          // An early paint stays; the failure of the rest is partial.
          _snapshot = CapabilitiesSnapshot(
            catalog: _snapshot!.catalog,
            installed: _snapshot!.installed,
            mcpServers: _snapshot!.mcpServers,
            mcpRuntime: _snapshot!.mcpRuntime,
            skillsUpdatable: _snapshot!.skillsUpdatable,
            listFailures: _snapshot!.listFailures,
            pluginCatalogRead: _snapshot!.pluginCatalogRead,
            partial: true,
          );
        } else {
          _error = error;
          // After a read of this opening, what is shown stays with a line.
          if (_readConfirmed && _snapshot != null) _refreshFailure = error;
        }
        _loading = false;
      });
    }
  }

  void _onQuery(String value) {
    setState(() => _filter = _filter.copyWith(query: value));
    if (!_isHub) {
      // A tab searches what is installed, on the phone, for each keystroke.
      _queries[_tab] = value;
      return;
    }
    _debounce?.cancel();
    final q = value.trim();
    // The skills hub search never lists plugins: a plugin search is local, over
    // the catalog the server published.
    if (q.length < 3 ||
        _filter.kind == CapabilityKind.plugin ||
        _repo.supports(CapabilityFeature.hubSearch) == false) {
      _hubGeneration++;
      setState(() {
        _hubResults = const [];
        _hubFailed = false;
        _hubSearching = false;
      });
      return;
    }
    final generation = ++_hubGeneration;
    setState(() => _hubSearching = true);
    _debounce = Timer(widget.searchDebounce, () async {
      try {
        final results = await _repo.searchHub(q);
        if (!mounted || generation != _hubGeneration) return;
        setState(() {
          _hubResults = results;
          _hubFailed = false;
          _hubSearching = false;
        });
      } catch (error) {
        if (!mounted || generation != _hubGeneration) return;
        setState(() {
          _hubSearching = false;
          _hubResults = const [];
          _hubFailed =
              capabilityFailureKindOf(error) !=
              CapabilityFailureKind.unsupported;
        });
      }
    });
  }

  Future<void> _openFilter() async {
    final s = Strings.of(context);
    final kindGroup = s.cphFilterType;
    final trustGroup = s.cphFilterTrust;
    final chosen = await showHermesOptions<_Facet>(
      context: context,
      anchorKey: _filterKey,
      title: s.cphFilter,
      searchThreshold: 100,
      selected: const _ActiveFacets(),
      equals: (option, _) => switch (option) {
        _KindFacet(:final kind) => kind == _filter.kind,
        _TrustFacet(:final trust) => trust == _filter.trust,
        _ActiveFacets() => false,
      },
      options: [
        if (widget.initialKind == null)
          HermesOption(
            key: const ValueKey('cph-filter-kind-all'),
            value: const _KindFacet(null),
            label: s.cphFilterAllTypes,
            group: kindGroup,
          ),
        if (widget.initialKind == null)
          for (final kind in CapabilityKind.values)
            HermesOption(
              key: ValueKey('cph-filter-kind-${kind.name}'),
              value: _KindFacet(kind),
              label: capabilityKindGroupLabel(s, kind),
              icon: capabilityKindIcon(kind),
              group: kindGroup,
            ),
        HermesOption(
          key: const ValueKey('cph-filter-trust-all'),
          value: const _TrustFacet(null),
          label: s.cphFilterAnyTrust,
          group: trustGroup,
        ),
        for (final trust in const [
          CapabilityTrust.official,
          CapabilityTrust.trusted,
          CapabilityTrust.community,
          CapabilityTrust.local,
        ])
          HermesOption(
            key: ValueKey('cph-filter-trust-${trust.name}'),
            value: _TrustFacet(trust),
            label: capabilityTrustLabel(s, trust),
            group: trustGroup,
          ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _filter = switch (chosen) {
        _KindFacet(:final kind) => _filter.copyWith(
          kind: kind,
          clearKind: kind == null,
        ),
        _TrustFacet(:final trust) => _filter.copyWith(
          trust: trust,
          clearTrust: trust == null,
        ),
        _ActiveFacets() => _filter,
      };
    });
  }

  /// The actions of the «+» of the current tab. The hubs are navigation, so
  /// they stay available on a read-only connection (installing there is what
  /// is refused, in the detail).
  List<HermesAction<_AddAction>> _addActions() {
    final s = Strings.of(context);
    final writable = !widget.readOnly;
    return switch (_tab) {
      ExtensionsTab.skills => [
        HermesAction(
          key: const ValueKey('exu-add-skill-hub'),
          value: _AddAction.skillHub,
          label: s.exuMenuSkillHub,
          icon: HIcons.storefront_outlined,
        ),
        if (writable && _repo.supports(CapabilityFeature.skillCreate) != false)
          HermesAction(
            key: const ValueKey('spp-menu-new-skill'),
            value: _AddAction.newSkill,
            label: s.sppMenuNewSkill,
            icon: HIcons.add_rounded,
          ),
        if (_canLearn)
          HermesAction(
            key: const ValueKey('las-menu-learn-skill'),
            value: _AddAction.learnSkill,
            label: s.lasMenuLearn,
            icon: HIcons.auto_awesome_rounded,
          ),
        if (writable && (_snapshot?.skillsUpdatable ?? false))
          HermesAction(
            key: const ValueKey('cph-menu-update-skills'),
            value: _AddAction.updateSkills,
            label: s.cphMenuUpdateSkills,
            icon: HIcons.system_update_alt_rounded,
          ),
      ],
      ExtensionsTab.plugins => [
        if (_repo.supports(CapabilityFeature.pluginCatalog) != false)
          HermesAction(
            key: const ValueKey('exu-add-plugin-hub'),
            value: _AddAction.pluginHub,
            label: s.exuMenuPluginHub,
            icon: HIcons.storefront_outlined,
          ),
        if (writable && widget.sourceInstaller != null)
          HermesAction(
            key: const ValueKey('exu-add-plugin-source'),
            value: _AddAction.installFromSource,
            label: s.exuMenuInstallSource,
            icon: HIcons.download_rounded,
          ),
      ],
      ExtensionsTab.mcp => [
        HermesAction(
          key: const ValueKey('exu-add-mcp-catalog'),
          value: _AddAction.mcpCatalog,
          label: s.exuMenuMcpCatalog,
          icon: HIcons.storefront_outlined,
        ),
        if (writable && _repo.supports(CapabilityFeature.mcpServers) != false)
          HermesAction(
            key: const ValueKey('spp-menu-add-mcp'),
            value: _AddAction.addMcp,
            label: s.sppMenuAddMcp,
            icon: HIcons.hub_outlined,
          ),
      ],
    };
  }

  Future<void> _openAdd() async {
    final actions = _addActions();
    if (actions.isEmpty) return;
    final chosen = await showHermesMenu<_AddAction>(
      context: context,
      anchorKey: _addKey,
      actions: actions,
    );
    if (!mounted || chosen == null) return;
    switch (chosen) {
      case _AddAction.skillHub:
        await _openHub(CapabilityKind.skill);
      case _AddAction.newSkill:
        await _newSkill();
      case _AddAction.learnSkill:
        await _learnSkill();
      case _AddAction.updateSkills:
        await _updateSkills();
      case _AddAction.pluginHub:
        await _openHub(CapabilityKind.plugin);
      case _AddAction.installFromSource:
        await _installFromSource();
      case _AddAction.mcpCatalog:
        await _openHub(CapabilityKind.mcp);
      case _AddAction.addMcp:
        await _addMcp();
    }
  }

  /// The ⋯ of the header: what concerns the whole server, not one tab.
  Future<void> _openMore() async {
    final s = Strings.of(context);
    final chosen = await showHermesMenu<_MoreAction>(
      context: context,
      anchorKey: _moreKey,
      actions: [
        if (widget.toolsBuilder != null)
          HermesAction(
            key: const ValueKey('exu-more-tools'),
            value: _MoreAction.tools,
            label: s.exuToolGroupsTitle,
            icon: HIcons.handyman_outlined,
          ),
        if (widget.serverBuilder != null)
          HermesAction(
            key: const ValueKey('exu-more-server'),
            value: _MoreAction.server,
            label: s.exuMoreServer,
            icon: HIcons.admin_panel_settings_outlined,
          ),
      ],
    );
    if (!mounted || chosen == null) return;
    final builder = switch (chosen) {
      _MoreAction.tools => widget.toolsBuilder!,
      _MoreAction.server => widget.serverBuilder!,
    };
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));
    // The server pages can change what the tabs list (an MCP added or
    // authorised there): read again on the way back.
    if (mounted) _reloadAfterChange();
  }

  /// Plugin from an owner/repo or Git URL: validated, confirmed, then asked
  /// of the server's own installer. It lands where every plugin lands:
  /// switched off unless the person chose otherwise in the form.
  Future<void> _installFromSource() async {
    final install = widget.sourceInstaller;
    if (_busy || widget.readOnly || install == null) return;
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    try {
      final result = await installPluginFromSource(context, install: install);
      if (result == null || !mounted) return;
      final withNotice = result.notices.isNotEmpty;
      notices.notify(
        withNotice ? FeedbackKind.critical : FeedbackKind.routine,
        withNotice
            ? s.extensionsCenterPluginInstalledWithNotice
            : s.extensionsCenterPluginInstalled,
        warning: withNotice,
      );
      _reloadAfterChange();
    } catch (error) {
      if (mounted) {
        notices.notify(FeedbackKind.error, _installFailureText(s, error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _updateSkills() async {
    if (_busy) return;
    final s = Strings.of(context);
    final ok = await confirmMutatingAction(
      context,
      instanceId: widget.instanceId,
      readOnlyInstance: widget.readOnly,
      risk: CommandRisk.medium,
      title: s.cphConfirmUpdateSkills,
    );
    if (!ok || !mounted) return;
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    try {
      await runCapabilityProgress(
        context,
        label: s.cphProgressUpdatingSkills,
        task: (line) => _repo.updateSkills(
          onProgress: (status) => line.value = status.tail,
        ),
      );
      if (!mounted) return;
      notices.notify(FeedbackKind.routine, s.cphDoneSkillsUpdated);
      _reloadAfterChange();
    } catch (error) {
      if (!mounted) return;
      notices.notify(FeedbackKind.error, capabilityFailureMessage(s, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _newSkill() async {
    if (_busy || widget.readOnly) return;
    final created = await pushHermesFormPage<String>(
      context,
      name: 'skill-create',
      builder: (_) => SkillCreateScreen(
        repository: _repo,
        instanceId: widget.instanceId,
        readOnly: widget.readOnly,
        destinationLabel: widget.destinationLabel,
      ),
    );
    if (!mounted) return;
    if (created != null) {
      AppFeedback.of(context).notify(
        FeedbackKind.routine,
        Strings.of(context).sppSkillCreated(created),
      );
      _reloadAfterChange();
    } else {
      // A server without the route learned it while trying: the entry goes.
      setState(() {});
    }
  }

  bool get _canLearn => !widget.readOnly && widget.learnLauncher != null;

  Set<String> _installedSkillNames(CapabilitiesSnapshot snapshot) => {
    for (final item in snapshot.installed)
      if (item.kind == CapabilityKind.skill) item.installedName,
  };

  /// Learn a skill: the form words the request, the profile's agent does the
  /// work in a chat of its own, and on the way back the list is read again.
  /// A skill that was not there before is tinted once. The agent may still be
  /// working when the user comes back; a later pull to refresh shows it.
  Future<void> _learnSkill() async {
    final launch = widget.learnLauncher;
    if (_busy || !_canLearn || launch == null) return;
    final request = await pushHermesFormPage<String>(
      context,
      name: 'skill-learn',
      builder: (_) => LasLearnScreen(destinationLabel: widget.destinationLabel),
    );
    if (!mounted || request == null) return;
    final known = _snapshot;
    final before = known == null ? null : _installedSkillNames(known);
    await launch(context, LasRequest.buildPrompt(request));
    if (!mounted) return;
    _dropCached();
    await _load();
    final fresh = _snapshot;
    if (!mounted || before == null || fresh == null) return;
    final added = _installedSkillNames(fresh).difference(before);
    if (added.isEmpty) return;
    _learnedTimer?.cancel();
    setState(() => _learned = added);
    _learnedTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _learned = const {});
    });
  }

  String _controlFailureText(Strings s, Object error) =>
      switch (error is DesktopControlFailure
      ? error.kind
      : DesktopControlFailureKind.unavailable) {
        DesktopControlFailureKind.unsupported => s.cphFailUnsupported,
        DesktopControlFailureKind.forbidden => s.cphFailForbidden,
        DesktopControlFailureKind.rejected => s.sppMcpAddRejected,
        DesktopControlFailureKind.invalidResponse => s.cphFailInvalid,
        DesktopControlFailureKind.unavailable => s.cphFailUnavailable,
      };

  /// Adds an MCP server through the shared form: the phone only sends the
  /// description; the server stores it and nothing runs here.
  Future<void> _addMcp() async {
    if (_busy || widget.readOnly) return;
    final draft = await pushHermesFormPage<McpServerDraft>(
      context,
      name: 'mcp-manual-create',
      builder: (_) => McpServerDraftSurface(
        connectionId: widget.instanceId.isEmpty ? null : widget.instanceId,
      ),
    );
    if (!mounted || draft == null) return;
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    final approved = await confirmMutatingAction(
      context,
      instanceId: widget.instanceId,
      readOnlyInstance: widget.readOnly,
      risk: CommandRisk.high,
      title: s.sppMcpAddConfirmTitle(draft.name),
      detail: s.sppMcpAddConfirmBody,
    );
    if (!approved || !mounted) return;
    setState(() => _busy = true);
    var created = false;
    try {
      await _repo.addMcpServer(draft);
      created = true;
      if (mounted) {
        notices.notify(FeedbackKind.routine, s.sppMcpAdded(draft.name));
      }
    } catch (error) {
      if (mounted) {
        notices.notify(FeedbackKind.error, _controlFailureText(s, error));
      }
    }
    McpOAuthFlow? flow;
    if (created && draft.auth == McpAuthMode.oauth) {
      try {
        flow = await _repo.startMcpOAuth(draft.name);
      } catch (error) {
        if (mounted) {
          notices.notify(FeedbackKind.error, _controlFailureText(s, error));
        }
      }
    }
    if (mounted) setState(() => _busy = false);
    if (created && mounted) _dropCached();
    if (mounted && flow != null) {
      await showMcpOAuthFlowSurface(
        context: context,
        gateway: _repo,
        initialFlow: flow,
      );
    }
    if (created && mounted) unawaited(_load());
  }

  // ── Switches ────────────────────────────────────────────────────────────

  bool _switchable(CapabilityItem item) =>
      item.installed &&
      !item.stateUnknown &&
      item.enabled != null &&
      item.installedName.isNotEmpty &&
      (item.kind != CapabilityKind.plugin || item.installedKey.isNotEmpty);

  /// Why the switch of [item] cannot be used, in one short line; null when
  /// it can (or while its own change is in flight).
  String? _switchWhy(Strings s, CapabilityItem item) {
    if (widget.readOnly) return s.cphSwitchWhyReadOnly;
    if (_switchable(item)) return null;
    if (item.kind != CapabilityKind.plugin) return s.cphSwitchWhyUnavailable;
    if (_snapshot?.pluginStatePending ?? false) return s.cphSwitchWhyChecking;
    return s.cphSwitchWhyNoKey;
  }

  /// A switch's identity across reads and pages: the Plugin Hub row of an
  /// installed plugin has the catalog's id, its tab row the installed one;
  /// the installed name and key are the same on both.
  String _switchId(CapabilityItem item) =>
      '${item.kind.name}|${item.installedName}|${item.installedKey}';

  bool _isOn(CapabilityItem item) =>
      _shown[_switchId(item)] ?? item.enabled ?? false;

  /// Flips [item] on screen first and asks the server; a refusal, a timeout
  /// or a lost connection puts the switch back and says why. A second tap
  /// while the first is in flight does nothing.
  Future<void> _toggle(CapabilityItem item, bool value) async {
    final switchId = _switchId(item);
    if (widget.readOnly ||
        _fromKept ||
        _toggling.contains(switchId) ||
        !_switchable(item)) {
      return;
    }
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    setState(() => _toggling.add(switchId));
    try {
      final approved = await confirmMutatingAction(
        context,
        instanceId: widget.instanceId,
        readOnlyInstance: widget.readOnly,
        risk: CommandRisk.low,
        title: value ? s.cphActionEnable : s.cphActionDisable,
        detail: item.name,
      );
      if (!approved || !mounted) return;
      setState(() => _shown[switchId] = value);
      var restart = false;
      switch (item.kind) {
        case CapabilityKind.skill:
          await _repo.setSkillEnabled(item.installedName, value);
        case CapabilityKind.plugin:
          final result = await _repo.setPluginEnabled(
            item.installedName,
            value,
            key: item.installedKey,
          );
          restart = result.restartRequired;
        case CapabilityKind.mcp:
          await _repo.setMcpEnabled(item.installedName, value);
      }
      if (!mounted) return;
      // The confirmed state is patched in, here and in the cached read, so
      // the next tab opened shows it without reading everything again.
      final key = item.kind == CapabilityKind.plugin ? item.installedKey : '';
      _confirmed[switchId] = (item.kind, item.installedName, key, value);
      final snapshot = _snapshot;
      if (snapshot != null) {
        final patched = snapshot.withEnabled(
          item.kind,
          item.installedName,
          value,
          key: key,
        );
        setState(() => _snapshot = patched);
        widget.snapshotCache?.patch(widget.snapshotKey, patched);
        if (patched.complete && !patched.partial) _keep(patched);
      }
      final done = value
          ? s.cphDoneEnabled(item.name)
          : s.cphDoneDisabled(item.name);
      if (restart) {
        // The change is saved but not live: the user has something to do.
        notices.notify(
          FeedbackKind.critical,
          '$done\n${s.cphRestartRequired}',
          warning: true,
        );
      } else {
        notices.notify(FeedbackKind.routine, done);
      }
    } catch (error) {
      if (!mounted) return;
      if (capabilityFailureKindOf(error) == CapabilityFailureKind.uncertain) {
        // It may have landed: read the truth, never retry.
        notices.notify(
          FeedbackKind.error,
          s.cphUncertainRefreshed,
          warning: true,
        );
        _reloadAfterChange();
      } else {
        notices.notify(
          FeedbackKind.error,
          '${s.sppToggleFailed(item.name)}\n${capabilityFailureMessage(s, error)}',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _toggling.remove(switchId);
          _shown.remove(switchId);
        });
      }
    }
  }

  void _selectTab(ExtensionsTab value) {
    if (value == _tab) return;
    if (_scroll.hasClients) _offsets[_tab] = _scroll.offset;
    final query = _queries[value] ?? '';
    setState(() {
      _tab = value;
      _filter = _filter.copyWith(query: query);
      _search.text = query;
    });
    widget.onTabChanged?.call(value);
    final target = _offsets[value] ?? 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  Future<void> _openDetail(CapabilityItem item) async {
    // A kept row lacks what the detail shows and acts on.
    if (_fromKept) return;
    var changed = false;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CapabilityDetailScreen(
          item: item,
          repository: _repo,
          readOnly: widget.readOnly,
          instanceId: widget.instanceId,
          destinationLabel: widget.destinationLabel,
          onChanged: () {
            changed = true;
            _dropCached();
          },
        ),
      ),
    );
    if (changed && mounted) _reloadAfterChange();
  }

  Future<void> _openConnector(HostedConnector connector) async {
    var changed = false;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConnectorDetailScreen(
          connector: connector,
          repository: _repo,
          readOnly: widget.readOnly,
          onChanged: () {
            changed = true;
            _dropCached();
          },
        ),
      ),
    );
    if (changed && mounted) _reloadAfterChange();
  }

  // ── Building ────────────────────────────────────────────────────────────

  /// A catalog row of a hub page: where it comes from and what it is, and
  /// the state in words at the end. The detail does the installing.
  Widget _row(CapabilityItem item) {
    final s = Strings.of(context);
    final status = capabilityRowStatus(s, item);
    // A catalog plugin card: publisher, version and tier above the text.
    final cardMeta = item.kind == CapabilityKind.plugin
        ? [
            if (item.author.isNotEmpty) item.author,
            if (item.version.isNotEmpty) s.sppVersion(item.version),
            capabilityTrustLabel(s, item.trust),
          ].join(' · ')
        : '';
    final description = item.description == 'oauth' ? '' : item.description;
    final subtitle = [
      cardMeta,
      description,
    ].where((part) => part.isNotEmpty).join('\n');
    return premium.HermesListRow(
      key: ValueKey('cph-row-${item.id}'),
      icon: capabilityKindIcon(item.kind),
      title: item.name,
      subtitle: subtitle.isEmpty ? null : subtitle,
      onTap: () => _openDetail(item),
      trailing: status == null
          ? null
          : HermesStatusText(
              label: status.label,
              tone: status.tone,
              maxLines: 1,
            ),
    );
  }

  /// Version, origin and a pending update, in that order.
  String _metaLine(Strings s, CapabilityItem item) => [
    if (item.kind == CapabilityKind.plugin && item.version.isNotEmpty)
      s.sppVersion(item.version),
    sppOriginLabel(s, item),
    if (item.updateAvailable) s.cphStatusUpdateShort,
  ].where((part) => part.isNotEmpty).join(' · ');

  /// What a tab row says under the name: a skill its description, a plugin
  /// its version and origin over the description, an MCP server how it is
  /// doing, where it points (credentials hidden) and how many tools it has.
  String _tabDescription(
    Strings s,
    CapabilityItem item,
    McpRuntimeRow? runtime,
  ) {
    final description = item.description == 'oauth' ? '' : item.description;
    switch (item.kind) {
      case CapabilityKind.skill:
        return description.isNotEmpty ? description : _metaLine(s, item);
      case CapabilityKind.plugin:
        return [
          _metaLine(s, item),
          description,
        ].where((part) => part.isNotEmpty).join('\n');
      case CapabilityKind.mcp:
        final target = item.url.isNotEmpty
            ? item.url
            : item.command.isNotEmpty
            ? item.command
            : null;
        final live = runtime == null
            ? null
            : mcpRuntimeStatusLabel(s, runtime.status);
        final count = runtime?.tools ?? item.tools.length;
        final tools = s.extensionsCenterToolCount(count);
        final state =
            live?.label ??
            (item.enabled == false ? s.cphStatusDisabled : s.cphStatusEnabled);
        return [
          tools,
          state,
          if (target != null) sppSafeTarget(target),
        ].join(' · ');
    }
  }

  /// A row of a tab: no card and no icon, the name in bold over at most two
  /// lines, and the switch in the same slot on every row of every tab.
  Widget _tabRow(CapabilityItem item, {McpRuntimeRow? runtime}) {
    final s = Strings.of(context);
    final switchable =
        item.installed && !item.stateUnknown && item.enabled != null;
    final status = switchable ? null : capabilityRowStatus(s, item);
    // A switch that cannot be used says why, on the row and to TalkBack,
    // instead of sitting grey (the owner, 7 dic).
    final why = switchable ? _switchWhy(s, item) : null;
    final label = s.sppSwitchLabel(item.name);
    return CapabilityPlainRow(
      key: ValueKey('cph-row-${item.id}'),
      title: sppRedactHostText(item.name, s),
      description: sppRedactHostText(_tabDescription(s, item, runtime), s),
      note: why,
      noteKey: ValueKey('cph-switch-why-${item.id}'),
      highlighted: _learned.contains(item.installedName),
      semanticHint: s.pghOpenDetail,
      onTap: () => _openDetail(item),
      trailing: switchable
          ? HermesRowSwitch(
              switchKey: ValueKey('spp-switch-${item.id}'),
              label: why == null ? label : '$label. $why',
              value: _isOn(item),
              enabled:
                  !widget.readOnly &&
                  !_fromKept &&
                  !_toggling.contains(_switchId(item)) &&
                  _switchable(item),
              onChanged: (value) => _toggle(item, value),
            )
          : status == null
          ? null
          : HermesStatusText(
              label: status.label,
              tone: status.tone,
              maxLines: 1,
            ),
    );
  }

  /// The rows of a hub page, grouped by kind.
  List<Widget> _groups(List<CapabilityItem> items) {
    final s = Strings.of(context);
    final out = <Widget>[];
    for (final kind in CapabilityKind.values) {
      final rows = items.where((item) => item.kind == kind).toList();
      if (rows.isEmpty) continue;
      final limit = _groupCap + (_shownRows[kind] ?? 0);
      final visible = rows.length <= limit ? rows : rows.take(limit).toList();
      final hidden = rows.length - visible.length;
      final children = <Widget>[
        for (final item in visible) _row(item),
        if (hidden > 0)
          premium.HermesListRow(
            key: ValueKey('cph-show-all-${kind.name}'),
            title: s.sppShowMore(hidden < _revealStep ? hidden : _revealStep),
            onTap: () => setState(
              () => _shownRows[kind] = (_shownRows[kind] ?? 0) + _revealStep,
            ),
          ),
      ];
      out
        ..add(
          HermesSectionHeader(
            capabilityKindGroupLabel(s, kind),
            trailing: Text(
              '${rows.length}',
              style: HermesType.caption.copyWith(
                color: Theme.of(context).hermes.textSecondary,
              ),
            ),
          ),
        )
        ..add(
          premium.HermesListSection(
            margin: EdgeInsets.zero,
            children: children,
          ),
        );
    }
    return out;
  }

  /// Plugin Hub: the curated catalog the server publishes, with the installed
  /// plugins that have a newer version first. The server offers no search,
  /// update-check or validate route for plugins: the search here is local and
  /// the update flag is the one the server last computed.
  List<Widget> _pluginHub(CapabilitiesSnapshot snapshot) {
    final s = Strings.of(context);
    final catalogPlugins = snapshot.catalog
        .where((item) => item.kind == CapabilityKind.plugin)
        .toList(growable: false);
    final intro = Padding(
      padding: const EdgeInsets.only(top: HermesSpace.x3),
      child: Text(
        s.pghHubIntro,
        key: const ValueKey('pgh-hub-intro'),
        style: HermesType.support.copyWith(
          color: Theme.of(context).hermes.textSecondary,
        ),
      ),
    );
    if (!snapshot.complete) {
      return [
        intro,
        const Padding(
          padding: EdgeInsets.only(top: HermesSpace.x8 + HermesSpace.x8),
          child: Center(
            child: ConsoleLoader.large(key: ValueKey('cph-loading-catalog')),
          ),
        ),
      ];
    }
    if (catalogPlugins.isEmpty) {
      return [
        intro,
        HermesEmptyStateView(
          key: const ValueKey('pgh-no-catalog'),
          icon: HIcons.storefront_outlined,
          title: s.pghNoCatalogTitle,
          body: s.pghNoCatalogBody,
        ),
      ];
    }
    final matching = filterCapabilities(snapshot.catalog, _filter);
    final updates = matching
        .where((item) => item.installed && item.updateAvailable)
        .toList(growable: false);
    final rest = matching
        .where((item) => !(item.installed && item.updateAvailable))
        .toList(growable: false);
    return [
      intro,
      if (updates.isNotEmpty) ...[
        HermesSectionHeader(
          s.pghUpdatesGroup,
          trailing: Text(
            '${updates.length}',
            style: HermesType.caption.copyWith(
              color: Theme.of(context).hermes.textSecondary,
            ),
          ),
        ),
        premium.HermesListSection(
          key: const ValueKey('pgh-updates'),
          margin: EdgeInsets.zero,
          children: [for (final item in updates) _row(item)],
        ),
      ],
      ..._groups(rest),
      if (matching.isEmpty)
        HermesEmptyStateView(
          key: const ValueKey('cph-empty-catalog'),
          icon: HIcons.search_off_rounded,
          title: s.cphEmptyCatalog,
          body: s.cphEmptyCatalogBody,
        ),
    ];
  }

  List<Widget> _catalog(CapabilitiesSnapshot snapshot) {
    if (_hubMode) return _pluginHub(snapshot);
    final s = Strings.of(context);
    final items = filterCapabilities(snapshot.catalog, _filter);
    final known = snapshot.catalog.map((item) => item.installId).toSet();
    final hub = _filter.kind == null || _filter.kind == CapabilityKind.skill
        ? filterCapabilities(
            _hubResults.where((item) => !known.contains(item.installId)),
            _filter.copyWith(query: ''),
          )
        : const <CapabilityItem>[];
    return [
      if (_hubFailed)
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x3),
          child: HermesInlineNotice(
            key: const ValueKey('cph-hub-failed'),
            message: s.cphHubSearchFailed,
            tone: HermesStatusTone.warn,
          ),
        ),
      ..._groups(items),
      if (hub.isNotEmpty) ...[
        HermesSectionHeader(s.cphHubResults),
        premium.HermesListSection(
          margin: EdgeInsets.zero,
          children: [for (final item in hub) _row(item)],
        ),
      ],
      // The hub is still answering: say so instead of "no results".
      if (_hubSearching)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: HermesSpace.x4),
          child: Row(
            key: const ValueKey('spp-hub-searching'),
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const ConsoleLoader.small(),
              const SizedBox(width: HermesSpace.x3),
              Flexible(
                child: Text(
                  s.sppSearchingHub,
                  style: HermesType.support.copyWith(
                    color: Theme.of(context).hermes.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      // Sources still answering: never claim that nothing matches.
      if (items.isEmpty && hub.isEmpty && _hubSearching)
        const SizedBox.shrink()
      else if (items.isEmpty && hub.isEmpty && !snapshot.complete)
        const Padding(
          padding: EdgeInsets.only(top: HermesSpace.x8 + HermesSpace.x8),
          child: Center(
            child: ConsoleLoader.large(key: ValueKey('cph-loading-catalog')),
          ),
        )
      else if (items.isEmpty && hub.isEmpty)
        HermesEmptyStateView(
          key: const ValueKey('cph-empty-catalog'),
          icon: HIcons.search_off_rounded,
          title: s.cphEmptyCatalog,
          body: s.cphEmptyCatalogBody,
        ),
    ];
  }

  /// What the tab lists: the installed skills or plugins of its kind, or the
  /// MCP servers the server has configured.
  List<CapabilityItem> _tabItems(CapabilitiesSnapshot snapshot) =>
      _tab == ExtensionsTab.mcp
      ? snapshot.mcpServers
      : snapshot.installed.where((item) => item.kind == _tab.kind).toList();

  /// The body of a tab: «N installed · M active», the status filter and one
  /// flat list. The accounts that used to follow MCP are «Conectores» now.
  List<Widget> _tabBody(CapabilitiesSnapshot snapshot) {
    final s = Strings.of(context);
    final all = _tabItems(snapshot);
    final failure = snapshot.listFailures[_tab.kind];
    final out = <Widget>[];
    if (all.isEmpty && failure != null) {
      // The list did not answer: say why and offer a retry, never «nothing
      // installed» (owner, 28 nov: «no me salen las listas»).
      out
        ..add(
          HermesEmptyStateView(
            key: ValueKey('cph-list-failed-${_tab.name}'),
            icon: HIcons.cloud_off_rounded,
            title: s.cphListFailedTitle,
            body: _errorBody(s, failure),
          ),
        )
        ..add(
          Center(
            child: TextButton(
              key: ValueKey('cph-list-retry-${_tab.name}'),
              style: TextButton.styleFrom(
                minimumSize: const Size(HermesSpace.tap, HermesSpace.tap),
              ),
              onPressed: _load,
              child: Text(s.commonRetry),
            ),
          ),
        );
    } else if (all.isEmpty && !snapshot.hasListed(_tab.kind)) {
      // The list has not answered yet: never claim it is empty.
      out.add(
        const Padding(
          padding: EdgeInsets.only(top: HermesSpace.x8 + HermesSpace.x8),
          child: Center(
            child: ConsoleLoader.large(key: ValueKey('cph-loading-installed')),
          ),
        ),
      );
    } else if (all.isEmpty) {
      out.add(
        _tab == ExtensionsTab.mcp
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(
                      left: HermesSpace.x1,
                      top: HermesSpace.x3,
                      bottom: HermesSpace.x2,
                    ),
                    child: Text(
                      s.cphNoMcpServers,
                      key: const ValueKey('cph-no-mcp'),
                      style: HermesType.support.copyWith(
                        color: Theme.of(context).hermes.textSecondary,
                      ),
                    ),
                  ),
                  if (!widget.readOnly &&
                      _repo.supports(CapabilityFeature.mcpServers) != false)
                    TextButton(
                      key: const ValueKey('spp-add-mcp-empty'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(
                          HermesSpace.tap,
                          HermesSpace.tap,
                        ),
                      ),
                      onPressed: _busy ? null : _addMcp,
                      child: Text(s.sppMenuAddMcp),
                    ),
                ],
              )
            : HermesEmptyStateView(
                key: const ValueKey('cph-empty-installed'),
                icon: HIcons.inventory_2_outlined,
                title: s.cphEmptyInstalled,
                body: s.cphEmptyInstalledBody,
              ),
      );
    } else {
      final on = all.where((item) => item.enabled != false).length;
      var items = filterCapabilities(all, _filter)
          .where(
            (item) => switch (_status) {
              _StatusFilter.all => true,
              _StatusFilter.active => item.enabled != false,
              _StatusFilter.inactive => item.enabled == false,
            },
          )
          .toList(growable: false);
      if (_tab == ExtensionsTab.skills && _learned.isNotEmpty) {
        // What was just learned leads the list, so a long list never hides it.
        items = [
          ...items.where((item) => _learned.contains(item.installedName)),
          ...items.where((item) => !_learned.contains(item.installedName)),
        ];
      }
      out
        ..add(
          Padding(
            padding: const EdgeInsets.only(
              left: HermesSpace.x1,
              top: HermesSpace.x1,
              bottom: HermesSpace.x2,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(
                s.sppInstalledSummary(all.length, on),
                key: const ValueKey('spp-installed-summary'),
                style: HermesType.support.copyWith(
                  color: Theme.of(context).hermes.textSecondary,
                ),
              ),
            ),
          ),
        )
        ..add(
          HermesSegmentedControl<_StatusFilter>(
            value: _status,
            semanticLabel: s.sppStatusFilter,
            onChanged: (value) => setState(() => _statuses[_tab] = value),
            segments: [
              HermesSegment(
                key: const ValueKey('spp-status-all'),
                value: _StatusFilter.all,
                label: s.sppFilterAll,
              ),
              HermesSegment(
                key: const ValueKey('spp-status-active'),
                value: _StatusFilter.active,
                label: s.sppFilterActive,
              ),
              HermesSegment(
                key: const ValueKey('spp-status-inactive'),
                value: _StatusFilter.inactive,
                label: s.sppFilterInactive,
              ),
            ],
          ),
        )
        ..add(const SizedBox(height: HermesSpace.x3));
      if (items.isEmpty) {
        out.add(
          HermesEmptyStateView(
            key: const ValueKey('cph-empty-installed'),
            icon: HIcons.search_off_rounded,
            title: s.cphEmptyCatalog,
            body: s.cphEmptyCatalogBody,
          ),
        );
      } else {
        final limit = _groupCap + (_shownRows[_tab.kind] ?? 0);
        final visible = items.length <= limit
            ? items
            : items.take(limit).toList();
        final hidden = items.length - visible.length;
        out.add(
          CapabilityPlainList(
            children: [
              for (final item in visible)
                _tabRow(item, runtime: snapshot.mcpRuntime[item.name]),
              if (hidden > 0)
                premium.HermesListRow(
                  key: ValueKey('cph-show-all-${_tab.kind.name}'),
                  title: s.sppShowMore(
                    hidden < _revealStep ? hidden : _revealStep,
                  ),
                  onTap: () => setState(
                    () => _shownRows[_tab.kind] =
                        (_shownRows[_tab.kind] ?? 0) + _revealStep,
                  ),
                ),
            ],
          ),
        );
      }
    }
    return out;
  }

  // ── Conectores ──────────────────────────────────────────────────────────

  ConnectorChipFilter _connChip = ConnectorChipFilter.all;
  final Map<ConnectorStatusGroup, int> _shownCards = {};
  HostedConnectFlow? _hostedFlow;
  ConnectorForges? _ownForges;

  /// The Nous apps behind the cards, by the name the cards carry.
  Map<String, HostedConnector> _hostedRows = const {};

  void _onConnectors() {
    if (mounted) setState(() {});
  }

  HostedConnectFlow get _hosted => _hostedFlow ??= HostedConnectFlow(
    repository: _repo,
    reload: () async {
      _dropCached();
      await _load();
    },
    isConnected: (slug) => hostedConnected(_snapshot?.connectors, slug),
  )..addListener(_onConnectors);

  /// The server's Git forges, read once «Conectores» is shown.
  ConnectorForges? get _forges {
    final given = widget.forges;
    if (given != null) {
      if (_ownForges == null) {
        _ownForges = given;
        given.addListener(_onConnectors);
      }
      return given;
    }
    final connection = widget.connection;
    if (connection == null || connection.sshGateway) return null;
    return _ownForges ??= ConnectorForges(
      connection: connection,
      repository: _repo,
      hub: widget.workHub,
    )..addListener(_onConnectors);
  }

  /// Desktop `deriveCards` over the Nous apps and the server's forges. The
  /// MCP servers are not cards here: they are Extensions' MCP tab, as the
  /// official app keeps MCP and Connections apart.
  List<ConnectorCard> _connectorCards(CapabilitiesSnapshot snapshot) {
    final hosted = snapshot.connectors;
    final hostedRows = hosted?.availability == ConnectorAvailability.available
        ? hosted!.connectors
        : const <HostedConnector>[];
    _hostedRows = {for (final row in hostedRows) row.slug: row};
    return deriveCards(
      hosted: [
        for (final row in hostedRows)
          HostedConnectorInput(
            slug: row.slug,
            connected: row.connected,
            enabled: row.enabled,
            connectionStatus: row.status,
            description: row.description.isEmpty ? null : row.description,
            statusReason: row.statusReason,
          ),
      ],
      local: const [],
      bundled: const [],
      forges: _forges?.forges ?? const [],
      titles: {
        ...connectorTitles,
        for (final row in hostedRows) row.slug: row.name,
      },
    );
  }

  /// What a card's tap opens (Desktop's dialog of the card).
  Future<void> _openCard(ConnectorCard card) async {
    final forge = card.forge;
    final forges = _forges;
    if (forge != null && forges != null && widget.connection != null) {
      final hostedRow = _hostedRows[card.slug];
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ConnectorForgeScreen(
            source: forge.source,
            forges: forges,
            connection: widget.connection!,
            hub: widget.workHub,
            managed: card.ways.hosted == null ? null : card,
            onManagedOpen:
                hostedRow != null &&
                    (_snapshot?.connectorPolicyReadable ?? false)
                ? () => _openConnector(hostedRow)
                : null,
            onManagedVerb: card.ways.hosted?.verb == null || widget.readOnly
                ? null
                : () => _runHostedVerb(card, card.ways.hosted!.verb!),
          ),
        ),
      );
      if (mounted) unawaited(forges.refresh());
      return;
    }
    final hostedRow = _hostedRows[card.slug];
    if (card.residency == ConnectorResidency.hosted && hostedRow != null) {
      // The member's switch and tools need `connectors.policy.get`; without
      // it the card carries its state and its verb, and no page.
      if (_snapshot?.connectorPolicyReadable ?? false) {
        await _openConnector(hostedRow);
      }
    }
  }

  Future<void> _runHostedVerb(ConnectorCard card, ConnectorVerb verb) async {
    if (_fromKept) return;
    switch (verb) {
      case ConnectorVerb.connect:
      case ConnectorVerb.reconnect:
      case ConnectorVerb.tryAgain:
        await _hosted.connect(
          context,
          slug: card.slug,
          name: card.name,
          reconnect: verb != ConnectorVerb.connect,
        );
      case ConnectorVerb.stopWaiting:
        if (_hostedFlow?.pending?.slug == card.slug) {
          await _hosted.stopWaiting();
        } else if (_hostedRows[card.slug] case final row?) {
          await _openConnector(row);
        }
      case ConnectorVerb.turnBackOn:
        if (_hostedRows[card.slug] case final row?) await _openConnector(row);
      case ConnectorVerb.authenticate:
      case ConnectorVerb.install:
      case ConnectorVerb.openLogs:
        break;
    }
  }

  /// Desktop `runVerb`.
  Future<void> _runVerb(ConnectorCard card) async {
    final verb = card.verb;
    if (verb == null) return;
    final forge = card.forge;
    if (forge != null && card.residency == ConnectorResidency.local) {
      if (verb == ConnectorVerb.connect) {
        await _forges?.connect(context, forge.source);
      }
      return;
    }
    if (card.residency == ConnectorResidency.hosted) {
      return _runHostedVerb(card, verb);
    }
    await _openCard(card);
  }

  /// A read-only connection connects nothing.
  bool _verbAllowed(ConnectorVerb? verb) => verb != null && !widget.readOnly;

  Widget _card(ConnectorCard card) {
    final s = Strings.of(context);
    final forge = card.forge;
    final Key key = card.ways.hosted != null && forge == null
        ? ValueKey('cph-account-${card.slug}')
        : ValueKey('conn-card-${card.slug}');
    return ConnectorStatusRow(
      key: ValueKey('conn-row-${card.key}'),
      cardKey: key,
      card: card,
      note: forge != null && !forge.installed
          ? s.hilCliMissing(forge.source == 'github' ? 'gh' : 'glab')
          : null,
      onOpen:
          card.residency == ConnectorResidency.hosted &&
              forge == null &&
              !(_snapshot?.connectorPolicyReadable ?? false)
          ? null
          : () => _openCard(card),
      // A kept Nous app (no read of this opening yet) is painted, not acted
      // on; the server's forges are read live.
      onVerb:
          _verbAllowed(card.verb) &&
              !(_fromKept && card.residency == ConnectorResidency.hosted)
          ? () => _runVerb(card)
          : null,
      busy:
          _hostedFlow?.busySlug == card.slug ||
          (forge != null && (_forges?.busy ?? false)),
    );
  }

  /// Desktop `HostedNotice` and the hosted failure banner, plus what this
  /// server says about Nous apps it does not offer.
  Widget? _hostedNotice(CapabilitiesSnapshot snapshot) {
    final s = Strings.of(context);
    if (!snapshot.complete) return null;
    if (_connectorsRefreshFailed && !snapshot.connectorsFailed) {
      return HermesInlineNotice(
        key: const ValueKey('cph-accounts-stale'),
        tone: HermesStatusTone.warn,
        icon: HIcons.error_outline_rounded,
        message: s.projectsCenterStaleView(s.connHostedFailedTitle),
        actionLabel: s.commonRetry,
        onAction: _load,
      );
    }
    if (snapshot.connectorsFailed) {
      return HermesInlineNotice(
        key: const ValueKey('cph-accounts-note'),
        tone: HermesStatusTone.error,
        icon: HIcons.error_outline_rounded,
        message: '${s.connHostedFailedTitle} ${s.connHostedFailedBody}',
        actionLabel: s.commonRetry,
        onAction: _load,
      );
    }
    final connection = widget.connection;
    return switch (snapshot.connectors?.availability) {
      ConnectorAvailability.signedOut => HermesInlineNotice(
        key: const ValueKey('cph-accounts-note'),
        message: s.connSignInLine,
        actionLabel: connection == null ? null : s.connSignIn,
        onAction: connection == null
            ? null
            : () async {
                await Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => NousAccountScreen(connection: connection),
                  ),
                );
                if (mounted) _reloadAfterChange();
              },
      ),
      ConnectorAvailability.unavailable => HermesInlineNotice(
        key: const ValueKey('cph-accounts-note'),
        message: s.connManagedUnavailable,
      ),
      null || ConnectorAvailability.unsupported => HermesInlineNotice(
        key: const ValueKey('cph-accounts-note'),
        message: s.cphConnectorsUnsupported,
      ),
      ConnectorAvailability.available => null,
    };
  }

  /// A connect waiting for the browser (moved from «Apps y servicios»).
  Widget? _pendingConnect() {
    final pending = _hostedFlow?.pending;
    if (pending == null) return null;
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Container(
      key: const ValueKey('conn-pending'),
      margin: const EdgeInsets.only(top: HermesSpace.x2),
      padding: const EdgeInsets.all(HermesSpace.x3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(HermesRadius.card),
        border: Border.all(color: colors.warning.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${pending.name} · ${s.connReasonFinishSignIn}'),
          Wrap(
            spacing: HermesSpace.x2,
            children: [
              if (pending.url != null)
                TextButton(
                  onPressed: () => openWorkWebPage(pending.url.toString()),
                  child: Text(s.hilOpenInBrowser),
                ),
              TextButton(
                key: const ValueKey('conn-pending-done'),
                onPressed: () => _hosted.finishedInBrowser(context),
                child: Text(s.hilDoneInBrowser),
              ),
              TextButton(
                key: const ValueKey('conn-pending-stop'),
                onPressed: _hosted.stopWaiting,
                child: Text(s.connVerbStopWaiting),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// «Conectores» (aprobado/v2/02): the chips, then one list grouped by
  /// state («NECESITAN ATENCIÓN», «CONECTADOS», «DISPONIBLES»). Nothing
  /// else: no coding agents (owner, 29 nov) and no messaging row (it lives
  /// in Ajustes, `settings_screen.dart`).
  List<Widget> _connectorsBody(CapabilitiesSnapshot snapshot) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final cards = _connectorCards(snapshot);
    final matches = [
      for (final card in cards)
        if (cardMatchesQuery(card, _filter.query)) card,
    ];
    final shown = [
      for (final card in matches)
        if (connectorChipMatches(_connChip, card)) card,
    ];
    final out = <Widget>[];
    final chips = [
      for (final filter in ConnectorChipFilter.values)
        if (filter == ConnectorChipFilter.all ||
            filter == _connChip ||
            cards.any((card) => connectorChipMatches(filter, card)))
          filter,
    ];
    if (cards.isNotEmpty && chips.length > 1) {
      out.add(
        Padding(
          padding: const EdgeInsets.only(bottom: HermesSpace.x1),
          child: WorkChips<ConnectorChipFilter>(
            key: const ValueKey('conn-segments'),
            selected: _connChip,
            onSelected: (filter) => setState(() => _connChip = filter),
            chips: [
              for (final filter in chips)
                WorkChip(
                  key: ValueKey('conn-seg-${filter.name}'),
                  value: filter,
                  label: connectorChipLabel(s, filter),
                ),
            ],
          ),
        ),
      );
    }
    final notice = _hostedNotice(snapshot);
    if (notice != null) {
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x2),
          child: notice,
        ),
      );
    }
    final pending = _pendingConnect();
    if (pending != null) out.add(pending);

    if (cards.isEmpty && !snapshot.complete) {
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: HermesSpace.x8 + HermesSpace.x8),
          child: Center(
            child: Semantics(
              label: s.connLoading,
              child: const ConsoleLoader.large(
                key: ValueKey('cph-loading-installed'),
              ),
            ),
          ),
        ),
      );
    } else if (cards.isEmpty) {
      out.add(
        HermesEmptyStateView(
          key: const ValueKey('conn-empty'),
          icon: HIcons.hub_outlined,
          title: s.connEmptyTitle,
        ),
      );
    } else if (shown.isEmpty && matches.isNotEmpty) {
      // The chip hides every match: say where they are.
      out.add(
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              s.connMatchesElsewhere(matches.length),
              key: const ValueKey('conn-matches-elsewhere'),
              style: HermesType.support.copyWith(color: colors.textTertiary),
            ),
            TextButton(
              key: const ValueKey('conn-show-all'),
              onPressed: () =>
                  setState(() => _connChip = ConnectorChipFilter.all),
              child: Text(s.connShowAllMatches),
            ),
          ],
        ),
      );
    } else if (shown.isEmpty) {
      out
        ..add(
          HermesEmptyStateView(
            key: const ValueKey('conn-no-match'),
            icon: HIcons.search_off_rounded,
            title: s.connNoMatchTitle,
            body: s.connNoMatchBody,
          ),
        )
        ..add(
          Center(
            child: TextButton(
              key: const ValueKey('conn-clear-search'),
              onPressed: () {
                _search.clear();
                _onQuery('');
                setState(() => _connChip = ConnectorChipFilter.all);
              },
              child: Text(s.connClearSearch),
            ),
          ),
        );
    } else {
      for (final (group, list) in groupConnectorsByStatus(shown)) {
        final limit = _groupCap + (_shownCards[group] ?? 0);
        final visible = list.length <= limit ? list : list.take(limit);
        final hidden = list.length - visible.length;
        out
          ..add(
            HermesSectionHeader(
              connectorStatusGroupTitle(s, group),
              key: ValueKey('conn-group-${group.name}'),
            ),
          )
          ..add(
            HermesListGroup(
              key: ValueKey('conn-list-${group.name}'),
              children: [
                for (final card in visible) _card(card),
                if (hidden > 0)
                  HermesListRow(
                    key: ValueKey('conn-show-more-${group.name}'),
                    title: s.sppShowMore(
                      hidden < _revealStep ? hidden : _revealStep,
                    ),
                    onTap: () => setState(
                      () => _shownCards[group] =
                          (_shownCards[group] ?? 0) + _revealStep,
                    ),
                  ),
              ],
            ),
          );
      }
    }
    return out;
  }

  String _errorBody(Strings s, Object error) =>
      switch (capabilityFailureKindOf(error)) {
        CapabilityFailureKind.forbidden => s.cphErrorForbidden,
        CapabilityFailureKind.unsupported => s.cphErrorUnsupported,
        CapabilityFailureKind.invalidResponse => s.cphErrorInvalid,
        // The server's own words (e.g. «Profile 'x' does not exist.»).
        CapabilityFailureKind.rejected
            when error is CapabilityFailure && error.detail.isNotEmpty =>
          s.cphErrorRejected(sppRedactHostText(error.detail, s)),
        _ => s.cphErrorOffline,
      };

  /// What the title says: the three tabs are «Extensions»; a hub page is
  /// named after what it browses.
  String _title(Strings s) {
    if (widget.connectorsOnly) return s.connTitle;
    if (!_isHub) return s.extensionsCenterTitle;
    return switch (widget.initialKind) {
      CapabilityKind.skill => s.exuHubSkillTitle,
      CapabilityKind.plugin => s.pghHubTitle,
      CapabilityKind.mcp => s.extensionsCenterMcpCatalogTitle,
      null => s.cphTitle,
    };
  }

  String _searchHint(Strings s) => widget.connectorsOnly
      // Desktop: «Buscar entre N apps».
      ? s.connSearchApps(
          _snapshot == null ? 0 : _connectorCards(_snapshot!).length,
        )
      : _isHub
      ? s.cphSearchHint
      : switch (_tab) {
          ExtensionsTab.skills => s.exuSearchSkills,
          ExtensionsTab.plugins => s.exuSearchPlugins,
          ExtensionsTab.mcp => s.exuSearchMcp,
        };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final snapshot = _snapshot;
    final filtersActive = _filter.kind != null || _filter.trust != null;
    final addActions = _isHub || widget.connectorsOnly
        ? const <HermesAction<_AddAction>>[]
        : _addActions();

    final header = <Widget>[
      // «Conectores»: Desktop's profile picker over the search.
      if (widget.connectorsOnly && widget.scopeSelector != null) ...[
        widget.scopeSelector!,
        const SizedBox(height: HermesSpace.x2),
      ],
      if (!_isHub && !widget.connectorsOnly) ...[
        HermesSegmentedControl<ExtensionsTab>(
          value: _tab,
          semanticLabel: s.exuTabsLabel,
          onChanged: _selectTab,
          segments: [
            HermesSegment(
              key: const ValueKey('exu-tab-skills'),
              value: ExtensionsTab.skills,
              label: s.cphKindSkills,
            ),
            HermesSegment(
              key: const ValueKey('exu-tab-plugins'),
              value: ExtensionsTab.plugins,
              label: s.cphKindPlugins,
            ),
            HermesSegment(
              key: const ValueKey('exu-tab-mcp'),
              value: ExtensionsTab.mcp,
              label: s.navMcp,
            ),
          ],
        ),
        const SizedBox(height: HermesSpace.x3),
      ],
      Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('cph-search'),
              controller: _search,
              onChanged: _onQuery,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: _searchHint(s),
                prefixIcon: const Icon(HIcons.search_rounded, size: 20),
                filled: true,
                fillColor: Theme.of(
                  context,
                ).hermes.surfaceVariant.withValues(alpha: .6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(HermesRadius.control),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (_isHub) ...[
            const SizedBox(width: HermesSpace.x1),
            IconButton(
              key: _filterKey,
              tooltip: s.cphFilter,
              isSelected: filtersActive,
              constraints: const BoxConstraints(
                minWidth: HermesSpace.tap,
                minHeight: HermesSpace.tap,
              ),
              icon: Badge(
                isLabelVisible: filtersActive,
                smallSize: 7,
                child: const Icon(HIcons.tune_rounded),
              ),
              onPressed: _openFilter,
            ),
          ] else if (addActions.isNotEmpty) ...[
            const SizedBox(width: HermesSpace.x1),
            KeyedSubtree(
              key: _addKey,
              child: IconButton(
                key: const ValueKey('exu-add'),
                tooltip: s.exuAddTooltip,
                constraints: const BoxConstraints(
                  minWidth: HermesSpace.tap,
                  minHeight: HermesSpace.tap,
                ),
                icon: const Icon(HIcons.add_rounded),
                onPressed: _busy ? null : _openAdd,
              ),
            ),
          ],
        ],
      ),
      if (widget.readOnly) ...[
        const SizedBox(height: HermesSpace.x3),
        HermesInlineNotice(
          key: const ValueKey('cph-readonly'),
          icon: HIcons.lock_outline_rounded,
          message: s.cphReadOnly,
        ),
      ],
      // The slot stays once content shows, so the list never jumps when the
      // last source answers and the line goes away.
      if (snapshot != null) ...[
        const SizedBox(height: HermesSpace.x3),
        SizedBox(
          height: 2,
          child: !snapshot.complete || _revalidating
              ? const LinearProgressIndicator(
                  key: ValueKey('cph-loading-more'),
                  minHeight: 2,
                )
              : null,
        ),
      ],
      if (snapshot?.partial ?? false) ...[
        const SizedBox(height: HermesSpace.x3),
        HermesInlineNotice(
          key: const ValueKey('cph-partial'),
          tone: HermesStatusTone.warn,
          icon: HIcons.warning_amber_rounded,
          message: s.cphPartial,
          actionLabel: s.commonRetry,
          onAction: _load,
        ),
      ],
      // A refresh failed after a read of this opening: the rows stay.
      if (snapshot != null &&
          _refreshFailure != null &&
          !widget.connectorsOnly) ...[
        const SizedBox(height: HermesSpace.x3),
        HermesInlineNotice(
          key: const ValueKey('cph-stale'),
          tone: HermesStatusTone.warn,
          icon: HIcons.error_outline_rounded,
          message: s.projectsCenterStaleView(_errorBody(s, _refreshFailure!)),
          actionLabel: s.commonRetry,
          onAction: _load,
        ),
      ],
    ];

    final List<Widget> body;
    if (_loading) {
      body = const [
        Padding(
          padding: EdgeInsets.only(top: HermesSpace.x8 + HermesSpace.x8),
          child: Center(
            child: ConsoleLoader.large(key: ValueKey('cph-loading')),
          ),
        ),
      ];
    } else if (snapshot == null) {
      body = [
        HermesEmptyStateView(
          key: const ValueKey('cph-error'),
          icon: HIcons.cloud_off_rounded,
          title: s.cphErrorTitle,
          body: _errorBody(s, _error ?? const Object()),
        ),
        Center(
          child: TextButton(
            key: const ValueKey('cph-retry'),
            style: TextButton.styleFrom(
              minimumSize: const Size(HermesSpace.tap, HermesSpace.tap),
            ),
            onPressed: _load,
            child: Text(s.commonRetry),
          ),
        ),
      ];
    } else {
      body = widget.connectorsOnly
          ? _connectorsBody(snapshot)
          : _isHub
          ? _catalog(snapshot)
          : _tabBody(snapshot);
    }

    // The ⋯ exists only when it would have something in it.
    final hasMore =
        !_isHub &&
        !widget.connectorsOnly &&
        (widget.toolsBuilder != null || widget.serverBuilder != null);

    return HermesPage(
      listKey: const ValueKey('cph-list'),
      controller: _scroll,
      title: _title(s),
      onRefresh: snapshot == null ? null : _load,
      actions: [
        if (hasMore)
          IconButton(
            key: _moreKey,
            tooltip: s.cphMore,
            icon: const Icon(HIcons.more_vert_rounded),
            onPressed: _openMore,
          ),
      ],
      children: [...header, ...body],
    );
  }
}

String _installFailureText(Strings s, Object error) {
  if (error is DesktopControlFailure) {
    return switch (error.kind) {
      DesktopControlFailureKind.unsupported =>
        s.extensionsCenterMutationFailureUnsupported,
      DesktopControlFailureKind.forbidden =>
        s.extensionsCenterMutationFailureForbidden,
      DesktopControlFailureKind.invalidResponse =>
        s.extensionsCenterMutationFailureInvalidResponse,
      DesktopControlFailureKind.unavailable =>
        s.extensionsCenterMutationFailureUnavailable,
      DesktopControlFailureKind.rejected =>
        s.extensionsCenterMutationFailureRejected,
    };
  }
  return s.extensionsCenterMutationFailureUnknown;
}
