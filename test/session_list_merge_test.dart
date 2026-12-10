import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/chat_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart' show hermesRouteObserver;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_api_client.dart';

Session _session({
  required String id,
  required String title,
  required String source,
  required double updatedAt,
  String? parentSessionId,
  String? profile,
}) => Session(
  id: id,
  title: title,
  model: source == 'mobile-draft' ? 'draft-model' : 'remote-model',
  source: source,
  messageCount: source == 'mobile-draft' ? 0 : 4,
  isActive: true,
  preview: title,
  startedAt: updatedAt - 10,
  updatedAt: updatedAt,
  parentSessionId: parentSessionId,
  profile: profile,
);

class _SessionListApiClient extends ApiClient {
  _SessionListApiClient(this.remoteSessions)
    : super(
        baseUrl: 'https://hermes.test',
        apiKey: 'test-key',
        connectionId: 'conn-merge',
        httpClient: MockClient((_) async => throw UnimplementedError()),
        profileDashboard: testDashboardClient(
          baseUrl: 'https://hermes.test',
          httpClient: MockClient((_) async => throw UnimplementedError()),
        ),
      );

  final List<Session> remoteSessions;
  bool healthy = true;
  int sessionReads = 0;

  @override
  Future<bool> healthCheck() async => healthy;

  @override
  Future<List<Session>> getSessions({
    bool includeChildren = false,
    String? profile,
    int pageSize = 200,
    bool Function(List<Session> sessions)? enough,
    int? maxPages,
  }) async {
    sessionReads++;
    if (!healthy) throw StateError('offline');
    return remoteSessions;
  }
}

