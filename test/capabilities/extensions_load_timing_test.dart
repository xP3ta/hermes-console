// Medición del trabajo de la app en Extensiones (queja de el propietario, 7 dic): lo
// que cuesta en CPU decodificar, convertir y fusionar lo que manda el
// servidor y pintar la pestaña Plugins. No simula la espera del servidor:
// esa se midió con el código real del servidor (ver el informe) y en el
// móvil la da `[extensiones]` en logcat (CapabilitiesSnapshot.readTimingLog).
//
// Con EXT_PAYLOADS=<dir> usa las respuestas reales guardadas fuera del repo
// (catalog.json, hub.json, plugins_manage.json, skills.json, official.json,
// mcp_catalog.json, mcp_servers.json). Sin ella, datos sintéticos del tamaño
// de los reales: 71 filas de plugins con sus claves reales y un catálogo de
// 2917 entradas de unos 11 MB, como el que sirve el servidor.
//
// Imprime líneas `MEDIDA`; solo comprueba que todo se convierte.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/capabilities/capability_models.dart';

import '../support/inter_font.dart';
import 'capabilities_fakes.dart';

/// Real `name|key|source|status` of the 71 plugins of the owner's server.
const _real = <String>[
  'browser-browser-use|browser/browser_use|bundled|enabled',
  'browser-browserbase|browser/browserbase|bundled|enabled',
  'browser-firecrawl|browser/firecrawl|bundled|enabled',
  'chronos|cron_providers/chronos|bundled|not enabled',
  'basic|dashboard_auth/basic|bundled|enabled',
  'drain|dashboard_auth/drain|bundled|enabled',
  'nous|dashboard_auth/nous|bundled|enabled',
  'self-hosted|dashboard_auth/self_hosted|bundled|enabled',
  'session-token|dashboard_auth/session_token|bundled|enabled',
  'default|delegation/default|bundled|enabled',
  'disk-cleanup|disk-cleanup|bundled|not enabled',
  'deepinfra|image_gen/deepinfra|bundled|enabled',
  'fal|image_gen/fal|bundled|enabled',
  'krea|image_gen/krea|bundled|enabled',
  'meta-ai-image-gen|image_gen/meta-ai|bundled|enabled',
  'openai|image_gen/openai|bundled|enabled',
  'openai-codex|image_gen/openai-codex|bundled|enabled',
  'openrouter|image_gen/openrouter|bundled|enabled',
  'xai|image_gen/xai|bundled|enabled',
  'a2a-platform|platforms/a2a|bundled|enabled',
  'bluebubbles-platform|platforms/bluebubbles|bundled|enabled',
  'buzz-platform|platforms/buzz|bundled|enabled',
  'discord-platform|platforms/discord|bundled|enabled',
  'email-platform|platforms/email|bundled|enabled',
  'google_chat-platform|platforms/google_chat|bundled|enabled',
  'irc-platform|platforms/irc|bundled|enabled',
  'line-platform|platforms/line|bundled|enabled',
  'matrix-platform|platforms/matrix|bundled|enabled',
  'mattermost-platform|platforms/mattermost|bundled|enabled',
  'ntfy-platform|platforms/ntfy|bundled|enabled',
  'photon-platform|platforms/photon|bundled|enabled',
  'raft-platform|platforms/raft|bundled|enabled',
  'signal-platform|platforms/signal|bundled|enabled',
  'simplex-platform|platforms/simplex|bundled|enabled',
  'slack-platform|platforms/slack|bundled|enabled',
  'sms-platform|platforms/sms|bundled|enabled',
  'teams-platform|platforms/teams|bundled|enabled',
  'telegram-platform|platforms/telegram|bundled|enabled',
  'whatsapp-platform|platforms/whatsapp|bundled|enabled',
  'whatsapp_cloud-platform|platforms/whatsapp_cloud|bundled|enabled',
  'security-guidance|security-guidance|bundled|not enabled',
  'deepinfra|video_gen/deepinfra|bundled|enabled',
  'fal|video_gen/fal|bundled|enabled',
  'openrouter|video_gen/openrouter|bundled|enabled',
  'xai|video_gen/xai|bundled|enabled',
  'web-brave-free|web/brave_free|bundled|enabled',
  'web-ddgs|web/ddgs|bundled|enabled',
  'web-exa|web/exa|bundled|enabled',
  'web-firecrawl|web/firecrawl|bundled|enabled',
  'web-keenable|web/keenable|bundled|enabled',
  'web-openai-native|web/openai_native|bundled|enabled',
  'web-parallel|web/parallel|bundled|enabled',
  'web-perplexity|web/perplexity|bundled|enabled',
  'web-searxng|web/searxng|bundled|enabled',
  'web-tavily|web/tavily|bundled|enabled',
  'web-xai|web/xai|bundled|enabled',
  'blender|blender|git|enabled',
  'claude-subscription-directsdk-experimental|claude-subscription-directsdk-experimental|git|enabled',
  'console-agents|console-agents|git|enabled',
  'herdr-agent-state|herdr-agent-state|user|enabled',
  'hermes-console-push|hermes-console-push|user|enabled',
  'hermes-jev-shadow|hermes-jev-shadow|user|enabled',
  'hermes-security|hermes-security|git|enabled',
  'homeassistant|homeassistant|git|enabled',
  'laya|laya|user|enabled',
  'laya-shadow|laya-shadow|user|enabled',
  'meshy|meshy|git|enabled',
  'obsidian|obsidian|git|enabled',
  'omh|omh|user|enabled',
  'rea|rea|git|enabled',
  'superpowers|superpowers|user|enabled',
];

