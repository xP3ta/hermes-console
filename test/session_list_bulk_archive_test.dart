import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/global_activity_aggregate.dart';
import 'package:hermes_android/core/services/session_repository.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_api_client.dart';

/// Conversations: archiving several sessions at once.
const _connectionId = 'conn-bulk-archive';

/// A Dashboard that archives per session; the ids of [refused] answer 500.
class _Server {
  _Server(this.rows);

  final Map<String, Map<String, dynamic>> rows;
  final List<String> patched = [];
  Set<String> refused = {};

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    if (request.method == 'GET' && path == '/api/sessions') {
      final archivedOnly = request.url.queryParameters['archived'] == 'only';
      final listed = [
        for (final row in rows.values)
          if ((row['archived'] == true) == archivedOnly) row,
      ];
      return http.Response(
        jsonEncode({
          'sessions': listed,
          'total': listed.length,
          'limit': 50,
          'offset': 0,
        }),
        200,
      );
    }
    if (request.method == 'PATCH' && path.startsWith('/api/sessions/')) {
      final id = path.substring('/api/sessions/'.length);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      patched.add(id);
      if (refused.contains(id)) return http.Response('{}', 500);
      rows[id]!['archived'] = body['archived'];
      return http.Response(jsonEncode({'ok': true, ...body}), 200);
    }
    return http.Response('{}', 404);
  }
}

Map<String, dynamic> _row(String id, String title) => {
  'id': id,
  '_lineage_root_id': id,
  'title': title,
  'preview': '',
  'model': 'model-a',
  'source': 'cli',
  'message_count': 4,
  'is_active': false,
  'started_at': 10,
  'ended_at': 19,
  'last_active': 20,
  'archived': false,
  'profile': 'default',
};

SavedConnection _connection() => SavedConnection(
  id: _connectionId,
  label: 'Bulk archive QA',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'k',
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

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async => null);
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  Future<void> pump(WidgetTester tester, _Server server) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final prefs = await SharedPreferences.getInstance();
    final manager = await ConnectionManager.create(prefs);
    final aggregate = GlobalActivityAggregate.inMemory();
    addTearDown(aggregate.dispose);
    final dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9119,
      manualToken: 'dashboard-token',
      httpClientOverride: MockClient(server.handle),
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
  }

  Future<void> startSelection(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Más opciones'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Seleccionar varias'));
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await _settle(tester);
  }

  Map<String, Map<String, dynamic>> threeRows() => {
    for (final id in ['s1', 's2', 's3']) id: _row(id, 'Chat $id'),
  };

  testWidgets('select all asks first; cancelling sends nothing', (
    tester,
  ) async {
    final server = _Server(threeRows());
    await pump(tester, server);
    await _pumpUntil(tester, find.text('Chat s1'));

    await startSelection(tester);
    expect(find.text('0 seleccionadas'), findsOneWidget);
    await tapKey(tester, 'session-selection-all');
    expect(find.text('3 seleccionadas'), findsOneWidget);
    await tapKey(tester, 'session-selection-apply');
    expect(find.text('¿Archivar 3 conversaciones?'), findsOneWidget);
    await tapKey(tester, 'session-bulk-cancel');
    expect(server.patched, isEmpty);
    expect(find.text('3 seleccionadas'), findsOneWidget);

    await tapKey(tester, 'session-selection-close');
    expect(find.byKey(const ValueKey('session-selection-count')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Hidden never acts on the archived rows it does not show '
      '(review 3 F1-7 D1)', (tester) async {
    final rows = threeRows();
    for (final row in rows.values) {
      row['archived'] = true;
    }
    final server = _Server(rows);
    await pump(tester, server);
    await _settle(tester);
    await tapKey(tester, 'session-filter-archived');
    await _pumpUntil(tester, find.text('Chat s1'));

    await startSelection(tester);
    await tapKey(tester, 'archive-view-hidden');
    expect(find.text('Chat s1'), findsNothing);
    final all = find.byKey(const ValueKey('session-selection-all'));
    if (all.evaluate().isNotEmpty) {
      await tapKey(tester, 'session-selection-all');
      expect(find.text('3 seleccionadas'), findsNothing);
      final apply = find.byKey(const ValueKey('session-selection-apply'));
      if (apply.evaluate().isNotEmpty) {
        await tapKey(tester, 'session-selection-apply');
        final confirm = find.byKey(const ValueKey('session-bulk-confirm'));
        if (confirm.evaluate().isNotEmpty) {
          await tapKey(tester, 'session-bulk-confirm');
        }
      }
    }
    await _settle(tester);
    expect(server.patched, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 8));
  });

  testWidgets('a failed row stays picked and can be retried', (tester) async {
    final server = _Server(threeRows())..refused = {'s2'};
    await pump(tester, server);
    await _pumpUntil(tester, find.text('Chat s1'));

    await startSelection(tester);
    await tester.tap(find.text('Chat s1'));
    await tester.tap(find.text('Chat s2'));
    await _settle(tester);
    expect(find.text('2 seleccionadas'), findsOneWidget);
    await tapKey(tester, 'session-selection-apply');
    await tapKey(tester, 'session-bulk-confirm');
    await _settle(tester);

    expect(server.patched, unorderedEquals(['s1', 's2']));
    expect(find.text('Chat s1'), findsNothing);
    expect(find.text('Chat s2'), findsOneWidget);
    expect(find.text('Chat s3'), findsOneWidget);
    expect(find.text('1 seleccionada'), findsOneWidget);
    expect(
      find.textContaining('No se pudo confirmar el cambio en 1 de 2'),
      findsOneWidget,
    );

    server.refused = {};
    // The error notice sits over the header while it lasts.
    await tester.pump(const Duration(seconds: 12));
    await _settle(tester);
    await tapKey(tester, 'session-selection-apply');
    await tapKey(tester, 'session-bulk-confirm');
    await _settle(tester);
    expect(server.patched.last, 's2');
    expect(find.text('Chat s2'), findsNothing);
    expect(find.byKey(const ValueKey('session-selection-count')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 8));
  });
}

/// L11: the list's clock at its fixtures' time. Closed chats older than a
/// week on that clock fold into «Terminados»; these rows are recent there.
DateTime _listNow() => DateTime.fromMillisecondsSinceEpoch(3600 * 1000);
