import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';

/// N10h-1: a contiguous, same-epoch, non-truncated `session.events.since`
/// answer is the way back to the live stream (Hermes Desktop,
/// apps/shared/src/json-rpc-gateway.ts flushReplayHold). Anything else keeps
/// the quarantine and REST resync.

final class _Ticket extends DashboardClient {
  _Ticket() : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async =>
      const DashboardWebSocketAuth(
        queryName: 'ticket',
        credential: 'ticket-qa',
      );
}

Map<String, dynamic> _frame(int seq, String text) => {
  'jsonrpc': '2.0',
  'method': 'event',
  'params': {
    'type': 'message.delta',
    'session_id': 'runtime-1',
    'seq': seq,
    'payload': {'text': text},
  },
};

Map<String, dynamic> _row(int seq, String text) => {
  'type': 'message.delta',
  'session_id': 'runtime-1',
  'seq': seq,
  'payload': {'text': text},
};

/// First socket: seq 1..4, then a cut. Second socket: `session.events.since`
/// answers with [replay] and the shape [truncated]/[epoch]/[latest], then a
/// live seq latest+1 follows.
Future<
  ({
    TuiGatewayClient client,
    List<int> seqs,
    Map<String, int> Function() marks,
    List<String> gaps,
    int errorsAfterReconnect,
  })
>
_run({
  required List<Map<String, dynamic>> replay,
  bool truncated = false,
  String epoch = 'epoch-a',
  int latest = 7,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  var connections = 0;
  final firstDelivered = Completer<void>();
  final secondLive = Completer<void>();
  server.listen((request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {
          'type': 'gateway.ready',
          'payload': {'replay_epoch': 'epoch-a'},
        },
      }),
    );
    connections++;
    if (connections == 1) {
      for (var seq = 1; seq <= 4; seq++) {
        socket.add(jsonEncode(_frame(seq, 'd$seq')));
      }
      await firstDelivered.future.timeout(const Duration(seconds: 2));
      await socket.close();
      return;
    }
    await for (final raw in socket) {
      final frame = jsonDecode(raw as String) as Map<String, dynamic>;
      if (frame['method'] != 'session.events.since') continue;
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': frame['id'],
          'result': {
            'epoch': epoch,
            'truncated': truncated,
            'events': replay,
            'count': replay.length,
            'latest_seq': latest,
          },
        }),
      );
      socket.add(jsonEncode(_frame(latest + 1, 'live')));
      if (!secondLive.isCompleted) secondLive.complete();
    }
  });

  final client = TuiGatewayClient(
    SavedConnection(
      id: 'conn-n10h',
      label: 'n10h',
      host: '127.0.0.1',
      port: 8642,
      apiKey: 'unused',
      dashboardUrl: 'http://127.0.0.1:${server.port}',
    ),
    dashboard: _Ticket(),
  );
  addTearDown(client.close);
  final seqs = <int>[];
  final gaps = <String>[];
  var errors = 0;
  final disconnected = Completer<void>();
  final gapSub = client.replayHistoryGaps.listen(gaps.add);
  addTearDown(gapSub.cancel);
  final sub = client.events.listen(
    (event) {
      if (event.sessionId != 'runtime-1') return;
      seqs.add(event.sequence!);
      if (seqs.length == 4 && !firstDelivered.isCompleted) {
        firstDelivered.complete();
      }
    },
    onError: (Object _, StackTrace _) {
      errors++;
      if (!disconnected.isCompleted) disconnected.complete();
    },
  );
  addTearDown(sub.cancel);
  await client.connect();
  await disconnected.future.timeout(const Duration(seconds: 3));
  final errorsAtCut = errors;
  await client.connect();
  await secondLive.future.timeout(const Duration(seconds: 3));
  await Future<void>.delayed(const Duration(milliseconds: 300));
  return (
    client: client,
    seqs: seqs,
    marks: () => client.replayWatermarksForTesting,
    gaps: gaps,
    errorsAfterReconnect: errors - errorsAtCut,
  );
}

void main() {
  test('a contiguous replay is projected once, in order, and the live '
      'stream continues unquarantined', () async {
    final r = await _run(replay: [_row(5, 'd5'), _row(6, 'd6'), _row(7, 'd7')]);
    expect(r.seqs, [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(r.marks()['runtime-1'], 8, reason: 'not quarantined: watermark set');
    expect(r.gaps, isEmpty, reason: 'nothing was skipped');
  });

  test('an empty contiguous replay resumes the live stream', () async {
    final r = await _run(replay: const [], latest: 4);
    expect(r.seqs, [1, 2, 3, 4, 5]);
    expect(r.marks()['runtime-1'], 5);
  });

  // PARITY-SUBST (hunk 4): the 'truncated' control was «nothing replayed or
  // live» (quarantine). Desktop never paints a truncated window, jumps the
  // cursor to the server head and still dispatches the live frames newer than
  // it (apps/shared/src/json-rpc-gateway.ts:620-631, 709-719, 724-742).
  test('a truncated replay paints nothing of the window and the live stream '
      'past the head goes on', () async {
    final r = await _run(replay: [_row(5, 'd5')], truncated: true, latest: 5);
    expect(r.seqs, [1, 2, 3, 4, 6], reason: 'window 5 skipped, live 6 kept');
    expect(r.marks()['runtime-1'], 6);
  });

  // M4 (official49-reconnect.md): the skipped window is not left as a gap.
  // Its owner is told once, on its own stream, to read history; the socket
  // reports no error for it (only the cut itself), so no listener takes a
  // loss path and the live stream is not quarantined.
  test('a truncated replay asks the runtime owner to read history, once, '
      'without an error on the event stream', () async {
    final r = await _run(replay: const [], truncated: true, latest: 5);
    expect(r.gaps, ['runtime-1']);
    expect(r.errorsAfterReconnect, 0, reason: 'the cut was the only error');
    expect(r.seqs, [1, 2, 3, 4, 6]);
    expect(r.marks()['runtime-1'], 6, reason: 'not quarantined');
  });

  group('anything not proven contiguous keeps the quarantine', () {
    final controls = <String, Future<dynamic> Function()>{
      'other epoch': () =>
          _run(replay: [_row(5, 'd5')], epoch: 'epoch-b', latest: 5),
      'gap 5,7': () => _run(replay: [_row(5, 'd5'), _row(7, 'd7')]),
      'gap 5,7 with a matching latest_seq': () =>
          _run(replay: [_row(5, 'd5'), _row(7, 'd7')], latest: 6),
    };
    for (final entry in controls.entries) {
      test(entry.key, () async {
        final r = await entry.value();
        expect(r.seqs, [1, 2, 3, 4], reason: 'nothing replayed or live');
        expect(r.marks().containsKey('runtime-1'), isFalse);
        // These keep the quarantine + REST path of their own.
        expect(r.gaps, isEmpty);
      });
    }
  });
}
