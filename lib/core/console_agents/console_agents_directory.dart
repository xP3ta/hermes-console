// What «New chat» offers: the server's agents that can start a thread now,
// and the folder one starts in.
//
// A look asks through the connection's shared client ([ConsoleAgentsHub]),
// keeps no socket open afterwards and is remembered for a minute, so opening
// chats costs at most one detection per connection and minute. Nothing is
// asked for a read-only connection or over Gateway SSH, and every failure is
// «no agents»: a new chat then looks as it always did.
//
// [instance] is set by the app at start-up. Without it (widget tests) no
// screen asks anything by itself.
library;

import '../models/connection.dart';
import 'console_agents_bridge.dart';
import 'console_agents_errors.dart';
import 'console_agents_hub.dart';
import 'console_agents_models.dart';

final class ConsoleAgentsOffer {
  const ConsoleAgentsOffer({this.agents = const [], this.defaultCwd});

  static const ConsoleAgentsOffer none = ConsoleAgentsOffer();

  /// Switched on and able to start, or only waiting to be signed in (those
  /// are listed with how to sign in, and cannot be chosen).
  final List<ConsoleAgent> agents;

  /// The server's usual folder, if one is set.
  final String? defaultCwd;

  bool get isEmpty => agents.isEmpty;
}

class ConsoleAgentsDirectory {
  ConsoleAgentsDirectory({
    this.hub,
    DateTime Function()? now,
    this.keep = const Duration(minutes: 1),
  }) : _now = now ?? DateTime.now;

  static ConsoleAgentsDirectory? instance;

  /// Defaults to [ConsoleAgentsHub.instance].
  final ConsoleAgentsHub? hub;
  final DateTime Function() _now;
  final Duration keep;

  ConsoleAgentsHub get effectiveHub => hub ?? ConsoleAgentsHub.instance;

  final Map<String, (Future<ConsoleAgentsOffer>, DateTime)> _looks = {};

  /// Forgets what was seen of [connection] (its agents or settings changed).
  void forget(SavedConnection connection) =>
      _looks.remove(ConsoleAgentsHub.keyOf(connection));

  Future<ConsoleAgentsOffer> look(SavedConnection connection) {
    if (connection.sshGateway || connection.readOnly) {
      return Future.value(ConsoleAgentsOffer.none);
    }
    final key = ConsoleAgentsHub.keyOf(connection);
    final now = _now();
    final seen = _looks[key];
    if (seen != null && now.difference(seen.$2) < keep) return seen.$1;
    final look = _ask(connection);
    _looks[key] = (look, now);
    return look;
  }

  Future<ConsoleAgentsOffer> _ask(SavedConnection connection) async {
    final ConsoleAgentsLease lease;
    try {
      lease = effectiveHub.acquire(connection);
    } on ConsoleAgentsException {
      return ConsoleAgentsOffer.none;
    }
    try {
      final detection = await lease.detect();
      if (!detection.available) return ConsoleAgentsOffer.none;
      final client = lease.client..start();
      final agents = [
        for (final agent in await client.listAgents())
          if (agent.offered) agent,
      ];
      if (agents.isEmpty) return ConsoleAgentsOffer.none;
      String? folder;
      if (detection.bridge?.mode == ConsoleAgentsMode.personal &&
          detection.route == ConsoleAgentsRoute.bridge) {
        try {
          folder = (await client.getSettings()).defaultCwd;
        } on Object {
          // The folder is a convenience; the agents are what matters.
        }
      }
      return ConsoleAgentsOffer(agents: agents, defaultCwd: folder);
    } on Object {
      return ConsoleAgentsOffer.none;
    } finally {
      lease.release();
    }
  }
}
