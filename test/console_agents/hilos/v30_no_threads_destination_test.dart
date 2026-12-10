// v30 (owner, 30 nov): «Hilos» is no destination of its own. A bot's amber
// number opens the chat of the thread that waits, and the Home widget that
// listed threads is «Chats con trabajo en marcha», kept on saved boards.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_list_view.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_nesting.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/home/board/home_board_kit.dart';
import 'package:hermes_android/core/home/board/home_board_model.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../support/wait.dart';
import '../support/work_test_server.dart';

void main() {
  group('a bot\'s amber number', () {
    late WorkTestServer env;
    late WorkFeed feed;

    setUp(() async {
      env = await WorkTestServer.start();
      feed = WorkFeed.standalone(
        env.connection(),
        hub: env.hub,
        notifyEvery: const Duration(milliseconds: 20),
      )..refresh();
    });

    tearDown(() async {
      feed.release();
      WorkFeed.disposeShared();
      await env.close();
    });

    test('names the first thread of that bot that waits', () async {
      await waitFor(() => feed.state == WorkFeedState.ready);
      await waitFor(
        () => feed.needs.needs.any((need) => feed.work(need.work) != null),
      );
      final first = feed.needs.needs
          .map((need) => feed.work(need.work))
          .firstWhere((work) => work != null)!;
      expect(workNeedOf(feed, workOwner(first))?.id, first.id);
    });

    test('a card asks for the archived threads of its chat only', () async {
      await waitFor(() => feed.state == WorkFeedState.ready);
      await workChatHasArchived(feed, ['fb4d759a']);
      final params = env.server.framesOf('work.list').last['params'] as Map;
      expect(params['archived'], isTrue);
      expect(params['origin_session'], 'fb4d759a');
    });

    test('the needs of each bot come from the server\'s needs', () async {
      await waitFor(() => feed.state == WorkFeedState.ready);
      await waitFor(
        () => feed.needs.needs.any((need) => feed.work(need.work) != null),
      );
      // needs.list: four approvals of Atlas's thread (its proposal is not
      // told) and one sign-in of a thread led by the main profile.
      final byOwner = workNeedsByOwner(feed, workOwner);
      expect(byOwner['atlas'], 4);
      expect(byOwner.keys, everyElement(isIn(['atlas', 'default'])));
    });

    test('names nothing for a bot nothing waits on', () async {
      await waitFor(() => feed.state == WorkFeedState.ready);
      expect(workNeedOf(feed, 'nobody-leads-this'), isNull);
    });
  });

  group('the Home widget of threads', () {
    Future<Strings> strings(String locale) =>
        Strings.delegate.load(Locale(locale));

    test('is «Chats con trabajo en marcha», in Spanish and English', () async {
      expect(
        homeWidgetName(await strings('es'), HomeWidgetKind.threads),
        'Chats con trabajo en marcha',
      );
      expect(
        homeWidgetName(await strings('en'), HomeWidgetKind.threads),
        'Chats with work underway',
      );
    });

    test('a board saved with it keeps it, id and size', () {
      final saved = jsonEncode({
        'v': HomeBoardLayout.version,
        'items': [
          {'id': 'now', 'kind': 'now', 'size': 'wide'},
          {'id': 'mine', 'kind': 'threads', 'size': 'wide'},
          {'id': 'bots', 'kind': 'team', 'size': 'wide'},
        ],
      });
      final layout = HomeBoardLayout.decode(saved);
      expect(layout, isNotNull);
      final item = layout!.items.singleWhere((i) => i.id == 'mine');
      expect(item.kind, HomeWidgetKind.threads);
      expect(item.size, HomeWidgetSize.wide);
    });
  });
}
