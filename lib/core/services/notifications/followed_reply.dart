import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum FollowedReplyMode { always, away, never }

/// Shared by the live socket, its recovery and the background check of the
/// same turn. A new chat turn gets a new instance, even on the same socket.
class ReplyNoticeTurn {
  String? submissionId;
  String? localSubmissionId;
  bool locallyStarted = false;
  bool canonical = false;
  bool handled = false;
}

String? replySubmissionId(Object? metadata) {
  if (metadata is String) {
    try {
      metadata = jsonDecode(metadata);
    } on FormatException {
      return null;
    }
  }
  final id = metadata is Map ? metadata['submission_id'] : null;
  return id is String && id.trim().isNotEmpty ? id : null;
}

/// Individual preference keys keep concurrent senders (including inline
/// replies from another engine) from overwriting one another. Store only a
/// digest of the scope and the opaque id, never a prompt or chat label.
///
/// A receipt holds the day it was written, negated while its reply is
/// pending, or the day its reply was seen. Pending receipts live
/// [pendingDays], seen ones [completedDays], and never more than
/// [maxReceipts] are kept: the oldest go first, seen before pending, and a
/// pending one younger than a day is never dropped for the count, so a send
/// of this phone still in flight is never taken for someone else's.
class PhoneSubmissions {
  static const _prefix = 'phone_submission_v1_';
  static const pendingDays = 7;
  static const completedDays = 30;
  static const maxReceipts = 512;

  /// Writes between two prunes inside one day.
  static const _pruneEvery = 64;
  static int? _lastPruneDay;
  static int _sincePrune = 0;
  static final _recent = <String>{};

  static int _today() =>
      DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  static String key(
    String connection,
    String profile,
    String session,
    String id,
  ) {
    final owner = profile.trim().isEmpty ? 'default' : profile.trim();
    final scope = utf8.encode(jsonEncode([connection, owner, session, id]));
    return '$_prefix${sha256.convert(scope)}';
  }

  static Future<void> remember(String key) async {
    _recent.add(key);
    if (_recent.length > maxReceipts) _recent.remove(_recent.first);
    try {
      final prefs = await SharedPreferences.getInstance();
      // Pending (negative) until its completion is seen.
      await prefs.setInt(key, -_today());
      unawaited(_prune(prefs));
    } catch (_) {
      // Optional notification bookkeeping never rejects a chat send.
    }
  }

  static Future<void> _prune(SharedPreferences prefs) async {
    final day = _today();
    _sincePrune += 1;
    if (_lastPruneDay == day && _sincePrune < _pruneEvery) return;
    _lastPruneDay = day;
    _sincePrune = 0;
    try {
      await pruneNow(prefs, day: day);
    } catch (_) {
      // Another engine may be refreshing the same preferences.
    }
  }

  /// One pass of the rules above, at [day] (days since the epoch).
  @visibleForTesting
  static Future<void> pruneNow(SharedPreferences prefs, {int? day}) async {
    final today = day ?? _today();
    final kept = <(String, int, bool)>[];
    for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
      final value = prefs.get(key);
      final stamp = value is int ? value : 0;
      final pending = stamp <= 0;
      final written = stamp.abs();
      // 0: a receipt of a build before the day was stored, of unknown age.
      final expired =
          stamp == 0 ||
          (pending
              ? written < today - pendingDays
              : written < today - completedDays);
      if (expired) {
        await prefs.remove(key);
        _recent.remove(key);
      } else {
        kept.add((key, written, pending));
      }
    }
    var excess = kept.length - maxReceipts;
    if (excess <= 0) return;
    // Seen before pending, then the oldest first.
    kept.sort((a, b) {
      if (a.$3 != b.$3) return a.$3 ? 1 : -1;
      return a.$2.compareTo(b.$2);
    });
    for (final (key, written, pending) in kept) {
      if (excess <= 0) break;
      if (pending && written >= today - 1) break;
      await prefs.remove(key);
      _recent.remove(key);
      excess -= 1;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _lastPruneDay = null;
    _sincePrune = 0;
    _recent.clear();
  }

  static Future<bool> complete(SharedPreferences prefs, String key) async {
    if (!_recent.contains(key)) {
      // The sender of an Android inline reply can be in another engine.
      await prefs.reload();
      if (!prefs.containsKey(key)) return false;
    }
    final day = _today();
    if (prefs.getInt(key) != day) {
      try {
        await prefs.setInt(key, day);
      } catch (_) {
        // Retaining a pending marker still proves ownership.
      }
    }
    return true;
  }
}
