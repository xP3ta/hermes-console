/// Presentation pass over the public transcript, newest first: what of each
/// assistant reply the chat paints. Rows it does not change keep their
/// identity; the transcript kept by the service is never rewritten.
library;

import 'package:flutter/foundation.dart';

import 'silent_reply.dart';

/// A row of a turn that failed or was cut: shown as written.
bool isUnfinishedReply(Map<String, dynamic> row) =>
    row['partial'] == true ||
    row['_cancelled'] == true ||
    row['_stopped'] == true;

/// Whether «do not stream» may blank [row] while its turn runs: a stored row
/// is a finished one, whatever the turn is doing.
bool isHeldReply(Map<String, dynamic> row) =>
    row['id'] == null && row['message_id'] == null && row['row_id'] == null;

// A correction or a follow-up waiting its turn does not end the running one.
bool _startsTurn(Map<String, dynamic> row) =>
    row['role'] == 'user' &&
    row['_steer'] != true &&
    row['_desktopAcceptedQueued'] != true;

class ReplyDisplayProjector {
  /// Last painted copy per source row, so an unchanged presentation keeps one
  /// identity across reads.
  final Expando<Map<String, dynamic>> _painted = Expando();

  /// [bodyKeys] are the row keys that give an assistant row something to show
  /// besides its text. With [holdLive] the reply being written shows no text
  /// until it is complete. [botChat] applies the server's full silence rules;
  /// any other chat hides only the exact markers (`silent_reply.dart`).
  List<Map<String, dynamic>> project(
    List<Map<String, dynamic>> rows, {
    required bool streaming,
    required Iterable<String> bodyKeys,
    bool holdLive = false,
    bool botChat = false,
  }) {
    List<Map<String, dynamic>>? out;
    var failedTurn = false;
    // The reply being written: the newest assistant row of the running turn.
    var liveAhead = streaming;
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      var next = row;
      var dropped = false;
      final role = row['role'];
      if (role == 'assistant_error') {
        failedTurn = true;
        liveAhead = false;
      } else if (_startsTurn(row)) {
        failedTurn = false;
        liveAhead = false;
      } else if (role == 'assistant') {
        final live = liveAhead;
        liveAhead = false;
        final content = row['content'];
        final held = live && holdLive && isHeldReply(row);
        if (content is String &&
            (held || !failedTurn && !isUnfinishedReply(row))) {
          final visible = held
              ? ''
              : live
              ? streamingVisibleReply(content, botChat: botChat)
              : completedVisibleReply(content, botChat: botChat);
          if (visible != content) {
            if (!live &&
                visible.trim().isEmpty &&
                row['_pipeline'] != true &&
                !bodyKeys.any((key) => _present(row[key]))) {
              dropped = true;
            } else {
              next = _paint(row, {
                ...row,
                'content': visible,
                // With nothing to show yet, the row reads as the one that
                // waits for the first word: the activity indicator stays.
                if (live && visible.isEmpty) '_pipeline': true,
              });
            }
          }
        }
      }
      if (out == null && (dropped || !identical(next, row))) {
        out = rows.sublist(0, index);
      }
      if (!dropped) out?.add(next);
    }
    return out ?? rows;
  }

  Map<String, dynamic> _paint(
    Map<String, dynamic> source,
    Map<String, dynamic> next,
  ) {
    final previous = _painted[source];
    if (previous != null && mapEquals(previous, next)) return previous;
    return _painted[source] = Map<String, dynamic>.unmodifiable(next);
  }

  static bool _present(Object? value) => switch (value) {
    null => false,
    final String text => text.trim().isNotEmpty,
    final Iterable<Object?> items => items.isNotEmpty,
    final Map<Object?, Object?> map => map.isNotEmpty,
    _ => true,
  };
}
