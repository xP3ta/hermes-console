// What Extensions and «Conectores» keep on the phone of their last read
// ([ScreenSnapshots]), so their first open after a relaunch paints it and
// reads behind (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no las
// cargas esas»). An allowlist of what the rows and cards paint, nothing
// else: never the catalog (11 MB of JSON on the owner's server), never an
// MCP server's command, arguments, URL, environment or headers, never an
// account's connection ids. Desktop seeds its local servers the same way,
// with their name and switch only
// (apps/desktop/src/app/capabilities/connectors/data/persist.ts:265-268).
library;

import 'dart:convert';

import '../../l10n/app_localizations.dart' show Strings;
import '../services/screen_snapshots.dart';
import 'capabilities_screen.dart' show CapabilitiesSnapshot;
import 'capability_models.dart';
import 'mcp_runtime_status.dart';
import 'spp_safety.dart' show sppRedactHostText;

/// The three tabs of Extensions: their installed rows, MCP's live state.
const keptExtensions = ScreenSnapshotKind<CapabilitiesSnapshot>(
  'extensions',
  encode: _encodeExtensions,
  decode: _decodeExtensions,
);

/// «Conectores»: the Nous apps' cards and what the page says about them.
const keptConnectors = ScreenSnapshotKind<CapabilitiesSnapshot>(
  'connectors',
  encode: _encodeConnectors,
  decode: _decodeConnectors,
);

/// What one kept Extensions read may weigh, below the store's own cap
/// (the envelope adds a few hundred bytes): past it the descriptions are
/// cut shorter, so a long list still opens at once.
const int _extensionsBudget = 240 * 1024;

/// A row shows at most two lines of its description
/// (`capability_plain_rows.dart`); then shorter, then none.
const List<int> _descriptionCuts = [200, 80, 0];

/// [snapshot] as the phone keeps it: the free text the server wrote about
/// a row or an app with its host paths and tokens hidden, as the rows paint
/// it ([sppRedactHostText]). Names stay: they are what rows are known by.
CapabilitiesSnapshot keptFormOf(CapabilitiesSnapshot snapshot, Strings s) {
  String clean(String text) => text.isEmpty ? text : sppRedactHostText(text, s);
  List<CapabilityItem> rows(List<CapabilityItem> items) => [
    for (final item in items)
      item.copyWith(description: clean(item.description)),
  ];
  final hosted = snapshot.connectors;
  return CapabilitiesSnapshot(
    installed: rows(snapshot.installed),
    mcpServers: rows(snapshot.mcpServers),
    mcpRuntime: snapshot.mcpRuntime,
    skillsUpdatable: snapshot.skillsUpdatable,
    connectors: hosted == null
        ? null
        : HostedConnectorsSnapshot(
            availability: hosted.availability,
            connectors: [
              for (final app in hosted.connectors)
                HostedConnector(
                  slug: app.slug,
                  name: app.name,
                  description: clean(app.description),
                  connected: app.connected,
                  enabled: app.enabled,
                  status: app.status,
                  statusReason: clean(app.statusReason),
                ),
            ],
          ),
  );
}

/// Where a row comes from is painted only as a plain word (`sppOriginWord`):
/// a path or an address there is never kept.
final RegExp _plainWord = RegExp(r'^[a-z][a-z0-9_-]{0,23}$');

String _cut(String text, int max) {
  if (text.length <= max) return text;
  if (max == 0) return '';
  return '${text.substring(0, max)}…';
}

// Short keys: hundreds of skills must fit. k kind, id, n name, d
// description, in installed name (when not the name), ik installed key,
// i installed, e enabled (absent = unknown), su state unknown, u update
// available, v version, o origin, p provenance, t MCP tool names.
Map<String, Object?> _item(CapabilityItem item, int cut) => {
  'k': item.kind.name,
  'id': item.id,
  'n': item.name,
  if (item.description.isNotEmpty && cut > 0) 'd': _cut(item.description, cut),
  if (item.installedName != item.name) 'in': item.installedName,
  if (item.installedKey.isNotEmpty) 'ik': item.installedKey,
  if (item.installed) 'i': true,
  if (item.enabled != null) 'e': item.enabled,
  if (item.stateUnknown) 'su': true,
  if (item.updateAvailable) 'u': true,
  if (item.version.isNotEmpty) 'v': item.version,
  if (_plainWord.hasMatch(item.origin.toLowerCase())) 'o': item.origin,
  if (_plainWord.hasMatch(item.provenance.toLowerCase())) 'p': item.provenance,
  // An MCP row counts its tools when the live state has not said, and the
  // search finds a server by them (names of tools, nothing else).
  if (item.kind == CapabilityKind.mcp && item.tools.isNotEmpty) 't': item.tools,
};