Widget _host(Widget child) => MaterialApp(
  navigatorObservers: [hermesRouteObserver],
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: child,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a remote session stays authoritative over a newer local draft', () {
    final remote = _session(
      id: 'shared-id',
      title: 'Remote title',
      source: 'mobile',
      updatedAt: 10,
      parentSessionId: 'remote-parent',
    );
    final newerDraft = _session(
      id: 'shared-id',
      title: 'Draft title',
      source: 'mobile-draft',
      updatedAt: 20,
    );

    final merged = mergeRemoteSessionsWithDrafts([remote], [newerDraft]);

    expect(merged, hasLength(1));
    expect(merged.single, isNot(same(remote)));
    expect(merged.single.title, remote.title);
    expect(merged.single.model, remote.model);
    expect(merged.single.source, remote.source);
    expect(merged.single.parentSessionId, 'remote-parent');
    expect(merged.single.hasLocalDraft, isTrue);
  });

  test('offline merge keeps visible remotes and adds new drafts', () {
    final remote = _session(
      id: 'remote-id',
      title: 'Remote title',
      source: 'mobile',
      updatedAt: 10,
    );
    final draft = _session(
      id: 'mob-1-draft',
      title: 'Draft title',
      source: 'mobile-draft',
      updatedAt: 20,
    );

    final merged = mergeRemoteSessionsWithDrafts([remote], [draft]);

    expect(merged.map((session) => session.id), ['remote-id', 'mob-1-draft']);
  });

  test('a draft never resurrects a conversation the server did not list '
      '(archived with text in the composer)', () {
    // El chat sigue existiendo en el servidor (id propio, no `mob-*`), pero
    // la consulta de la lista lo excluye porque está archivado.
    final draftOfArchived = _session(
      id: 'archived-id',
      title: 'Archived talk',
      source: 'mobile-draft',
      updatedAt: 30,
    );

    final merged = mergeRemoteSessionsWithDrafts(const [], [draftOfArchived]);

    expect(merged, isEmpty);
  });

  // Compression rotates a chat to a new id while the composer keeps its draft
  // under the old one (the chat saves it under `widget.session.id`). The
  // server then lists the conversation by its tip, with the old id in its
  // lineage: that draft is still reachable only as its own row, as before
  // PR #241. A chip on the tip would promise text its composer does not load.
  test('a draft under an earlier id of a listed conversation keeps its '
      'row', () {
    final tip = _session(
      id: 'tip-id',
      title: 'Rotated talk',
      source: 'mobile',
      updatedAt: 40,
    ).copyWith(lineageRootId: 'root-id', lineageIds: ['root-id', 'tip-id']);
    final draftUnderRoot = _session(
      id: 'root-id',
      title: 'Typed before the rotation',
      source: 'mobile-draft',
      updatedAt: 30,
    );
    final otherOwner = _session(
      id: 'root-id',
      title: 'Same id, another profile',
      source: 'mobile-draft',
      updatedAt: 30,
      profile: 'coding',
    );

    final merged = mergeRemoteSessionsWithDrafts(
      [tip],
      [draftUnderRoot, otherOwner],
    );

    expect(merged.map((s) => (s.id, s.profile)), [
      ('tip-id', null),
      ('root-id', null),
    ]);
    expect(merged.first.hasLocalDraft, isFalse);
    expect(merged.last.hasLocalDraft, isTrue);
  });

  // The same draft under a middle segment keeps its row too; a tip the
  // server marks archived or hidden brings no draft back.
  test('a rotated draft follows its conversation\'s archived/hidden state', () {
    Session tip({bool archived = false, bool? hidden}) => _session(
      id: 'tip-id',
      title: 'Rotated twice',
      source: 'mobile',
      updatedAt: 40,
    ).copyWith(
      lineageRootId: 'root-id',
      lineageIds: ['root-id', 'mid-id', 'tip-id'],
      archived: archived,
      hidden: hidden,
    );
    final draftUnderMiddle = _session(
      id: 'mid-id',
      title: 'Typed between rotations',
      source: 'mobile-draft',
      updatedAt: 30,
    );

    final kept = mergeRemoteSessionsWithDrafts([tip()], [draftUnderMiddle]);
    expect(kept.map((s) => s.id), ['tip-id', 'mid-id']);
    expect(kept.last.hasLocalDraft, isTrue);

    for (final hiddenTip in [tip(archived: true), tip(hidden: true)]) {
      final merged = mergeRemoteSessionsWithDrafts(
        [hiddenTip],
        [draftUnderMiddle],
      );
      expect(merged.map((s) => s.id), ['tip-id']);
    }
  });

  test('the offline rescue still lists a draft of a known conversation', () {
    final draftOfKnown = _session(
      id: 'archived-id',
      title: 'Archived talk',
      source: 'mobile-draft',
      updatedAt: 30,
    );

    final merged = mergeRemoteSessionsWithDrafts(const [], [
      draftOfKnown,
    ], rescuePersistedDrafts: true);

    expect(merged.single.id, 'archived-id');
    expect(merged.single.hasLocalDraft, isTrue);
  });

  test(
    'search keeps server hits first and appends loaded matches the '
    'server did not return, once per lineage (Desktop mergeSearchResults)',
    () {
      final hit = _session(
        id: 'tip-a',
        title: 'Server hit',
        source: 'mobile',
        updatedAt: 10,
      );
      final sameLineage = Session(
        id: 'old-a',
        title: 'QA 9485 old segment',
        model: 'm',
        source: 'mobile',
        messageCount: 2,
        isActive: false,
        preview: '',
        startedAt: 1,
        lineageRootId: 'tip-a',
      );
      final loaded = _session(
        id: 'b',
        title: 'QA 9485',
        source: 'mobile',
        updatedAt: 20,
      );
      final other = _session(
        id: 'c',
        title: 'Unrelated',
        source: 'mobile',
        updatedAt: 30,
      );

      bool matches(Session s) =>
          sessionMatchesSearchText(s, '9485', title: s.title);
      expect(matches(loaded), isTrue);
      expect(matches(other), isFalse);
      expect(
        appendLoadedSearchMatches([
          hit,
        ], [sameLineage, loaded, other].where(matches)).map((s) => s.id),
        ['tip-a', 'b'],
      );
    },
  );

  test('loaded matches of one lineage collapse to its newest tip when the '
      'server returns no hit', () {
    final oldSegment = Session(
      id: 'root-a',
      title: 'QA 9485',
      model: 'm',
      source: 'mobile',
      messageCount: 2,
      isActive: false,
      preview: '',
      startedAt: 1,
      updatedAt: 5,
    );
    final tip = Session(
      id: 'tip-a',
      title: 'QA 9485',
      model: 'm',
      source: 'mobile',
      messageCount: 4,
      isActive: true,
      preview: '',
      startedAt: 6,
      updatedAt: 20,
      lineageRootId: 'root-a',
      lineageIds: const ['root-a', 'tip-a'],
    );

    bool matches(Session s) =>
        sessionMatchesSearchText(s, '9485', title: s.title);
    expect(matches(oldSegment) && matches(tip), isTrue);
    expect(
      appendLoadedSearchMatches(
        const [],
        [oldSegment, tip].where(matches),
      ).map((s) => s.id),
      ['tip-a'],
    );
  });

  test(
    'equal timestamps still collapse a lineage to its tip, in any order',
    () {
      final root = Session(
        id: 'root-a',
        title: 'QA 9485',
        model: 'm',
        source: 'mobile',
        messageCount: 2,
        isActive: false,
        preview: '',
        startedAt: 1,
        updatedAt: 20,
      );
      final tip = Session(
        id: 'tip-a',
        title: 'QA 9485',
        model: 'm',
        source: 'mobile',
        messageCount: 4,
        isActive: false,
        preview: '',
        startedAt: 1,
        updatedAt: 20,
        lineageRootId: 'root-a',
        lineageIds: const ['root-a', 'tip-a'],
      );
      expect(root.lastActivityAt, tip.lastActivityAt);

      for (final order in [
        [root, tip],
        [tip, root],
      ]) {
        expect(appendLoadedSearchMatches(const [], order).map((s) => s.id), [
          'tip-a',
        ], reason: order.map((s) => s.id).join(' → '));
      }
    },
  );

  test('a new draft is included when no remote session has its id', () {
    final freshDraft = _session(
      id: 'mob-2-fresh',
      title: 'Fresh draft',
      source: 'mobile-draft',
      updatedAt: 20,
    );

    final merged = mergeRemoteSessionsWithDrafts(const [], [freshDraft]);

    expect(merged.single.id, freshDraft.id);
    expect(merged.single.isDraftOnly, isTrue);
    expect(merged.single.hasLocalDraft, isTrue);
  });

  test('same opaque id in two profiles never deduplicates across owners', () {
    // Id provisional: es el caso en que dos perfiles pueden compartir el mismo
    // id de borrador (cada owner tiene su propio espacio de ids `mob-*`).
    final remote = _session(
      id: 'mob-shared-id',
      title: 'Remote coding',
      source: 'gateway',
      updatedAt: 10,
      profile: 'coding',
    );
    final otherProfileDraft = _session(
      id: 'mob-shared-id',
      title: 'Draft research',
      source: 'mobile-draft',
      updatedAt: 20,
      profile: 'research',
    );

    final merged = mergeRemoteSessionsWithDrafts([remote], [otherProfileDraft]);

    expect(merged, hasLength(2));
    expect(merged.map((session) => session.profile), {'coding', 'research'});
    expect(
      merged.firstWhere((session) => session.profile == 'coding').hasLocalDraft,
      isFalse,
    );
    expect(
      merged
          .firstWhere((session) => session.profile == 'research')
          .hasLocalDraft,
      isTrue,
    );
  });

  testWidgets(
    'draft invalidation: save and clear reload badges without refresh',
    (tester) async {
      final values = <String, String>{};
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'readAll':
            return Map<String, String>.of(values);
          case 'read':
            return values[args!['key']];
          case 'write':
            values[args!['key'] as String] = args['value'] as String;
          case 'delete':
            values.remove(args!['key']);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final manager = await ConnectionManager.create(prefs);
      final remote = _session(
        id: 'canonical-badge',
        title: 'Real conversation',
        source: 'mobile',
        updatedAt: 1,
      );
      final client = _SessionListApiClient([remote]);
      final connection = SavedConnection(
        id: 'conn-merge',
        label: 'QA',
        host: 'hermes.test',
        port: 443,
        apiKey: '',
        useHttps: true,
        kind: InstanceKind.vps,
      );
      await tester.pumpWidget(
        _host(
          SessionListScreen(
            connection: connection,
            connManager: manager,
            clientOverride: client,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final badge = find.byKey(const ValueKey('session-draft-canonical-badge'));
      expect(badge, findsNothing);
      final store = ChatDraftStore(prefs);
      await store.save(
        connection.id,
        'canonical-badge',
        'unsent text',
        const [],
      );
      await tester.pumpAndSettle();
      expect(badge, findsOneWidget);
      expect(find.text('unsent text'), findsNothing);
      expect(find.text('Real conversation'), findsWidgets);
      await store.clear(connection.id, 'canonical-badge');
      await tester.pumpAndSettle();
      expect(badge, findsNothing);
      expect(find.text('Real conversation'), findsWidgets);
      await store.save(
        connection.id,
        'canonical-badge',
        'offline draft',
        const [],
      );
      await tester.pumpAndSettle();
      expect(badge, findsOneWidget);
      client.healthy = false;
      await store.clear(connection.id, 'canonical-badge');
      await tester.pumpAndSettle();
      expect(
        badge,
        findsNothing,
        reason: 'offline clear must retire cached badges',
      );
      expect(find.text('Real conversation'), findsWidgets);
      final readsBeforeNeighbors = client.sessionReads;
      await store.save(
        'other-connection',
        'canonical-badge',
        'neighbor',
        const [],
      );
      await store.save(
        connection.id,
        'canonical-badge',
        'other owner',
        const [],
        profile: 'work',
      );
      await tester.pumpAndSettle();
      expect(client.sessionReads, readsBeforeNeighbors);
      expect(badge, findsNothing);
      client.healthy = true;
      final navigator = Navigator.of(
        tester.element(find.byType(SessionListScreen)),
      );
      navigator.push(MaterialPageRoute<void>(builder: (_) => const SizedBox()));
      await tester.pumpAndSettle();
      await store.save(
        connection.id,
        'canonical-badge',
        'saved under chat',
        const [],
      );
      await tester.pumpAndSettle();
      expect(client.sessionReads, readsBeforeNeighbors);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(
        badge,
        findsOneWidget,
        reason: 'returning route reloads local drafts',
      );
      await store.clear(connection.id, 'canonical-badge');
      await tester.pumpAndSettle();
      expect(badge, findsNothing);
    },
  );

  testWidgets(
    'the list keeps remote metadata during fetch and an offline blip',
    (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final secureStore = <String, String>{};
      final drafts = <String, String>{
        ChatDraftStore.keyForTesting(
          'conn-merge',
          'shared-id',
          profile: 'default',
        ): jsonEncode({
          'savedAt': now,
          'text': 'Newer draft title',
          'attachments': const [],
        }),
        ChatDraftStore.keyForTesting(
          'conn-merge',
          'mob-draft-only',
          profile: 'default',
        ): jsonEncode({
          'savedAt': now,
          'text': 'Draft only title',
          'attachments': const [],
        }),
      };
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async {
              switch (call.method) {
                case 'readAll':
                  return Map<String, String>.of(secureStore);
                case 'read':
                  return secureStore[(call.arguments as Map)['key']];
                case 'write':
                  final args = call.arguments as Map;
                  secureStore[args['key'] as String] = args['value'] as String;
                case 'delete':
                  secureStore.remove((call.arguments as Map)['key']);
              }
              return null;
            },
          );
      addTearDown(
        () => TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(
                'plugins.it_nomads.com/flutter_secure_storage',
              ),
              null,
            ),
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final manager = await ConnectionManager.create(prefs);
      secureStore.addAll(drafts);
      final remote = _session(
        id: 'shared-id',
        title: 'Authoritative remote title',
        source: 'mobile',
        updatedAt: 1,
      );
      final client = _SessionListApiClient([remote]);
      final connection = SavedConnection(
        id: 'conn-merge',
        label: 'QA',
        host: 'hermes.test',
        port: 443,
        apiKey: 'test-key',
        useHttps: true,
        kind: InstanceKind.vps,
      );

      await tester.pumpWidget(
        _host(
          SessionListScreen(
            connection: connection,
            connManager: manager,
            clientOverride: client,
          ),
        ),
      );
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.text('Draft only title').evaluate().isNotEmpty) break;
      }

      expect(find.text('Authoritative remote title'), findsWidgets);
      expect(find.text('Newer draft title'), findsNothing);
      expect(find.text('Draft only title'), findsWidgets);
      expect(find.byKey(const ValueKey('session-draft-shared-id')), findsOne);
      expect(
        find.byKey(const ValueKey('session-draft-mob-draft-only')),
        findsOne,
      );

      client.healthy = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Authoritative remote title'), findsWidgets);
      expect(find.text('Newer draft title'), findsNothing);
      expect(find.text('Draft only title'), findsWidgets);
      expect(find.byKey(const ValueKey('session-draft-shared-id')), findsOne);
      expect(
        find.byKey(const ValueKey('session-draft-mob-draft-only')),
        findsOne,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a draft of an archived conversation does not come back as a row',
    (tester) async {
      final values = <String, String>{};
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'readAll':
            return Map<String, String>.of(values);
          case 'read':
            return values[args!['key']];
          case 'write':
            values[args!['key'] as String] = args['value'] as String;
          case 'delete':
            values.remove(args!['key']);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final manager = await ConnectionManager.create(prefs);
      // El servidor no lista `archived-id`: así responde `archived=exclude`
      // para una conversación archivada con el compositor lleno.
      final client = _SessionListApiClient([
        _session(
          id: 'kept-id',
          title: 'Kept conversation',
          source: 'mobile',
          updatedAt: 1,
        ),
      ]);
      final connection = SavedConnection(
        id: 'conn-merge',
        label: 'QA',
        host: 'hermes.test',
        port: 443,
        apiKey: 'test-key',
        useHttps: true,
        kind: InstanceKind.vps,
      );
      final store = ChatDraftStore(prefs);
      await store.save(
        connection.id,
        'archived-id',
        'text kept aside',
        const [],
      );
      await tester.pumpWidget(
        _host(
          SessionListScreen(
            connection: connection,
            connManager: manager,
            clientOverride: client,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Kept conversation'), findsWidgets);
      expect(find.text('text kept aside'), findsNothing);
      expect(
        find.byKey(const ValueKey('session-draft-archived-id')),
        findsNothing,
      );
      // El texto no se pierde: el compositor lo recupera al desarchivar.
      final kept = await store.load(
        connection.id,
        'archived-id',
        profile: 'default',
      );
      expect(kept.text, 'text kept aside');
    },
  );

  // PR #241 sobre 1.5.0: la lista ya agrupa en EN VIVO / SIN LEER / FIJADAS
  // y fechas. El borrador de una conversación archivada no entra en ningún
  // bloque (tampoco en «SIN LEER», que sí pinta la no leída que el servidor
  // lista) y el de un chat provisional `mob-*` sigue saliendo como fila.
  testWidgets('with an unread row on screen, an archived draft is in no block '
      'and a provisional mob-* draft still is', (tester) async {
    final values = <String, String>{};
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final args = call.arguments as Map?;
      switch (call.method) {
        case 'readAll':
          return Map<String, String>.of(values);
        case 'read':
          return values[args!['key']];
        case 'write':
          values[args!['key'] as String] = args['value'] as String;
        case 'delete':
          values.remove(args!['key']);
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    final client = _SessionListApiClient([
      _session(
        id: 'unread-id',
        title: 'Unread conversation',
        source: 'mobile',
        updatedAt: 2,
      ).copyWith(unread: true),
      _session(
        id: 'kept-id',
        title: 'Kept conversation',
        source: 'mobile',
        updatedAt: 1,
      ).copyWith(unread: false),
    ]);
    final connection = SavedConnection(
      id: 'conn-merge',
      label: 'QA',
      host: 'hermes.test',
      port: 443,
      apiKey: 'test-key',
      useHttps: true,
      kind: InstanceKind.vps,
    );
    final store = ChatDraftStore(prefs);
    await store.save(connection.id, 'archived-id', 'archived aside', const []);
    await store.save(connection.id, 'mob-1-new', 'brand new chat', const []);
    await tester.pumpWidget(
      _host(
        SessionListScreen(
          connection: connection,
          connManager: manager,
          clientOverride: client,
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The server's unread row is there and says so (v3: «New» on its
    // right; no «UNREAD» block any more).
    expect(
      find.byKey(const ValueKey('session-status-new-unread-id')),
      findsOneWidget,
    );
    expect(find.text('Unread conversation'), findsWidgets);
    expect(find.text('Kept conversation'), findsWidgets);
    // The archived conversation's draft: no row, in no block.
    expect(find.text('archived aside'), findsNothing);
    expect(
      find.byKey(const ValueKey('session-draft-archived-id')),
      findsNothing,
    );
    // A chat the server has never seen still stands on its draft.
    expect(find.byKey(const ValueKey('session-draft-mob-1-new')), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local search still updates the memoized session view', (
    tester,
  ) async {
    final values = <String, String>{};
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final args = call.arguments as Map?;
      switch (call.method) {
        case 'readAll':
          return Map<String, String>.of(values);
        case 'read':
          return values[args!['key']];
        case 'write':
          values[args!['key'] as String] = args['value'] as String;
        case 'delete':
          values.remove(args!['key']);
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    final client = _SessionListApiClient([
      _session(
        id: 'alpha',
        title: 'Alpha plan',
        source: 'mobile',
        updatedAt: 2,
      ),
      _session(id: 'beta', title: 'Beta notes', source: 'mobile', updatedAt: 1),
    ]);
    final connection = SavedConnection(
      id: 'conn-merge',
      label: 'QA',
      host: 'hermes.test',
      port: 443,
      apiKey: 'test-key',
      useHttps: true,
      kind: InstanceKind.vps,
    );
    await tester.pumpWidget(
      _host(
        SessionListScreen(
          connection: connection,
          connManager: manager,
          clientOverride: client,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha plan'), findsWidgets);
    expect(find.text('Beta notes'), findsWidgets);

    await tester.enterText(find.byType(TextField), 'beta');
    await tester.pump();
    expect(find.text('Alpha plan'), findsNothing);
    expect(find.text('Beta notes'), findsWidgets);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('Alpha plan'), findsWidgets);
  });
}
