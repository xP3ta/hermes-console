/// How often what streams in is told to the screens. Not motion: these batch
/// updates so that a busy server does not rebuild a list on every message.
library;

abstract final class HermesPacing {
  /// The live text of an agent's answer.
  static const Duration liveText = Duration(milliseconds: 100);

  /// The list of threads of a server.
  static const Duration liveList = Duration(milliseconds: 150);

  /// Waits before re-sending a request the agents service answered
  /// `rate_limited` (PROTOCOL §10.19: growing, from 250 ms).
  static const List<Duration> rateLimitRetries = [
    Duration(milliseconds: 250),
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  /// How often a clone in progress on the server is asked about (§10.19:
  /// every 1–2 s).
  static const Duration clonePoll = Duration(milliseconds: 1500);

  /// The first wait before a thread's terminal socket is dialled again.
  static const Duration terminalRetry = Duration(milliseconds: 500);

  /// How long a recogniser's `done` waits for the error that names its
  /// cause: Android posts it after the states it sends at once.
  static const Duration sttDoneErrorWait = Duration(milliseconds: 300);
}
