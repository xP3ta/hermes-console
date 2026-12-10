// What of «Te necesita» (Hilos) becomes a local notification. Two observers
// read the whole `needs.list` — the app's live feed and the background
// listening — and pass it to `NotificationService.workNeeds`; the delivery
// ledger tells each need once, whichever saw it first, and withdraws its
// notice when it is gone. Local only: there is no push server.
library;

/// One thing a thread (or an agent's conversation) waits for the owner on.
class WorkNeedNotice {
  const WorkNeedNotice({
    required this.needId,
    required this.kind,
    this.workId,
    this.sessionId,
    this.title = '',
    this.who = '',
    this.since,
    this.host,
    this.creator,
    this.helperBy,
    this.helperAgent,
  });

  final String needId;

  /// The wire word of the need (PROTOCOL §10.7).
  final String kind;

  /// Null for a card of an agent's conversation that belongs to no thread.
  final String? workId;
  final String? sessionId;
  final String title;

  /// The agent's display name; empty when unknown.
  final String who;

  /// Seconds; a need that comes back later is told again.
  final int? since;

  /// The computer of a `host_key` need.
  final String? host;

  /// Who proposed the thread of a `proposal` need (the bot's name), when
  /// the app has its row.
  final String? creator;

  /// The plugin's card to start a helper (`approval.helper`, §10.24): who
  /// starts which agent.
  final String? helperBy;
  final String? helperAgent;

  /// Set while the app has seen Hilos on that connection: only those are
  /// asked by the background listening.
  static String watchKey(String connectionId) =>
      'work_needs_watch_$connectionId';

  static const kinds = <String>{
    'approval',
    'signed_out',
    'proposal',
    'host_key',
    'limit',
  };

  static final RegExp _id = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,255}$');

  /// What the notice opens and is filed under; null when the server's ids are
  /// not ones a notice can carry.
  String? get objectId {
    final object = workId ?? sessionId;
    if (object == null || !_id.hasMatch(object) || !_id.hasMatch(needId)) {
      return null;
    }
    return kinds.contains(kind) ? object : null;
  }
}
