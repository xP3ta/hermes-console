import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/chat_draft_store.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/sealed_local_files.dart';
import 'package:hermes_android/core/services/session_archive.dart';
import 'package:hermes_android/core/services/session_swipe_prefs.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_sealed_files.dart';
import 'support/test_api_client.dart';

/// Conversations keeps per-session state on the server, as Desktop: the
/// unread dot and the read toggle follow the server's `unread`, and a rename
/// is a PATCH title.
const _connectionId = 'conn-state-sync';

Map<String, dynamic> _row(
  String id, {
  String title = 'Plan',
  bool? unread,
  int lastActive = 20,
  String source = 'cli',
}) => {
  'id': id,
  '_lineage_root_id': id,
  'title': title,
  'preview': '',
  'model': 'model-a',
  'source': source,
  'message_count': 4,
  'is_active': false,
  'started_at': lastActive - 10,
  'ended_at': lastActive - 1,
  'last_active': lastActive,
  'archived': false,
  'hidden': 0,
  'unread': ?unread,
  'profile': 'default',
};

SavedConnection _connection() => SavedConnection(
  id: _connectionId,
  label: 'State sync QA',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'key',
  dashboardUrl: 'http://127.0.0.1:9119',
  kind: InstanceKind.vps,
);

ApiClient _gateway() => testApiClient(
  baseUrl: 'http://127.0.0.1:8642',
  connectionId: _connectionId,
  httpClient: MockClient((request) async {
    if (request.url.path == '/api/status' ||
        request.url.path == '/api/sessions') {
      return http.Response('{}', 200);
    }
    return http.Response('{}', 404);
  }),
);

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 80; attempt++) {
    await tester.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final secureValues = <String, String>{};
  var bulkReads = 0;
  // Reads of a stored draft: its sealed file (or an entry an older version
  // left). The list reads everything in secure storage once (to index what
  // an older version stored) and the draft files from then on.
  var draftReads = 0;
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secureValues.clear();
    bulkReads = 0;
    draftReads = 0;
    MemorySealedFileIo.of(SealedLocalFiles.drafts)
      ..resetHooks()
      ..beforeRead = (_) async {
        draftReads++;
      };
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          final args = call.arguments is Map
              ? Map<Object?, Object?>.from(call.arguments as Map)
              : const <Object?, Object?>{};
          switch (call.method) {
            case 'write':
              secureValues[args['key'] as String] = args['value'] as String;
              return null;
            case 'read':
              if ('${args['key']}'.startsWith('chat_draft_v3.')) draftReads++;
              return secureValues[args['key']];
            case 'readAll':
              bulkReads++;
              return Map<String, String>.of(secureValues);
            case 'delete':
              secureValues.remove(args['key']);
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  Future<List<http.Request>> pump(
    WidgetTester tester,
    List<Map<String, dynamic>> rows, {
    Map<String, String> draftFixtures = const {},
  }) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final patches = <http.Request>[];
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    // Drafts this version stored: sealed files.
    for (final MapEntry(:key, :value) in draftFixtures.entries) {
      SealedValues(secureValues)[key] = value;
    }
    final aggregate = GlobalActivityAggregate.inMemory();
    addTearDown(aggregate.dispose);
    final dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/sessions') {
          return http.Response(
            jsonEncode({
              'sessions': rows,
              'total': rows.length,
              'limit': 50,
              'offset': 0,
            }),
            200,
          );
        }
        if (request.method == 'PATCH') {
          patches.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          body.remove('profile');
          return http.Response(
            jsonEncode({'ok': true, 'title': body['title'] ?? 'Plan', ...body}),
            200,
          );
        }
        return http.Response('{}', 404);
      }),
    );
    final gateway = _gateway();
    final repository = SessionRepository(dashboard, gateway);
    addTearDown(() {
      repository.close();
      dashboard.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: SessionListScreen(
          clockOverride: _listNow,
          connection: _connection(),
          connManager: manager,
          clientOverride: gateway,
          repositoryOverride: repository,
          globalActivityOverride: aggregate,
        ),
      ),
    );
    return patches;
  }

  testWidgets(
    'AppLock SessionList reads nothing locked and renews the draft exactly once after unlock',
    (tester) async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool('app_lock_enabled', true);
      final lock = AppLockService(preferences);
      addTearDown(lock.releaseDisclosure);
      final key = ChatDraftStore.keyForTesting(
        _connectionId,
        'mob-synthetic-list',
      );
      await pump(
        tester,
        [],
        draftFixtures: {
          key: jsonEncode({
            'savedAt': DateTime.now().millisecondsSinceEpoch,
            'text': 'SYNTHETIC_LIST_DRAFT',
            'attachments': [],
          }),
        },
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(bulkReads, 0);
      expect(draftReads, 0);
      expect(find.text('SYNTHETIC_LIST_DRAFT'), findsNothing);
      lock.unlock();
      await _pumpUntil(tester, find.text('SYNTHETIC_LIST_DRAFT'));
      expect(find.text('SYNTHETIC_LIST_DRAFT'), findsOneWidget);
      expect(bulkReads, 1);
      expect(draftReads, 1);
      lock.lockNow();
      await tester.pump();
      expect(
        find.text('SYNTHETIC_LIST_DRAFT', skipOffstage: false),
        findsNothing,
      );
      lock.unlock();
      await _pumpUntil(tester, find.text('SYNTHETIC_LIST_DRAFT'));
      // Renewed exactly once more, by name: no second read of everything.
      expect(bulkReads, 1);
      expect(draftReads, 2);
      expect(find.text('SYNTHETIC_LIST_DRAFT'), findsOneWidget);
      expect(
        jsonDecode(SealedValues(secureValues)[key]!)['text'],
        'SYNTHETIC_LIST_DRAFT',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('the unread dot and the row toggle follow the server', (
    tester,
  ) async {
    final patches = await pump(tester, [
      _row('s1', title: 'Unread plan', unread: true),
      _row('s2', title: 'Legacy plan'),
    ]);
    await _pumpUntil(tester, find.byKey(const ValueKey('session-unread-s1')));
    expect(find.byKey(const ValueKey('session-unread-s2')), findsNothing);

    await tester.longPress(find.text('Unread plan'));
    await tester.pumpAndSettle();
    expect(find.text('Marcar como leído'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('session-menu-unread')));
    await tester.pumpAndSettle();
    expect(jsonDecode(patches.single.body), {
      'unread': false,
      'profile': 'default',
    });
    expect(patches.single.url.path, '/api/sessions/s1');
    expect(find.byKey(const ValueKey('session-unread-s1')), findsNothing);

    // A server that does not publish read state offers no toggle.
    await tester.longPress(find.text('Legacy plan'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('session-menu-unread')), findsNothing);
  });

  // el propietario, 08-dic: «en conversaciones se pueda ver de primeras las
  // conversaciones no leídas». v3 (09-dic, maqueta aprobada, estilo T3):
  // no salta de bloque al cambiar de estado: cada chat se queda en su sitio
  // (por fecha) y dice «Nuevo» a la derecha; el filtro «Sin leer» de arriba
  // las reúne, con su cuenta; leída, la fila no se mueve.
  testWidgets('v3: las sin leer se quedan en su sitio, una vez; el filtro '
      '«Sin leer» las reúne con su cuenta; leída, no se mueve', (tester) async {
    final rows = [
      _row('r1', title: 'Leida uno', unread: false, lastActive: 50),
      _row('u1', title: 'Pendiente uno', unread: true, lastActive: 40),
      _row('r2', title: 'Leida dos', unread: false, lastActive: 30),
      _row('u2', title: 'Pendiente dos', unread: true, lastActive: 20),
      _row('r3', title: 'Leida tres', unread: false, lastActive: 10),
      // An automation run, unread: «Chats» leaves it out, «SIN LEER» too.
      _row(
        'c1',
        title: 'Informe nocturno',
        unread: true,
        lastActive: 45,
        source: 'cron',
      ),
    ];
    await pump(tester, rows);
    await _pumpUntil(tester, find.text('Leida tres'));
    await tester.pumpAndSettle();

    Finder chip(String text) => find.descendant(
      of: find.byKey(const ValueKey('session-quick-unread')),
      matching: find.text(text),
    );
    expect(chip('Sin leer · 2'), findsOneWidget);
    expect(find.text('SIN LEER'), findsNothing);
    double y(String title) => tester.getTopLeft(find.text(title)).dy;
    const order = [
      'Leida uno',
      'Pendiente uno',
      'Leida dos',
      'Pendiente dos',
      'Leida tres',
    ];
    void inPlace() {
      for (final title in order) {
        expect(find.text(title, skipOffstage: false), findsOneWidget);
      }
      for (var i = 1; i < order.length; i++) {
        expect(y(order[i - 1]), lessThan(y(order[i])), reason: order[i]);
      }
    }

    inPlace();
    expect(find.text('Informe nocturno', skipOffstage: false), findsNothing);
    expect(find.byKey(const ValueKey('session-status-new-u1')), findsOneWidget);

    // Opened: read, the row stays where it was; the count goes down.
    final prefs = await SharedPreferences.getInstance();
    final archive = await SessionArchive.load(prefs, _connectionId);
    await archive.markSessionReadOnOpen(Session.fromJson(rows[1]));
    await tester.pumpAndSettle();
    expect(chip('Sin leer · 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('session-status-new-u1')), findsNothing);
    inPlace();

    // The filter keeps only the unread one.
    await tester.tap(find.byKey(const ValueKey('session-quick-unread')));
    await tester.pumpAndSettle();
    expect(find.text('Pendiente dos'), findsOneWidget);
    expect(find.text('Pendiente uno'), findsNothing);
    expect(find.text('Leida uno'), findsNothing);

    // None left: the chip has no count; the filter shows nothing.
    await archive.markSessionReadOnOpen(Session.fromJson(rows[3]));
    await tester.pumpAndSettle();
    expect(chip('Sin leer'), findsOneWidget);
    expect(find.text('Pendiente dos'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('session-quick-all')));
    await tester.pumpAndSettle();
    inPlace();
  });

  // PR #244 sobre 1.5.0: con «Deslizar para archivar» encendido, una fila
  // sin leer deslizada a la derecha se archiva (PATCH archived) y sale de
  // la lista y de la cuenta de «Sin leer»; nunca se borra ni se fija.
  testWidgets('con «Deslizar para archivar», una fila sin leer archivada '
      'sale de la lista y de la cuenta', (tester) async {
    await SessionSwipePrefs.load(await SharedPreferences.getInstance());
    addTearDown(() => SessionSwipePrefs.debugUse(null));
    await SessionSwipePrefs.shared.setArchivesOnSwipe(true);
    final rows = [
      _row('r1', title: 'Leida uno', unread: false, lastActive: 50),
      _row('u1', title: 'Pendiente uno', unread: true, lastActive: 40),
      _row('u2', title: 'Pendiente dos', unread: true, lastActive: 20),
    ];
    final patches = await pump(tester, rows);
    await _pumpUntil(tester, find.text('Pendiente dos'));
    await tester.pumpAndSettle();
    Finder chip(String text) => find.descendant(
      of: find.byKey(const ValueKey('session-quick-unread')),
      matching: find.text(text),
    );
    expect(chip('Sin leer · 2'), findsOneWidget);

    await tester.drag(find.text('Pendiente uno'), const Offset(400, 0));
    await tester.pumpAndSettle();

    expect(patches, hasLength(1));
    final body = jsonDecode(patches.single.body) as Map<String, dynamic>;
    expect(body['archived'], isTrue);
    // Archivar quita la chincheta en la misma escritura (setArchived); el
    // gesto nunca fija.
    expect(body['pinned'] ?? false, isFalse);
    expect(patches.single.method, 'PATCH');
    expect(find.text('Pendiente uno', skipOffstage: false), findsNothing);
    expect(chip('Sin leer · 1'), findsOneWidget);
    expect(find.text('Pendiente dos'), findsOneWidget);
    expect(find.text('Leida uno'), findsOneWidget);
  });

  testWidgets('a rename is a PATCH title and the row shows it', (tester) async {
    final patches = await pump(tester, [_row('s1', title: 'Old name')]);
    await _pumpUntil(tester, find.text('Old name'));

    await tester.longPress(find.text('Old name'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cambiar título'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('session-title-editor-field')),
      'New name',
    );
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();

    expect(jsonDecode(patches.single.body), {
      'title': 'New name',
      'profile': 'default',
    });
    expect(find.text('New name'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('session_titles_$_connectionId') ?? [], isEmpty);
    final archive = await SessionArchive.load(prefs, _connectionId);
    await archive.remoteStateSettled;
  });
}

/// L11: the list's clock at its fixtures' time. Closed chats older than a
/// week on that clock fold into «Terminados»; these rows are recent there.
DateTime _listNow() => DateTime.fromMillisecondsSinceEpoch(3600 * 1000);