const _inCatalog = {
  'blender',
  'chronos',
  'obsidian',
  'omh',
  'hermes-security',
  'meshy',
  'homeassistant',
  'rea',
};

String _pad(int n) => List.filled(n, 'x').join();

/// One `plugins.manage` list row with the fields the real one carries.
Map<String, dynamic> _rpcRow(String spec) {
  final [name, key, source, status] = spec.split('|');
  return {
    'name': name,
    'key': key,
    'version': '1.0.0',
    'description': 'Plugin $name: ${_pad(140)}',
    'source': source,
    'status': status,
    'portable': false,
    'install_dir': '/home/u/.hermes/hermes-agent/plugins/$key',
    'has_desktop_half': false,
    'settings_schema': [
      for (var i = 0; i < 4; i++)
        {
          'key': 'opt_$i',
          'type': 'string',
          'label': 'Option $i',
          'help': _pad(120),
          'value': '',
        },
    ],
    'servers': [
      {'name': '$name-srv', 'title': name, 'transport': 'stdio'},
    ],
    'tools': [for (var i = 0; i < 6; i++) '${name}_tool_$i'],
    if (_inCatalog.contains(name)) 'catalog_name': name,
  };
}

Map<String, dynamic> _hubRow(String spec) {
  final [name, _, source, status] = spec.split('|');
  return {
    'name': name,
    'version': '1.0.0',
    'description': 'Plugin $name',
    'source': source,
    'runtime_status': status == 'enabled' ? 'enabled' : 'inactive',
    'path': '/p/$name',
    'can_remove': source != 'bundled',
  };
}

/// A catalog entry about the size of a real one (5.9 MB / 2917).
Map<String, dynamic> _catalogEntry(int i) {
  final name = i < _inCatalog.length
      ? _inCatalog.elementAt(i)
      : 'catalog-plugin-$i';
  return {
    'name': name,
    'title': name,
    'repo': 'https://github.com/example/$name',
    'sha': 'a' * 40,
    'description': _pad(900),
    'tier': i.isEven ? 'official' : 'community',
    'maintainer': 'Example',
    'version': '1.0.0',
    'installed': _inCatalog.contains(name),
    'runtime_status': _inCatalog.contains(name) ? 'enabled' : null,
    'capabilities': {
      'provides_tools': ['${name}_a', '${name}_b'],
      'requires_env': ['KEY_$i'],
      'hooks': ['pre_tool_call'],
    },
    'capability_summary': _pad(300),
    'known_issues': [_pad(200)],
  };
}

/// A catalog about the size the real server sends (11 MB / 2917 entries).
Map<String, dynamic> _bigCatalogEntry(int i) {
  final entry = _catalogEntry(i);
  entry['description'] = _pad(2600);
  entry['capability_summary'] = _pad(600);
  return entry;
}

/// The bodies of every read, as JSON text, real when EXT_PAYLOADS is set.
Map<String, String> _bodies() {
  final dir = Platform.environment['EXT_PAYLOADS'];
  if (dir != null && dir.isNotEmpty) {
    String read(String name) => File('$dir/$name.json').readAsStringSync();
    return {
      'skills': read('skills'),
      'skills/hub/official': read('official'),
      'dashboard/plugins/catalog': read('catalog'),
      'dashboard/plugins/hub': read('hub'),
      'mcp/catalog': read('mcp_catalog'),
      'mcp/servers': read('mcp_servers'),
      'plugins.manage': read('plugins_manage'),
    };
  }
  final base = populatedServer().gets;
  return {
    'skills': jsonEncode({'data': base['skills']}),
    'skills/hub/official': jsonEncode(base['skills/hub/official']),
    'dashboard/plugins/catalog': jsonEncode({
      'entries': [for (var i = 0; i < 2917; i++) _bigCatalogEntry(i)],
      'removed': <Object>[],
    }),
    'dashboard/plugins/hub': jsonEncode({
      'plugins': _real.map(_hubRow).toList(),
    }),
    'mcp/catalog': jsonEncode(base['mcp/catalog']),
    'mcp/servers': jsonEncode(base['mcp/servers']),
    'plugins.manage': jsonEncode({'plugins': _real.map(_rpcRow).toList()}),
  };
}

