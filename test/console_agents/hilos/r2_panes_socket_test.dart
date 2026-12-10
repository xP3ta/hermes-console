// The terminal of a thread at the dashboard's address (PROTOCOL §10.19 a,
// `work.terminal`): Hermes' `/api/host-terminal` wire with the plugin's
// one-use ticket in a header, re-attaching after a drop, a background or the
// socket's 15 minutes, and each way it can end.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/work_terminal_socket.dart';

import '../support/fake_console_agents_server.dart';
import 'r2_panes_channel.dart';

const _sshWork = 'wrk_SshW0rkAAAAAAAAAAAAAAA';

WorkTerminalTicket _ticket([String work = _sshWork]) =>
    WorkTerminalTicket.fromJson({
      ...FakeConsoleAgentsServer.resultOf('work.terminal'),
      'query': {'work': work},
    })!;

/// A socket over fake channels, with every dial recorded.
({WorkTerminalSocket socket, List<FakeTerminalChannel> dials, StringBuffer out})
_socket({Future<WorkTerminalTicket> Function()? ticket, int maxRetries = 2}) {
  final dials = <FakeTerminalChannel>[];
  final out = StringBuffer();
  final socket = WorkTerminalSocket(
    origin: 'http://127.0.0.1:9119',
    ticket: ticket ?? () async => _ticket(),
    onOutput: out.write,
    channel: (uri, headers) {
      final channel = FakeTerminalChannel(uri, headers);
      dials.add(channel);
      return channel;
    },
    retryBase: const Duration(milliseconds: 1),
    maxRetries: maxRetries,
  );
  return (socket: socket, dials: dials, out: out);
}

