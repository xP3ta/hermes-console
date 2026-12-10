// CHAT-10 follow-up: reconciling an `uncertain` send must read the history
// before giving up on it. When a sync is already running, `_sync` returns at
// once; the reconcile must wait for that sync instead of flipping the bubble
// to `notSent` while the echo may still be on its way.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/agent_thread_controller.dart';
import 'package:hermes_android/core/console_agents/agent_timeline.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_models.dart';

import 'support/work_fake_client.dart';

class _AliveClient extends FakeWorkClient {
  @override
  Future<bool> probeNow({
    bool resetBackoff = true,
    Duration timeout = const Duration(seconds: 5),
  }) async => true;
}

Future<void> _drain() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('uncertain sends wait for the running history read', () async {
    final client = _AliveClient();
    final session = AgentSession.fromJson({
      'id': 's1',
      'agent': 'codex',
      'cwd': '/x',
      'state': 'idle',
    })!;
    client.answers['session.resume'] = (_) => {
      'session': {'id': 's1', 'agent': 'codex', 'cwd': '/x', 'state': 'idle'},
      'events': <Object>[],
      'more': false,
    };
    final gate = Completer<void>();
    client.answers['session.history'] = (_) async {
      await gate.future;
      return {'events': <Object>[], 'more': false};
    };
    client.answers['session.send'] = (_) =>
        throw const ConsoleAgentsDisconnected('session.send');

    final thread = AgentThreadController.open(client, session);
    await _drain();

    // First timeout: its reconcile starts a history read that hangs.
    await thread.send('a');
    await _drain();
    // Second timeout: its reconcile finds that read running.
    await thread.send('b');
    await _drain();

    List<AgentSendState> states() => [
      for (final item in thread.items.whereType<AgentUserItem>()) item.state,
    ];
    expect(states(), [AgentSendState.uncertain, AgentSendState.uncertain]);

    gate.complete();
    await _drain();
    expect(states(), [AgentSendState.notSent, AgentSendState.notSent]);
    thread.dispose();
  });
}
