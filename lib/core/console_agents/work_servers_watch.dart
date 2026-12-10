// «Te necesita» of every server, not only the one on screen (desktop review
// finding 5: a second server's cards were invisible outside its open thread).
// While the app is in front it follows the shared feed (`work.list` and
// `needs.list` with `watch`) of each saved connection; one whose server has
// no Hilos is let go as soon as that is known and not asked again until the
// app comes back to the front or the connection changes. So their needs
// reach the notices ([WorkFeed.onNeeds]), the amber number on Home and the
// rows that open on their own server. In the
// background the listener of the background service reads the same servers
// (`BackgroundDiscovery.discoverWorkNeeds`); this stops there so no socket is
// kept for nothing.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/connection.dart';
import 'console_agents_hub.dart';
import 'console_agents_work_models.dart';
import 'work_feed.dart';

class WorkServersWatch extends ChangeNotifier {
  WorkServersWatch({
    required this.connections,
    ConsoleAgentsHub? Function()? hub,
  }) : _hub = hub ?? (() => null);

  /// The app's watch, when it runs.
  static WorkServersWatch? instance;

  /// Every saved connection.
  final List<SavedConnection> Function() connections;
  final ConsoleAgentsHub? Function() _hub;

  final Map<String, WorkFeed> _feeds = {};

  /// Connections (by [ConsoleAgentsHub.keyOf]) whose server said it has no
  /// Hilos since the app last came to the front.
  final Set<String> _absent = {};
  bool _paused = false;
  bool _disposed = false;

  /// The followed feeds, by connection id.
  Map<String, WorkFeed> get feeds => Map.unmodifiable(_feeds);

  WorkFeed? feedOf(String connectionId) => _feeds[connectionId];

  /// The amber number of every server together (each counted as its server
  /// counts it, §10.7).
  int get needsCount {
    var total = 0;
    for (final feed in _feeds.values) {
      if (feed.visible) total += feed.needsCount;
    }
    return total;
  }

  /// The needs of the servers other than [connectionId], each with its feed.
  List<({WorkFeed feed, WorkNeed need})> needsBesides(String? connectionId) => [
    for (final MapEntry(:key, :value) in _feeds.entries)
      if (key != connectionId && value.visible)
        for (final need in value.needs.needs) (feed: value, need: need),
  ];

  /// Follows the connections that should be followed and lets go of the
  /// rest (removed, edited, no longer with Hilos, or an SSH-only gateway).
  void sync() {
    if (_disposed) return;
    // Without the app's agents directory (as on Home) nothing is followed.
    final hub = _hub();
    final wanted = <String, SavedConnection>{
      if (!_paused && hub != null)
        for (final connection in connections())
          if (!connection.sshGateway &&
              !_absent.contains(ConsoleAgentsHub.keyOf(connection)))
            connection.id: connection,
    };
    var changed = false;
    for (final id in _feeds.keys.toList()) {
      final feed = _feeds[id]!;
      final next = wanted[id];
      if (next != null &&
          ConsoleAgentsHub.keyOf(next) ==
              ConsoleAgentsHub.keyOf(feed.connection)) {
        continue;
      }
      _feeds.remove(id);
      feed
        ..removeListener(_changed)
        ..release();
      changed = true;
    }
    for (final MapEntry(key: id, value: connection) in wanted.entries) {
      if (_feeds.containsKey(id)) continue;
      _feeds[id] = WorkFeed.acquire(connection, hub: hub)
        ..addListener(_changed);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  bool _dropScheduled = false;

  void _changed() {
    if (_disposed) return;
    if (!_dropScheduled &&
        _feeds.values.any((feed) => feed.state == WorkFeedState.hidden)) {
      // Not while the feed is telling its listeners: it may close on release.
      _dropScheduled = true;
      scheduleMicrotask(_dropHidden);
    }
    notifyListeners();
  }

  void _dropHidden() {
    _dropScheduled = false;
    if (_disposed) return;
    // A server without Hilos is not followed (it would hold a socket for
    // nothing); it is asked again when the app comes back.
    final gone = [
      for (final MapEntry(:key, :value) in _feeds.entries)
        if (value.state == WorkFeedState.hidden) key,
    ];
    for (final id in gone) {
      final feed = _feeds.remove(id)!;
      _absent.add(ConsoleAgentsHub.keyOf(feed.connection));
      feed
        ..removeListener(_changed)
        ..release();
    }
    notifyListeners();
  }

  /// The app went to the background: the background listening takes over.
  void pause() {
    if (_paused) return;
    _paused = true;
    sync();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    _absent.clear();
    sync();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final feed in _feeds.values) {
      feed
        ..removeListener(_changed)
        ..release();
    }
    _feeds.clear();
    if (identical(instance, this)) instance = null;
    super.dispose();
  }
}
