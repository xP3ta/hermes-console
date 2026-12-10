// «Te necesita» as local notices: the tap opens the thread, the first read is
// silent, each need is told once and withdrawn when it is gone, in front it
// stays inside the app, and the background listening only asks the servers
// where the app has seen Hilos.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/work_notices.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/notifications/background_listener.dart';
import 'package:hermes_android/core/services/notifications/notification_delivery_store.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/notification_strings.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';
import 'package:hermes_android/core/services/notifications/work_need_notices.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../support/remove_test_dir.dart';
import '../support/fake_console_agents_server.dart';
import '../support/work_test_server.dart';

class _Rich implements RichNotificationSink {
  final posts = <Map<String, Object?>>[];
  @override
  Future<void> cancel({required int id, String? tag}) async {}
  @override
  Future<void> confirm({
    required int id,
    String? tag,
    String? title,
    required String text,
    int timeoutMs = 4000,
    bool onlyIfActive = false,
  }) async {}
  @override
  Future<bool> postConversation(Map<String, Object?> args) async {
    posts.add(args);
    return true;
  }

  @override
  Future<void> postLiveUpdate(Map<String, Object?> args) async {}
}

WorkNeedNotice _need(
  String id, {
  String kind = 'approval',
  String? work,
  String? session = 'cas_1',
  int since = 100,
  String title = 'Arreglar el acceso',
}) => WorkNeedNotice(
  needId: 'need_$id',
  kind: kind,
  workId: work ?? 'wrk_$id',
  sessionId: session,
  title: title,
  who: 'Claude Code',
  since: since,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  sqflite.databaseFactory = databaseFactoryFfi;

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory directory;
  late _Rich rich;
  final cancelled = <Object?>[];
  final services = <NotificationService>[];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('hilos-notices-');
    rich = _Rich();
    cancelled.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({
      'app_locale': 'es',
      'notif_perm_requested': true,
      'notif_background_listen': true,
      'notif_hide_sensitive_content': false,
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'initialize' ||
          call.method == 'areNotificationsEnabled') {
        return true;
      }
      if (call.method == 'cancel') cancelled.add(call.arguments);
      return null;
    });
  });

  tearDown(() async {
    for (final service in services) {
      await service.closeDelivery();
    }
    services.clear();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    await removeTestDir(directory);
  });

  Future<NotificationService> service({bool foreground = false}) async {
    final result = NotificationService(
      await SharedPreferences.getInstance(),
      deliveryStore: NotificationDeliveryStore(
        databaseFactory: databaseFactoryFfi,
        databasePath: '${directory.path}/delivery.db',
      ),
    )..appInForeground = foreground;
    result.setRichForTesting(rich);
    services.add(result);
    return result;
  }

  group('the tap', () {
    test('a thread travels in the payload and comes back', () {
      const open = NotificationOpen(connId: 'c1', workId: 'wrk_1');
      final parsed = NotificationOpen.tryParse(open.toPayload())!;
      expect(parsed.workId, 'wrk_1');
      expect(parsed.sessionId, isEmpty);
      const loose = NotificationOpen(connId: 'c1', agentSessionId: 'cas_1');
      expect(
        NotificationOpen.tryParse(loose.toPayload())!.agentSessionId,
        'cas_1',
      );
    });

    test('two destinations, or an odd id, are refused', () {
      expect(
        NotificationOpen.tryParse('{"conn":"c1","wid":"wrk_1","sid":"s"}'),
        isNull,
      );
      expect(NotificationOpen.tryParse('{"conn":"c1","wid":"../x y"}'), isNull);
      expect(NotificationOpen.tryParse('{"conn":"c1","wid":7}'), isNull);
    });

    test('the in-app notice from the background opens the thread', () {
      final notice = BackgroundListener.automationNoticeFromData({
        'type': 'hermes.automation.notice',
        'conn': 'c1',
        'source': 'work',
        'kind': 'approval',
        'title': 'Claude Code te necesita',
        'body': 'Pide permiso',
        'tid': 'wrk_1',
        'profile': 'default',
      })!;
      expect(notice.open.workId, 'wrk_1');
      expect(notice.open.taskId, isNull);
      expect(notice.kind, NotificationKind.approval);
    });
  });

  group('telling', () {
    test(
      'first read silent, then once per need, withdrawn when gone',
      () async {
        final notifications = await service();
        await notifications.workNeeds(connId: 'c1', needs: [_need('1')]);
        expect(rich.posts, isEmpty);

        await notifications.workNeeds(
          connId: 'c1',
          needs: [_need('1'), _need('2')],
        );
        expect(rich.posts, hasLength(1));
        final card = rich.posts.single;
        expect(
          NotificationOpen.tryParse(card['openPayload'] as String)!.workId,
          'wrk_2',
        );
        expect('$card', contains('Claude Code'));
        expect('$card', contains('Pide permiso'));

        await notifications.workNeeds(
          connId: 'c1',
          needs: [_need('1'), _need('2')],
        );
        expect(rich.posts, hasLength(1));
        expect(cancelled, isEmpty);

        await notifications.workNeeds(connId: 'c1', needs: [_need('1')]);
        expect(cancelled, hasLength(1));
        expect((cancelled.single as Map)['id'], card['id']);

        // The same need again, later: told again.
        await notifications.workNeeds(
          connId: 'c1',
          needs: [_need('1'), _need('2', since: 900)],
        );
        expect(rich.posts, hasLength(2));
      },
    );

    test('two observers tell a need once', () async {
      final app = await service();
      final listener = await service();
      await app.workNeeds(connId: 'c1', needs: const []);
      await listener.workNeeds(connId: 'c1', needs: [_need('1')]);
      await app.workNeeds(connId: 'c1', needs: [_need('1')]);
      expect(rich.posts, hasLength(1));
    });

    test('hidden content names who, never the thread', () async {
      SharedPreferences.setMockInitialValues({
        'app_locale': 'es',
        'notif_perm_requested': true,
      });
      final notifications = await service();
      await notifications.workNeeds(connId: 'c1', needs: const []);
      await notifications.workNeeds(
        connId: 'c1',
        needs: [_need('1', title: 'Secreto del proyecto')],
      );
      final card = rich.posts.single;
      expect('$card', contains('Claude Code te necesita'));
      expect('$card', isNot(contains('Secreto')));
    });

    test('questions off silences what is not a permission', () async {
      final notifications = await service();
      await notifications.setNotifyQuestions(false);
      await notifications.workNeeds(connId: 'c1', needs: const []);
      await notifications.workNeeds(
        connId: 'c1',
        needs: [
          _need('1', kind: 'proposal'),
          _need('2'),
        ],
      );
      expect(rich.posts, hasLength(1));
      expect(
        NotificationOpen.tryParse(
          rich.posts.single['openPayload'] as String,
        )!.workId,
        'wrk_2',
      );
    });

    test('an unknown kind or an odd id is left out, the rest told', () async {
      final notifications = await service();
      await notifications.workNeeds(connId: 'c1', needs: const []);
      await notifications.workNeeds(
        connId: 'c1',
        needs: [
          _need('1', kind: ''),
          _need('2', work: 'no id / here', session: null),
          _need('3'),
        ],
      );
      expect(rich.posts, hasLength(1));
    });

    test(
      'in front it stays inside; the thread on screen says nothing',
      () async {
        final notifications = await service(foreground: true);
        final inside = <InAppNotice>[];
        final sub = notifications.inAppNotices.listen(inside.add);
        addTearDown(sub.cancel);
        final view = Object();
        NotificationService.addThreadView(view, (c, w) => w == 'wrk_2');
        addTearDown(() => NotificationService.removeThreadView(view));
        await notifications.workNeeds(connId: 'c1', needs: const []);
        await notifications.workNeeds(
          connId: 'c1',
          needs: [_need('1'), _need('2')],
        );
        await Future<void>.delayed(Duration.zero);
        expect(rich.posts, isEmpty);
        expect(inside.single.open.workId, 'wrk_1');
        expect(inside.single.body, contains('Arreglar el acceso'));
      },
    );

    test('the ledger refuses a need filed under another object', () async {
      final store = NotificationDeliveryStore(
        databaseFactory: databaseFactoryFfi,
        databasePath: '${directory.path}/other.db',
      );
      addTearDown(store.close);
      await store.open();
      const identity = NotificationEventIdentity(
        connId: 'c1',
        profile: 'default',
        sourceKind: 'work',
        objectId: 'wrk_1',
        eventKind: 'approval',
        sourceVersion: 'v',
      );
      await expectLater(
        store.ingestSourceBatch([
          const SourceCursorUpdate(
            scopeKey: 'c1/work/needs',
            connId: 'c1',
            profile: 'default',
            sourceKind: 'work',
            objectId: 'wrk_1',
            lastState: 'snapshot',
            lastVersion: 'v',
            generation: 1,
            initialized: true,
            events: [
              DeliveryEventSpec(
                identity: identity,
                destinationKind: 'work_need',
                taskId: 'wrk_other',
              ),
            ],
          ),
        ]),
        throwsArgumentError,
      );
    });
  });

  group('by kind, never the plugin\'s English (§10.24)', () {
    const t = NotifL10n('es');
    ({String title, String name}) said(
      WorkNeedNotice need, {
      bool hide = false,
    }) => NotificationService.workNeedHeadline(t, need, hideContent: hide);

    test('a proposal is its creator\'s, never «Claude Code te necesita»', () {
      final needs = workNeedNotices(
        WorkNeeds.fromJson(FakeConsoleAgentsServer.resultOf('needs.list')),
        (agent) => agent == 'claude' ? 'Claude Code' : agent,
        creatorOf: (work) =>
            work == 'wrk_Pr0p0salAAAAAAAAAAAAAA' ? 'Atlas' : null,
      );
      final proposal = needs.firstWhere((n) => n.kind == 'proposal');
      expect(proposal.creator, 'Atlas');
      expect(said(proposal), (
        title: 'Atlas propone «Exportar pedidos a Excel»',
        name: '',
      ));
      expect(said(proposal).title, isNot(contains('te necesita')));
      // Without its row, or with the content hidden: no name of a thread.
      expect(
        said(_need('p', kind: 'proposal', title: 'Exportar')).title,
        'Un hilo espera tu confirmación',
      );
      final hidden = WorkNeedNotice(
        needId: 'p',
        kind: 'proposal',
        workId: 'wrk_p',
        title: 'Secreto',
        creator: 'Atlas',
      );
      expect(said(hidden, hide: true).title, 'Un hilo espera tu confirmación');
    });

    test('signed out and a server key say it with the agent or computer', () {
      final signedOut = _need(
        '1',
        kind: 'signed_out',
        title: 'Codex is not signed in',
      );
      expect(said(signedOut), (
        title: 'Claude Code no tiene la sesión iniciada',
        name: '',
      ));
      final key = WorkNeedNotice(
        needId: 'hk_1',
        kind: 'host_key',
        title: 'Check the key of casa',
        host: 'casa',
      );
      expect(said(key), (title: 'Comprueba la huella de casa', name: ''));
      final needs = workNeedNotices(
        WorkNeeds.fromJson({
          'needs': [
            {
              'id': 'hk_1',
              'kind': 'host_key',
              'title': 'Check the key of casa',
              'host': {'id': 'ssh_1', 'label': 'casa', 'host': '10.0.0.2'},
            },
          ],
        }),
        (agent) => agent,
      );
      expect(needs.single.host, 'casa');
    });

    test('the helper card asks to start the helper, in words', () {
      final needs = workNeedNotices(
        WorkNeeds.fromJson(FakeConsoleAgentsServer.resultOf('needs.list')),
        (agent) => agent == 'claude' ? 'Claude Code' : agent,
      );
      final spawn = needs.firstWhere(
        (n) => n.needId == 'need_apr_SpawnAAAAAAAAAAAAAAAAA',
      );
      expect(
        said(spawn).title,
        '¿Dejar que Claude Code arranque OpenCode como ayudante?',
      );
      expect(said(spawn).title, isNot(contains('Let ')));
    });

    test('a permission still names who asks', () {
      expect(said(_need('1')), (
        title: 'Claude Code te necesita',
        name: 'Arreglar el acceso',
      ));
    });
  });

  test('a proposal is never told: no «Un hilo espera tu confirmación» '
      '(owner, 29 nov)', () async {
    final notifications = await service(foreground: true);
    final inside = <InAppNotice>[];
    final sub = notifications.inAppNotices.listen(inside.add);
    addTearDown(sub.cancel);
    await notifications.workNeeds(connId: 'c1', needs: const []);
    await notifications.workNeeds(
      connId: 'c1',
      needs: [
        _need('1', kind: 'proposal', title: 'Plan del bot 4'),
        const WorkNeedNotice(
          needId: 'need_2',
          kind: 'proposal',
          workId: 'wrk_2',
          title: 'Plan del bot 5',
          creator: 'Hermes',
          since: 100,
        ),
        _need('3', title: 'Arreglar el acceso'),
      ],
    );
    await Future<void>.delayed(Duration.zero);
    expect(inside.map((n) => n.open.workId), ['wrk_3']);
    expect(
      inside.map((n) => n.title),
      everyElement(isNot(contains('confirmación'))),
    );
  });

  test('a notice inside the app goes when its need does', () async {
    final notifications = await service(foreground: true);
    final inside = <InAppNotice>[];
    final retired = <String>[];
    final subs = [
      notifications.inAppNotices.listen(inside.add),
      notifications.inAppRetired.listen(retired.add),
    ];
    addTearDown(() async {
      for (final sub in subs) {
        await sub.cancel();
      }
    });
    await notifications.workNeeds(connId: 'c1', needs: const []);
    await notifications.workNeeds(connId: 'c1', needs: [_need('1')]);
    await Future<void>.delayed(Duration.zero);
    final shown = inside.single;
    expect(shown.retireKey, isNotNull);
    expect(retired, isEmpty);
    // Answered: the server lists it no more.
    await notifications.workNeeds(connId: 'c1', needs: const []);
    await Future<void>.delayed(Duration.zero);
    expect(retired, [shown.retireKey]);
  });

  group('background listening', () {
    SavedConnection connection(String id) => SavedConnection(
      id: id,
      label: id,
      host: 'hermes.example.org',
      port: 8642,
      apiKey: '',
    );

    BackgroundAutomationDiscovery discovery(
      Future<List<WorkNeedNotice>?> Function(SavedConnection) read,
    ) => BackgroundAutomationDiscovery(
      dashboardClients: BackgroundDashboardClientCache(),
      discoveryBackoff: BackgroundDiscoveryBackoff(),
      sendToMain: (_) {},
      readWorkNeeds: read,
    );

    test('asks only the servers where the app has seen Hilos', () async {
      final asked = <String>[];
      final listener = discovery((c) async {
        asked.add(c.id);
        return const [];
      });
      addTearDown(listener.close);
      final notifications = await service();
      final prefs = await SharedPreferences.getInstance();
      expect(
        await listener.discoverWorkNeeds(notifications, prefs, [
          connection('c1'),
        ]),
        isFalse,
      );
      expect(asked, isEmpty);
      await prefs.setBool(WorkNeedNotice.watchKey('c1'), true);
      expect(
        await listener.discoverWorkNeeds(notifications, prefs, [
          connection('c1'),
          connection('c2'),
        ]),
        isTrue,
      );
      expect(asked, ['c1']);
    });

    test('a server that no longer has them is forgotten', () async {
      final listener = discovery((_) async => null);
      addTearDown(listener.close);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(WorkNeedNotice.watchKey('c1'), true);
      expect(
        await listener.discoverWorkNeeds(await service(), prefs, [
          connection('c1'),
        ]),
        isFalse,
      );
      expect(prefs.getBool(WorkNeedNotice.watchKey('c1')), isNull);
    });

    test('a failed read waits before the next, still watching', () async {
      var reads = 0;
      final listener = discovery((_) async {
        reads++;
        throw const SocketException('down');
      });
      addTearDown(listener.close);
      final notifications = await service();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(WorkNeedNotice.watchKey('c1'), true);
      await listener.discoverWorkNeeds(notifications, prefs, [
        connection('c1'),
      ]);
      expect(
        await listener.discoverWorkNeeds(notifications, prefs, [
          connection('c1'),
        ]),
        isTrue,
      );
      expect(reads, 1);
    });

    test('watching them keeps the listener at a minute', () {
      expect(
        listenerIdleIntervalMs(
          roomsActive: false,
          watchesCron: false,
          watchesKanban: false,
          watchesWork: true,
        ),
        60000,
      );
      expect(
        listenerIdleIntervalMs(
          roomsActive: false,
          watchesCron: false,
          watchesKanban: false,
        ),
        180000,
      );
    });
  });

  group('one read', () {
    // The service over a real loopback socket.
    test('reads what waits, with the agents’ names', () async {
      HttpOverrides.global = null;
      final env = await WorkTestServer.start();
      addTearDown(env.close);
      env.server.agents = [
        {...env.server.agents.first, 'id': 'claude', 'label': 'Claude Code'},
      ];
      final notices = await readWorkNeedNotices(env.hub, env.connection());
      // One per need of the fixture, a helper's card naming its helper.
      expect(
        notices,
        hasLength(
          (FakeConsoleAgentsServer.resultOf('needs.list')['needs'] as List)
              .length,
        ),
      );
      expect(notices!.first.who, 'Claude Code');
      expect(
        notices.map((n) => n.who),
        contains('Claude Code · general-purpose'),
      );
    });

    test('a server without Hilos answers nothing and is not asked', () async {
      HttpOverrides.global = null;
      final env = await WorkTestServer.start();
      addTearDown(env.close);
      env.server.features = null;
      expect(await readWorkNeedNotices(env.hub, env.connection()), isNull);
      expect(env.server.framesOf('needs.list'), isEmpty);
    });
  });
}