int _us(void Function() run) {
  final watch = Stopwatch()..start();
  run();
  return watch.elapsedMicroseconds;
}

void main() {
  setUpAll(loadInterFont);

  late final Map<String, String> bodies = _bodies();
  late final Map<String, Map<String, dynamic>> decoded = {
    for (final entry in bodies.entries)
      entry.key: jsonDecode(entry.value) as Map<String, dynamic>,
  };

  CapabilitiesRepository repo() {
    final rest = ScriptedRest();
    for (final entry in decoded.entries) {
      if (entry.key == 'plugins.manage') continue;
      rest.gets[entry.key] = entry.value;
    }
    return CapabilitiesRepository(
      rest: rest,
      rpc: (method, params) async => switch (method) {
        'plugins.manage' => decoded['plugins.manage']!,
        'mcp.servers.status' => {'servers': <Object>[]},
        'tools.list' => {'toolsets': <Object>[]},
        _ => <String, dynamic>{},
      },
    );
  }

  test('MEDIDA CPU: decodificar y convertir cada respuesta', () async {
    final source = (Platform.environment['EXT_PAYLOADS'] ?? '').isEmpty
        ? 'sinteticas'
        : 'reales';
    final parts = <String>[];
    for (final entry in bodies.entries) {
      final decode = _us(() => jsonDecode(entry.value));
      parts.add('${entry.key}:bytes=${entry.value.length},decode_us=$decode');
    }
    final catalog = decoded['dashboard/plugins/catalog']!;
    late List<CapabilityItem> items;
    final parse = _us(() {
      items = (catalog['entries'] as List)
          .cast<Map<String, dynamic>>()
          .map(CapabilityItem.catalogPlugin)
          .whereType<CapabilityItem>()
          .toList();
    });
    final rows = _us(
      () => (decoded['plugins.manage']!['plugins'] as List)
          .cast<Map<String, dynamic>>()
          .map(InstalledPluginRow.tryParse)
          .toList(),
    );
    final previous = CapabilitiesSnapshot.readTimingLog;
    CapabilitiesSnapshot.readTimingLog = (_) {};
    addTearDown(() => CapabilitiesSnapshot.readTimingLog = previous);
    final watch = Stopwatch()..start();
    final snapshot = await CapabilitiesSnapshot.load(repo());
    final load = watch.elapsedMicroseconds;
    // ignore: avoid_print
    print(
      'MEDIDA cpu respuestas=$source ${parts.join(' ')} | '
      'catalogo_a_items_us=$parse (${items.length}) '
      'plugins_manage_a_filas_us=$rows | '
      'load_sin_espera_us=$load '
      'plugins=${snapshot.installed.where((i) => i.kind == CapabilityKind.plugin).length}',
    );
    expect(items, isNotEmpty);
  });

  testWidgets('MEDIDA CPU: primer cuadro de la pestaña Plugins', (
    tester,
  ) async {
    final previous = CapabilitiesSnapshot.readTimingLog;
    CapabilitiesSnapshot.readTimingLog = (_) {};
    addTearDown(() => CapabilitiesSnapshot.readTimingLog = previous);
    final snapshot = await tester.runAsync(
      () => CapabilitiesSnapshot.load(repo()),
    );
    final cache = CapabilitiesSnapshotCache(
      freshFor: const Duration(minutes: 5),
    )..write('k', snapshot!);
    await setPhone(tester);
    Future<int> frame() async {
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        spanishApp(
          CapabilitiesScreen(
            key: UniqueKey(),
            repository: repo(),
            snapshotCache: cache,
            snapshotKey: 'k',
            initialTab: ExtensionsTab.plugins,
            searchDebounce: Duration.zero,
          ),
        ),
      );
      return watch.elapsedMicroseconds;
    }

    // The first pump of the process also pays JIT and font set-up; the
    // second one is what opening the tab again costs.
    final first = await frame();
    await tester.pumpWidget(const SizedBox());
    final second = await frame();
    // ignore: avoid_print
    print(
      'MEDIDA cpu primer_cuadro_plugins_us=$first '
      'segundo_cuadro_plugins_us=$second',
    );
    expect(find.byType(Switch), findsWidgets);
  });
}
