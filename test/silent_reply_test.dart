import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/reply_display.dart';
import 'package:hermes_android/core/utils/silent_reply.dart';

void main() {
  group('Bot Chat: rules of response_filters.py', () {
    test('a whole-reply marker is silent', () {
      for (final reply in [
        '[SILENT]',
        'SILENT',
        'no_reply',
        'No Reply',
        '  [ silent ]  ',
        '[​SILENT]',
        '.NO_REPLY',
        '*NO_REPLY*',
        'NO   REPLY',
        '【静默】',
        '静默。',
        '[审核]',
      ]) {
        expect(isSilentReply(reply, botChat: true), isTrue, reason: reply);
        expect(completedVisibleReply(reply, botChat: true), '', reason: reply);
      }
    });

    test('prose, blanks and damaged markers are delivered', () {
      for (final reply in [
        '',
        '   ',
        '[SILENT',
        '[SILENT] nothing new',
        'The marker is NO_REPLY.',
        'Silent retry succeeded',
        // A backtick is a symbol, not punctuation, for the interactive rule.
        '`NO_REPLY`',
        '[SLENT]',
        '[SILVER]',
        'NO',
        'Use `NO_REPLY` to stay quiet',
        'NO_REPLY ${'.' * 70}',
      ]) {
        expect(isSilentReply(reply, botChat: true), isFalse, reason: reply);
        expect(
          completedVisibleReply(reply, botChat: true),
          reply,
          reason: reply,
        );
      }
    });

    test('a closing marker line is dropped, one inside a line is prose', () {
      expect(
        completedVisibleReply(
          'Here is the answer.\n\nNO_REPLY\n',
          botChat: true,
        ),
        'Here is the answer.',
      );
      expect(completedVisibleReply('a\nb\n[SILENT]', botChat: true), 'a\nb');
      expect(
        completedVisibleReply('answer NO_REPLY', botChat: true),
        'answer NO_REPLY',
      );
      expect(completedVisibleReply('\n\nNO_REPLY', botChat: true), '');
    });

    test('inline reasoning is not part of the reply', () {
      expect(
        completedVisibleReply('<think>why</think>\n[SILENT]', botChat: true),
        '<think>why</think>\n',
      );
      expect(
        completedVisibleReply('<think>why</think>Hi', botChat: true),
        '<think>why</think>Hi',
      );
    });

    test('the stream holds a possible marker and never takes text back', () {
      for (final reply in [
        'NO_REPLY',
        '[SILENT]',
        'Paris.\n\nNO_REPLY',
        'No problem at all',
        'Paris.\n\nNotes follow',
      ]) {
        var shown = '';
        for (var end = 1; end <= reply.length; end++) {
          final next = streamingVisibleReply(
            reply.substring(0, end),
            botChat: true,
          );
          expect(next.startsWith(shown), isTrue, reason: '$reply @$end');
          expect(next.contains('NO_RE'), isFalse, reason: '$reply @$end');
          shown = next;
        }
        expect(completedVisibleReply(reply, botChat: true), switch (reply) {
          'NO_REPLY' || '[SILENT]' => '',
          'Paris.\n\nNO_REPLY' => 'Paris.',
          _ => reply,
        });
      }
      expect(streamingVisibleReply('NO', botChat: true), '');
      expect(streamingVisibleReply('No p', botChat: true), 'No p');
      expect(
        streamingVisibleReply('Paris.\n\nNO', botChat: true),
        'Paris.\n\n',
      );
    });
  });

  group('transcript presentation', () {
    List<Map<String, dynamic>> project(
      List<Map<String, dynamic>> rows, {
      bool streaming = false,
      ReplyDisplayProjector? projector,
    }) => (projector ?? ReplyDisplayProjector()).project(
      rows,
      streaming: streaming,
      bodyKeys: const ['reasoning', 'tool_calls'],
    );

    Map<String, dynamic> row(String role, String content) => {
      'role': role,
      'content': content,
    };

    test('only assistant rows are filtered', () {
      final rows = [row('assistant', '[SILENT]'), row('user', 'NO_REPLY')];
      expect(project(rows), [rows[1]]);
      final plain = [row('assistant', 'Hi'), row('user', 'x')];
      expect(identical(project(plain), plain), isTrue);
    });

    test('a silent reply with activity stays without its text', () {
      final result = project([
        {...row('assistant', 'NO_REPLY'), 'reasoning': 'nothing to add'},
      ]);
      expect(result.single['content'], '');
    });

    test('failed and cut turns are shown as written', () {
      final failed = [
        row('assistant_error', 'boom'),
        row('assistant', '[SILENT]'),
        row('user', 'go'),
        row('assistant', '[SILENT]'),
        row('user', 'before'),
      ];
      expect(project(failed), [failed[0], failed[1], failed[2], failed[4]]);
      for (final key in ['partial', '_cancelled', '_stopped']) {
        final rows = [
          {...row('assistant', 'NO_REPLY'), key: true},
        ];
        expect(project(rows), rows, reason: key);
      }
    });

    test('the live row is held and reads as waiting', () {
      final projector = ReplyDisplayProjector();
      final live = row('assistant', 'NO_RE');
      final rows = [live, row('user', 'go'), row('assistant', 'Done\nNO')];
      final first = project(rows, streaming: true, projector: projector);
      expect(first.first['content'], '');
      expect(first.first['_pipeline'], true);
      // An older reply is complete: "NO" is not a marker.
      expect(first.last, same(rows.last));
      final again = project(rows, streaming: true, projector: projector);
      expect(again.first, same(first.first));
    });

    test('«do not stream» blanks only the unstored live reply', () {
      final projector = ReplyDisplayProjector();
      List<Map<String, dynamic>> held(
        List<Map<String, dynamic>> rows, {
        required bool streaming,
      }) => projector.project(
        rows,
        streaming: streaming,
        holdLive: true,
        bodyKeys: const ['reasoning'],
      );
      final rows = [
        row('assistant', 'Half an ans'),
        row('user', 'go'),
        row('assistant', 'Earlier'),
      ];
      final live = held(rows, streaming: true);
      expect(live.first['content'], '');
      expect(live.first['_pipeline'], true);
      expect(live.last, same(rows.last));
      expect(held(rows, streaming: false), same(rows));
      // A cut reply is complete as soon as the turn ends.
      final cut = [
        {...row('assistant', 'Half'), '_cancelled': true},
      ];
      expect(held(cut, streaming: false), same(cut));
      final stored = [
        {...row('assistant', 'Stored'), 'id': 7},
      ];
      expect(held(stored, streaming: true), same(stored));
    });

    test('a queued follow-up does not hide the running reply', () {
      final result = project([
        {...row('user', 'later'), '_desktopAcceptedQueued': true},
        row('assistant', '[SIL'),
        row('user', 'go'),
      ], streaming: true);
      expect(result[1]['content'], '');
    });
  });
}
