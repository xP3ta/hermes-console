// Abrir al instante (el propietario, 8 dic): «Conectores» pinta lo último leído
// (CapabilitiesSnapshotCache) y lee detrás. Pero `loadConnectors` no lanza:
// una lectura fallida de las apps de Nous llegaba como instantánea completa
// con `connectorsFailed` y se guardaba encima de la buena, así que la
// siguiente apertura pintaba el fallo. Ahora un fallo nunca sustituye lo
// guardado; la primera lectura fallida de una apertura se ve como antes, y
// un refresco fallido tras una lectura buena conserva las tarjetas con un
// aviso. Desktop conserva sus filas y enseña un aviso
// (apps/desktop/src/app/capabilities/connectors/connectors-directory.tsx:108).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart'
    show TuiGatewayRpcError;

import '../console_agents/support/work_fake_client.dart' show workApp;
import 'capabilities_fakes.dart';

/// The Nous apps: Notion connected; every `connectors.*` fails while
/// [down].
final class _Hosted {
  bool down = false;

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (down && method.startsWith('connectors.')) {
      throw TuiGatewayRpcError(method, 'synthetic: unreachable', code: -32000);
    }
    switch (method) {
      case 'connectors.list':
        return {
          'available': true,
          'connectors': [
            {'connector': 'notion', 'connected': true, 'enabled': true},
          ],
        };
      case 'connectors.catalog':
        return {
          'connectors': [
            {'slug': 'notion', 'name': 'Notion', 'description': 'Docs'},
          ],
        };
      case 'connectors.accounts':
        return {'accounts': <Object>[]};
    }
    throw TuiGatewayRpcError(method, 'nope', code: -32601);
  }
}

Widget _screen(_Hosted hosted, CapabilitiesSnapshotCache cache) => workApp(
  CapabilitiesScreen(
    repository: repoOf(populatedServer(), rpc: hosted.call),
    connectorsOnly: true,
    searchDebounce: Duration.zero,
    snapshotCache: cache,
    snapshotKey: 'c1|connectors',
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('una lectura fallida no sustituye lo guardado: la apertura '
      'siguiente vuelve a pintar las tarjetas buenas', (tester) async {
    final cache = CapabilitiesSnapshotCache();
    final hosted = _Hosted();
    await tester.pumpWidget(_screen(hosted, cache));
    await _settle(tester);
    expect(find.text('Notion'), findsWidgets);
    expect(cache.read('c1|connectors')?.connectorsFailed, isFalse);

    // Reopened while the Nous apps cannot be read.
    hosted.down = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_screen(hosted, cache));
    await _settle(tester);
    // The first read of this opening failed: its notice, as before.
    expect(find.byKey(const ValueKey('cph-accounts-note')), findsOneWidget);
    expect(cache.read('c1|connectors')?.connectorsFailed, isFalse);

    // Reopened once more: the good cards paint at once.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_screen(hosted, cache));
    expect(find.text('Notion'), findsWidgets);
  });

  testWidgets('un refresco fallido tras una lectura buena conserva las '
      'tarjetas y lo dice', (tester) async {
    final cache = CapabilitiesSnapshotCache();
    final hosted = _Hosted();
    await tester.pumpWidget(_screen(hosted, cache));
    await _settle(tester);
    expect(find.text('Notion'), findsWidgets);

    hosted.down = true;
    // Pull to refresh.
    unawaited(
      tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator).first)
          .show(),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    expect(find.text('Notion'), findsWidgets);
    expect(find.byKey(const ValueKey('cph-accounts-stale')), findsOneWidget);
    expect(find.byKey(const ValueKey('cph-accounts-note')), findsNothing);
  });
}
