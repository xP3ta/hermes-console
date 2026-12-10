// Medir en el móvil: cada lectura de Extensiones deja en el registro
// («[extensiones] #<carga> <lectura> t=<ms>ms ok|fallo», en logcat) el
// instante en que llegó, contado desde que empezó su carga; las lecturas que
// no se piden al empezar dicen también cuándo se pidieron («pedida»), y la
// carga termina con «completa» o «fallida». El número de carga separa una
// pestaña que se cierra (sus lecturas caen) de la que se abre. Solo nombres
// de lectura y tiempos: nada que venga del servidor.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_repository.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';

import 'capabilities_fakes.dart';

Future<Map<String, dynamic>> _gateway(
  String method,
  Map<String, dynamic> params,
) async => switch (method) {
  'plugins.manage' => {'plugins': <Object>[]},
  'mcp.servers.status' => {'servers': <Object>[]},
  // Answered, so a load that asked it would be seen.
  'tools.list' => {'toolsets': <Object>[]},
  _ => <String, dynamic>{},
};

List<String> _capture() {
  final lines = <String>[];
  final previous = CapabilitiesSnapshot.readTimingLog;
  CapabilitiesSnapshot.readTimingLog = lines.add;
  addTearDown(() => CapabilitiesSnapshot.readTimingLog = previous);
  return lines;
}

final _line = RegExp(r'^\[extensiones\] #(\d+) (.+) t=(\d+)ms( ok| fallo)?$');

String _load(String line) => _line.firstMatch(line)!.group(1)!;
String _read(String line) => _line.firstMatch(line)!.group(2)!;
int _ms(String line) => int.parse(_line.firstMatch(line)!.group(3)!);

void main() {
  test('cada lectura deja su instante de llegada para medir en el móvil '
      '(logcat «[extensiones]»), sin datos del servidor', () async {
    final lines = _capture();
    final rest = populatedServer()
      ..gets['skills/hub/official'] = Exception('synthetic failure');
    await CapabilitiesSnapshot.load(repoOf(rest, rpc: _gateway));

    expect(lines, everyElement(matches(_line)));
    for (final read in [
      'skills',
      'skills/hub/official',
      'dashboard/plugins/catalog',
      'dashboard/plugins/hub',
      'mcp/catalog',
      'mcp/servers',
      'plugins.manage',
      'mcp.servers.status',
    ]) {
      expect(lines.where((l) => _read(l) == read), hasLength(1), reason: read);
    }
    expect(
      lines.singleWhere((l) => _read(l) == 'skills/hub/official'),
      endsWith(' fallo'),
    );
    expect(
      lines.singleWhere((l) => _read(l) == 'dashboard/plugins/hub'),
      matches(
        RegExp(r'^\[extensiones\] #\d+ dashboard/plugins/hub t=\d+ms ok$'),
      ),
    );
    expect(_read(lines.last), 'completa');
    expect(lines.map(_load).toSet(), hasLength(1), reason: 'one load');
  });

  test('tools.list no se pide nunca, en ningún perfil: Hermes Desktop no lo '
      'usa (sus cuentas MCP salen de mcp.servers.status y de las sondas) y '
      'el servidor rechaza `profile` en él (4000)', () async {
    for (final profile in const ['', 'default', 'infra']) {
      final lines = _capture();
      final asked = <String>[];
      final repo = CapabilitiesRepository(
        rest: populatedServer(),
        profile: profile,
        rpc: (method, params) {
          asked.add(method);
          return _gateway(method, params);
        },
        sleep: (_) async {},
        actionPollInterval: Duration.zero,
      );
      await CapabilitiesSnapshot.load(repo);
      expect(asked, isNot(contains('tools.list')), reason: profile);
      expect(asked, contains('mcp.servers.status'), reason: profile);
      expect(
        lines.where((l) => _read(l).startsWith('tools.list')),
        isEmpty,
        reason: profile,
      );
      expect(_read(lines.last), 'completa', reason: profile);
    }
  });

  test('dos cargas se distinguen por su número', () async {
    final lines = _capture();
    await CapabilitiesSnapshot.load(repoOf(populatedServer(), rpc: _gateway));
    final first = lines.length;
    await CapabilitiesSnapshot.load(repoOf(populatedServer(), rpc: _gateway));
    final a = lines.take(first).map(_load).toSet();
    final b = lines.skip(first).map(_load).toSet();
    expect(a, hasLength(1));
    expect(b, hasLength(1));
    expect(a.single, isNot(b.single));
  });

  test('lo que no se pide al empezar dice cuándo se pidió, para sacar su '
      'espera', () async {
    final lines = _capture();
    await CapabilitiesSnapshot.load(
      repoOf(populatedServer(), rpc: _gateway),
      deferPluginCatalog: true,
    );
    for (final read in [
      'dashboard/plugins/catalog',
      'plugins.manage',
      'mcp.servers.status',
    ]) {
      final asked = lines.indexWhere((l) => _read(l) == '$read pedida');
      final came = lines.indexWhere((l) => _read(l) == read);
      expect(asked, isNonNegative, reason: '$read pedida');
      expect(came, greaterThan(asked), reason: read);
    }
    // The deferred catalog is asked once the other lists have answered.
    final askedAt = _ms(
      lines.singleWhere((l) => _read(l) == 'dashboard/plugins/catalog pedida'),
    );
    for (final read in ['skills', 'dashboard/plugins/hub', 'mcp/servers']) {
      expect(
        _ms(lines.singleWhere((l) => _read(l) == read)),
        lessThanOrEqualTo(askedAt),
        reason: read,
      );
    }
  });

  test('una carga en la que todo falla termina en «fallida», no en '
      '«completa»', () async {
    final lines = _capture();
    final rest = ScriptedRest();
    for (final path in [
      'skills',
      'skills/hub/official',
      'dashboard/plugins/catalog',
      'dashboard/plugins/hub',
      'mcp/catalog',
      'mcp/servers',
    ]) {
      rest.gets[path] = TimeoutException('synthetic');
    }
    await expectLater(
      CapabilitiesSnapshot.load(repoOf(rest, rpc: _gateway)),
      throwsA(isA<CapabilityFailure>()),
    );
    expect(_read(lines.last), 'fallida');
    expect(lines.where((l) => _read(l) == 'completa'), isEmpty);
  });
}