Future<void> _flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  group('terminal at the dashboard address (§10.19 a)', () {
    test(
      'a ticket in a header, the thread and the size in the query',
      () async {
        final t = _socket();
        t.socket.resize(120, 32);
        await t.socket.open();
        final dial = t.dials.single;
        expect(dial.uri.scheme, 'ws');
        expect(dial.uri.host, '127.0.0.1');
        expect(dial.uri.port, 9119);
        expect(dial.uri.path, '/api/plugins/console-agents/v1/terminal');
        expect(dial.uri.queryParameters, {
          'work': _sshWork,
          'cols': '120',
          'rows': '32',
        });
        final ticket = _ticket().ticket;
        expect(dial.headers, {'X-Console-Agents-Ticket': ticket});
        // Never in the URL, never with an Origin.
        expect(dial.uri.toString(), isNot(contains(ticket)));
        expect(
          dial.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('origin')),
        );
        expect('${t.socket}', isNot(contains(ticket)));

        dial.meta(terminalId: 'term-7');
        await _flush();
        expect(t.socket.phase, WorkTerminalPhase.open);
        expect(t.socket.terminalId, 'term-7');
        expect(t.socket.shell, 'bash');
        dial.output(const []);
        dial.output(utf8.encode('~/tienda \$ '));
        // A character split across two frames comes out whole.
        final enye = utf8.encode('ñ');
        dial.output([enye.first]);
        dial.output([enye.last]);
        await _flush();
        expect(t.out.toString(), '~/tienda \$ ñ');

        t.socket.send('ls\r');
        t.socket.resize(100, 30);
        expect(dial.sent, ['ls\r', '\u001b[RESIZE:100;30]']);
        t.socket.dispose();
      },
    );

    test('4401 re-attaches once with a new ticket; twice refuses', () async {
      var tickets = 0;
      final t = _socket(
        ticket: () async {
          tickets++;
          return _ticket();
        },
      );
      await t.socket.open();
      t.dials.last.meta(terminalId: 'term-1');
      await _flush();
      t.dials.last.close(4401, 'expired');
      await _flush();
      expect(tickets, 2);
      expect(t.dials, hasLength(2));
      expect(t.dials.last.uri.queryParameters['attach'], 'term-1');
      // The resumed shell is told its size again; its replay replaces the
      // screen.
      t.dials.last.meta(terminalId: 'term-1', truncated: true);
      await _flush();
      expect(t.dials.last.sent.last, '\u001b[RESIZE:80;24]');
      expect(t.dials.last.sent, hasLength(2));
      expect(t.socket.phase, WorkTerminalPhase.open);
      // A 4401 after a good open is again worth one new ticket…
      t.dials.last.close(4401);
      await _flush();
      expect(t.dials, hasLength(3));
      // …but a second one in a row is not.
      t.dials.last.close(4401);
      await _flush();
      expect(t.socket.end, WorkTerminalEnd.refused);
      t.socket.dispose();
    });

    test('each close code says why it ended', () async {
      final cases = <(int, String), WorkTerminalEnd>{
        (4410, 'Process exited'): WorkTerminalEnd.exited,
        (4410, 'Terminal or profile expired; open a new terminal'):
            WorkTerminalEnd.gone,
        (4403, ''): WorkTerminalEnd.denied,
        (4404, ''): WorkTerminalEnd.off,
        (1013, ''): WorkTerminalEnd.capacity,
        (1011, ''): WorkTerminalEnd.startFailed,
        (4429, ''): WorkTerminalEnd.tooMany,
      };
      for (final MapEntry(key: (code, reason), value: end) in cases.entries) {
        final t = _socket();
        await t.socket.open();
        t.dials.last.meta();
        await _flush();
        t.dials.last.close(code, reason);
        await _flush();
        expect(t.socket.end, end, reason: '$code $reason');
        expect(t.dials, hasLength(1), reason: 'no retry after $code');
        t.socket.dispose();
      }
    });

    test('a dropped network re-attaches, then gives up', () async {
      final t = _socket(maxRetries: 2);
      await t.socket.open();
      t.dials.last.meta(terminalId: 'term-3');
      await _flush();
      for (var i = 0; i < 3; i++) {
        t.dials.last.close(1006);
        await _flush();
      }
      expect(t.dials, hasLength(3));
      expect(
        t.dials.skip(1).map((d) => d.uri.queryParameters['attach']),
        everyElement('term-3'),
      );
      expect(t.socket.end, WorkTerminalEnd.lost);
      t.socket.dispose();
    });

    test('the background drops the socket; coming back re-attaches', () async {
      final t = _socket();
      await t.socket.open();
      t.dials.last.meta(terminalId: 'term-9');
      await _flush();
      t.socket.pause();
      await _flush();
      expect(t.socket.phase, WorkTerminalPhase.paused);
      expect(t.dials.single.closedByClient, isTrue);
      await t.socket.resume();
      expect(t.dials, hasLength(2));
      expect(t.dials.last.uri.queryParameters['attach'], 'term-9');
      t.socket.dispose();
    });

    test('«Cerrar el terminal» ends the shell on the server', () async {
      final t = _socket();
      await t.socket.open();
      t.dials.last.meta(terminalId: 'term-4');
      await _flush();
      final closing = t.socket.closeShell();
      await _flush();
      final close = t.dials.last;
      expect(close.uri.queryParameters['attach'], 'term-4');
      expect(close.uri.queryParameters['action'], 'close');
      close.close(1000);
      await closing;
      expect(t.socket.end, WorkTerminalEnd.closed);
      t.socket.dispose();
    });

    test('a refused ticket is said, and nothing is dialled', () async {
      final reasons = {
        ConsoleAgentsRpcReason.hostUntrusted: WorkTerminalEnd.hostUntrusted,
        ConsoleAgentsRpcReason.notFound: WorkTerminalEnd.notFound,
        ConsoleAgentsRpcReason.forbiddenCwd: WorkTerminalEnd.forbiddenCwd,
        ConsoleAgentsRpcReason.unsupportedOnHost: WorkTerminalEnd.unsupported,
      };
      for (final MapEntry(key: reason, value: end) in reasons.entries) {
        final t = _socket(
          ticket: () async => throw ConsoleAgentsRpcException(
            method: 'work.terminal',
            code: -32000,
            reason: reason,
            message: '',
          ),
        );
        await t.socket.open();
        expect(t.socket.end, end);
        expect(t.dials, isEmpty);
        t.socket.dispose();
      }
    });

    test('a ticket only goes to the plugin\'s own routes', () async {
      final t = _socket(
        ticket: () async => WorkTerminalTicket.fromJson({
          ...FakeConsoleAgentsServer.resultOf('work.terminal'),
          'path': '/api/files/upload-stream',
        })!,
      );
      await t.socket.open();
      expect(t.dials, isEmpty);
      expect(t.socket.end, WorkTerminalEnd.denied);
      t.socket.dispose();
    });

    test('the real upgrade: header, no Origin, no redirect followed', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final elsewhere = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => elsewhere.close(force: true));
      final seen = <Map<String, String?>>[];
      var redirect = false;
      var reachedElsewhere = false;
      elsewhere.listen((request) {
        reachedElsewhere = true;
        request.response.close();
      });
      server.listen((request) async {
        seen.add({
          'ticket': request.headers.value('x-console-agents-ticket'),
          'origin': request.headers.value('origin'),
          'path': request.uri.path,
        });
        if (redirect) {
          request.response
            ..statusCode = 302
            ..headers.set('location', 'http://127.0.0.1:${elsewhere.port}/')
            ..close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(request);
        ws.add('\u0000HERMES_TERMINAL_META:{"shell":"bash","terminalId":"t1"}');
        ws.add(utf8.encode('hola'));
      });
      final out = StringBuffer();
      final socket = WorkTerminalSocket(
        origin: 'http://127.0.0.1:${server.port}',
        ticket: () async => _ticket(),
        onOutput: out.write,
        maxRetries: 0,
      );
      await socket.open();
      for (var i = 0; i < 50 && out.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(out.toString(), 'hola');
      expect(seen.single['ticket'], _ticket().ticket);
      expect(seen.single['origin'], isNull);
      socket.dispose();

      redirect = true;
      final refused = WorkTerminalSocket(
        origin: 'http://127.0.0.1:${server.port}',
        ticket: () async => _ticket(),
        onOutput: (_) {},
        maxRetries: 0,
      );
      await refused.open();
      for (var i = 0; i < 50 && refused.end == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(refused.end, WorkTerminalEnd.lost);
      expect(reachedElsewhere, isFalse);
      refused.dispose();
    });
  });
}
