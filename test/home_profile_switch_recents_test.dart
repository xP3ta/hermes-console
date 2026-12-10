// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Al cambiar de perfil, Inicio vaciaba sus recientes y la
// tarjeta decía que no había chats hasta que llegaba la lectura del perfil
// nuevo: los recientes guardados en el teléfono (ColdStartStore) solo se
// pintaban en el arranque. Ahora pinta los del perfil nuevo al momento y la
// lectura los sustituye; nunca los del perfil anterior.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/instance_status_panel.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;
import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';

Session _row(String id, String title, String profile) => Session.tryParse({
  'id': id,
  'title': title,
  'source': 'cli',
  'message_count': 4,
  'preview': 'vista',
  'started_at': 1790000000,
  'last_active': 1790000100,
  if (profile != 'default') 'profile': profile,
})!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final secure = <String, String>{};
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          switch (call.method) {
            case 'read':
              return secure[args['key']];
            case 'write':
              secure[args['key'] as String] = args['value'] as String;
            case 'delete':
              secure.remove(args['key']);
            case 'readAll':
              return Map<String, String>.from(secure);
            case 'containsKey':
              return secure.containsKey(args['key']);
          }
          return null;
        });
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  testWidgets('al cambiar de perfil, los recientes guardados del perfil '
      'nuevo se pintan sin esperar a la lectura; nunca los del anterior', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final manager = (await tester.runAsync(
      () => ConnectionManager.create(prefs),
    ))!;
    await tester.runAsync(
      () => manager.saveConnection(
        'QA',
        '127.0.0.2',
        8642,
        'test-key',
        kind: InstanceKind.vps,
      ),
    );
    final connection = manager.getConnections().single;
    await tester.runAsync(() => manager.setActiveConnection(connection.id));
    final store = ColdStartStore(storage: MemoryColdStartStorage());
    for (final (profile, title) in const [
      ('default', 'Chat de default'),
      ('research', 'Chat de research'),
    ]) {
      await tester.runAsync(
        () => store.saveRecents(
          connectionId: connection.id,
          profile: profile,
          sessions: [_row('s-$profile', title, profile)],
        ),
      );
    }
    final chats = ActiveChatService(
      attachDesktopRuntimeOnLoad: false,
      compressionRestoreStore: testCompressionRestoreStore(),
      coldStartStore: store,
    );
    // The network never answers.
    final client = MockClient((_) => Completer<http.Response>().future);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        theme: AppTheme.fromId('dark'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: HomeDashboardScreen(
          connManager: manager,
          activeChatsOverride: chats,
          clientFactory: (conn) =>
              testApiClient(baseUrl: conn.baseUrl, httpClient: client),
          dashboardAuthProbe: (_) async => DashboardAuthCheck.ok,
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Chat de default'), findsOneWidget);

    await tester.runAsync(
      () => manager.setActiveProfile(connection.id, 'research'),
    );
    await tester.pump();
    expect(find.text('Chat de research'), findsOneWidget);
    expect(find.text('Chat de default'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    chats.dispose();
    await tester.pump(const Duration(seconds: 15));
  });
}
