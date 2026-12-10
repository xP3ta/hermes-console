import 'dart:convert';
import 'dart:math' as math;

import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'in_memory_compression_restore_storage.dart';
import 'test_api_client.dart';

/// Filas por turno del corpus: usuario, asistente con tres llamadas, tres
/// resultados y la respuesta final.
const perf150RowsPerTurn = 6;

/// Transcript sintético con la forma del chat grande de PERF-150: muchos
/// resultados de herramienta (casi todos texto de terminal), y entre ellos
/// imágenes de `image_generate` y audio por `MEDIA:` que la asociación de
/// medios debe colgar de la respuesta final de su turno.
List<Map<String, dynamic>> perf150MediaRows({
  required int turns,
  int outputChars = 120,
}) {
  final rows = <Map<String, dynamic>>[];
  var id = 900000;
  Map<String, dynamic> row(int turn, Map<String, dynamic> fields) => {
    'id': id++,
    'session_id': 'stored-chat',
    'timestamp': 1790000000.0 + turn,
    'active': 1,
    'compacted': 0,
    'finish_reason': null,
    'tool_calls': null,
    'display_kind': null,
    'tool_call_id': null,
    'tool_name': null,
    ...fields,
  };
  for (var turn = 0; turn < turns; turn++) {
    final names = [
      'terminal',
      turn % 5 == 0 ? 'image_generate' : 'read_file',
      turn % 7 == 0 ? 'text_to_speech' : 'terminal',
    ];
    final ids = [for (var c = 0; c < names.length; c++) 'call_${turn}_$c'];
    rows.add(row(turn, {'role': 'user', 'content': 'pregunta p150-$turn'}));
    rows.add(
      row(turn, {
        'role': 'assistant',
        'content': '',
        'finish_reason': 'tool_calls',
        'tool_calls': [
          for (var c = 0; c < names.length; c++)
            {
              'id': ids[c],
              'call_id': ids[c],
              'type': 'function',
              'function': {
                'name': names[c],
                'arguments': jsonEncode({'turn': turn}),
              },
            },
        ],
      }),
    );
    for (var c = 0; c < names.length; c++) {
      final content = switch (names[c]) {
        'image_generate' => jsonEncode({
          'success': true,
          'image': '/home/demo/.hermes/cache/images/p150_$turn.png',
        }),
        'text_to_speech' =>
          'Audio listo.\nMEDIA:/home/demo/.hermes/cache/audio/p150_$turn.mp3',
        _ => jsonEncode({
          'output': 'salida p150-$turn-$c ${'x' * outputChars}',
          'exit_code': 0,
        }),
      };
      rows.add(
        row(turn, {
          'role': 'tool',
          'content': content,
          'tool_call_id': ids[c],
          'tool_name': names[c],
        }),
      );
    }
    rows.add(
      row(turn, {
        'role': 'assistant',
        'content': 'respuesta p150-$turn',
        'finish_reason': 'stop',
      }),
    );
  }
  return rows;
}

/// Dashboard `GET /api/sessions/{id}/messages` (`order=latest`) sobre [rows].
http.Client perf150DashboardClient(List<Map<String, dynamic>> rows) =>
    MockClient((request) async => perf150DashboardPage(rows, request.url));

/// La página que el Dashboard sirve para [url] (`limit`, `offset`).
http.Response perf150DashboardPage(List<Map<String, dynamic>> rows, Uri url) {
  final limit = int.parse(url.queryParameters['limit'] ?? '500');
  final offset = int.parse(url.queryParameters['offset'] ?? '0');
  final end = math.max(0, rows.length - offset);
  final start = math.max(0, end - limit);
  final page = rows.sublist(start, end);
  return http.Response(
    jsonEncode({
      'session_id': 'stored-chat',
      'profile': 'default',
      'messages': page,
      'pagination': {
        'limit': limit,
        'offset': offset,
        'order': 'latest',
        'returned': page.length,
      },
    }),
    200,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

ActiveChat perf150Chat(http.Client client) => ActiveChat(
  compressionRestoreStore: testCompressionRestoreStore(),
  connection: SavedConnection(
    id: 'perf150',
    label: 'perf150',
    host: '127.0.0.1',
    port: 8642,
    apiKey: 'test-key',
    kind: InstanceKind.vps,
  ),
  sessionId: 'stored-chat',
  sessionTitle: 'Chat largo',
  notifications: null,
  onTerminal: () {},
  api: testApiClient(baseUrl: 'http://127.0.0.1:8642', httpClient: client),
  allowUnownedDesktopSnapshotForTesting: true,
);

/// Abre el chat y baja todo el historial, página a página. Devuelve las
/// páginas antiguas pedidas.
Future<int> perf150LoadAll(ActiveChat chat, int rowCount) async {
  await chat.loadMessages(expectedMessageCount: rowCount);
  var pages = 0;
  while (chat.hasEarlierMessages && pages < 1000) {
    await chat.loadEarlierMessages(continuePastInvisible: true);
    pages++;
  }
  return pages;
}