CapabilityItem? _itemOf(Object? json) {
  if (json is! Map) return null;
  final kind = CapabilityKind.values.asNameMap()[json['k']];
  final id = json['id'];
  final name = json['n'];
  if (kind == null || id is! String || name is! String) return null;
  String text(String key) => json[key] is String ? json[key] as String : '';
  final installedName = json['in'];
  final enabled = json['e'];
  final tools = json['t'];
  return CapabilityItem(
    kind: kind,
    id: id,
    name: name,
    description: text('d'),
    installedName: installedName is String ? installedName : name,
    installedKey: text('ik'),
    installed: json['i'] == true,
    enabled: enabled is bool ? enabled : null,
    stateUnknown: json['su'] == true,
    updateAvailable: json['u'] == true,
    version: text('v'),
    origin: text('o'),
    provenance: text('p'),
    tools: tools is List
        ? tools.whereType<String>().toList(growable: false)
        : const [],
  );
}

Object? _encodeExtensions(CapabilitiesSnapshot snapshot) {
  Map<String, Object?> build(int cut) => {
    'installed': [for (final item in snapshot.installed) _item(item, cut)],
    'mcp': [for (final item in snapshot.mcpServers) _item(item, cut)],
    'runtime': [
      for (final row in snapshot.mcpRuntime.values)
        {'n': row.name, 's': row.status.name, 't': row.tools},
    ],
    if (snapshot.skillsUpdatable) 'updatable': true,
  };
  Map<String, Object?>? out;
  for (final cut in _descriptionCuts) {
    out = build(cut);
    if (utf8.encode(jsonEncode(out)).length <= _extensionsBudget) return out;
  }
  // Too many rows even without descriptions: the store refuses it.
  return out;
}

CapabilitiesSnapshot? _decodeExtensions(Object? json) {
  if (json is! Map) return null;
  final installed = json['installed'];
  final mcp = json['mcp'];
  final runtime = json['runtime'];
  if (installed is! List || mcp is! List) return null;
  return CapabilitiesSnapshot(
    installed: [for (final row in installed) ?_itemOf(row)],
    mcpServers: [for (final row in mcp) ?_itemOf(row)],
    mcpRuntime: {
      if (runtime is List)
        for (final row in runtime)
          if (row is Map && row['n'] is String)
            row['n'] as String: McpRuntimeRow(
              name: row['n'] as String,
              status: McpRuntimeStatus.parse(row['s']),
              tools: row['t'] is int ? row['t'] as int : 0,
            ),
    },
    skillsUpdatable: json['updatable'] == true,
    // Every tab's list is in (nothing goes back to a spinner); the catalog
    // never is, so any answer that has the three lists replaces this one.
  );
}

/// A card's words: the app, its state and the server's reason when it gave
/// one (painted on the card; it is the server's text about the app, as
/// shown). Not the category (unused by the cards) nor the account's
/// connection ids (what a disconnect addresses, never painted).
Object? _encodeConnectors(CapabilitiesSnapshot snapshot) {
  final hosted = snapshot.connectors;
  return {
    'availability': hosted?.availability.name,
    'apps': [
      for (final app in hosted?.connectors ?? const <HostedConnector>[])
        {
          'slug': app.slug,
          'name': app.name,
          if (app.description.isNotEmpty)
            'description': _cut(app.description, 200),
          'connected': app.connected,
          'enabled': app.enabled,
          if (app.status.isNotEmpty) 'status': app.status,
          if (app.statusReason.isNotEmpty) 'reason': app.statusReason,
        },
    ],
  };
}

CapabilitiesSnapshot? _decodeConnectors(Object? json) {
  if (json is! Map) return null;
  final apps = json['apps'];
  if (apps is! List) return null;
  final availability = ConnectorAvailability.values
      .asNameMap()[json['availability']];
  String text(Map row, String key) =>
      row[key] is String ? row[key] as String : '';
  return CapabilitiesSnapshot(
    connectors: availability == null
        ? null
        : HostedConnectorsSnapshot(
            availability: availability,
            connectors: [
              for (final row in apps)
                if (row is Map &&
                    row['slug'] is String &&
                    row['name'] is String)
                  HostedConnector(
                    slug: row['slug'] as String,
                    name: row['name'] as String,
                    description: text(row, 'description'),
                    connected: row['connected'] == true,
                    enabled: row['enabled'] != false,
                    status: text(row, 'status'),
                    statusReason: text(row, 'reason'),
                  ),
            ],
          ),
  );
}
