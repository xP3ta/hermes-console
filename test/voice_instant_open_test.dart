// Abrir al instante (el propietario, 8 dic: «deberías abrir todo al toque perfecto, no
// las cargas esas»). Ajustes › Voz ya pintaba al abrir lo último que la app
// sabe (ajustes locales, la última configuración de voz leída), pero su
// primer bloque, «Modelo de la voz», enseñaba «…» hasta que llegaban
// `/api/model/auxiliary` y `/api/model/options`, también al reabrir. Ahora
// pinta el último modelo leído de esa instancia y ese perfil, guardado en el
// teléfono (ScreenSnapshots, sellado), y la lectura refresca detrás. Nada se
// cambia desde lo guardado hasta que una lectura lo confirma.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/design/hermes_design.dart'
    show HermesModelGroup;
import 'package:hermes_android/core/screens/voice_settings_screen.dart';
import 'package:hermes_android/core/services/cold_start_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/screen_snapshots.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/voice/voice_service.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/voice_model_block.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cs1215_cold_start_store_test.dart' show MemoryColdStartStorage;

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Server',
  host: 'hermes-demo.local',
  port: 8642,
  apiKey: '',
  dashboardUrl: 'http://hermes-demo.local:9119',
);

/// A Dashboard that answers [model] as the voice's model; with [gate] every
/// answer waits for it, and with [down] the model reads fail.
DashboardClient _dashboard({
  String model = 'gpt-6-luna',
  Completer<void>? gate,
  bool down = false,
}) => DashboardClient(
  host: 'hermes-demo.local',
  manualToken: 'test-token',
  httpClientOverride: MockClient((request) async {
    if (gate != null) await gate.future;
    final path = request.url.path;
    if (down && path.startsWith('/api/model/')) {
      return http.Response('{}', 500);
    }
    if (path == '/api/model/auxiliary') {
      return http.Response(
        jsonEncode({
          'main': {'provider': 'codex', 'model': 'gpt-6.1-sol'},
          'tasks': [
            {
              'task': 'voice_chat',
              'provider': 'codex',
              'model': model,
              'reasoning_effort': 'low',
            },
          ],
        }),
        200,
      );
    }
    if (path == '/api/model/options') {
      return http.Response(
        jsonEncode({
          'providers': [
            {
              'slug': 'codex',
              'name': 'OpenAI Codex',
              'authenticated': true,
              'models': ['gpt-6-luna', 'gpt-6.1-sol'],
            },
          ],
        }),
        200,
      );
    }
    return http.Response('{}', 404);
  }),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));

String _modelName(WidgetTester tester) =>
    tester.widget<Text>(_key('voice-model-name')).data!;

class _Source implements VoiceModelSource {
  _Source(this.model);

  final String model;
  bool fail = false;

  @override
  Future<VoiceModelChoice> load() async {
    if (fail) throw StateError('synthetic: down');
    return VoiceModelChoice(
      provider: 'codex',
      model: model,
      reasoning: 'low',
      groups: const [
        HermesModelGroup(slug: 'codex', name: 'OpenAI Codex', models: []),
      ],
    );
  }

  @override
  Future<void> choose({required String provider, required String model}) =>
      Future.value();

  @override
  Future<void> setReasoning(VoiceModelChoice current, String effort) =>
      Future.value();
}

void main() {
  late MemoryColdStartStorage disk;
  late SharedPreferences prefs;

  setUp(() async {
    disk = MemoryColdStartStorage();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });
  tearDown(() => ScreenSnapshots.store = null);

  // Made inside each test, so its queue runs in the test's (fake) zone.
  void launch() => ScreenSnapshots.store = ColdStartStore(storage: disk);

  Future<void> open(
    WidgetTester tester,
    DashboardClient dashboard, {
    String connection = 'demo-node',
    String? profile,
  }) async {
    final voice = VoiceService(prefs, SecureStorage());
    addTearDown(voice.dispose);
    addTearDown(dashboard.close);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.fromId('dark'),
        home: VoiceSettingsScreen(
          voiceService: voice,
          connection: _connection(connection),
          preferences: prefs,
          dashboardClientFactory: (_) => dashboard,
          profile: profile,
        ),
      ),
    );
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  }

  /// One opening whose read landed, then a relaunch: nothing in memory,
  /// the phone's snapshots warmed as launch does (active connection and
  /// profile).
  Future<void> readThenRelaunch(WidgetTester tester, {String? profile}) async {
    launch();
    await open(tester, _dashboard(), profile: profile);
    await _settle(tester);
    expect(_modelName(tester), 'gpt-6-luna');
    await close(tester);
    launch();
    unawaited(
      ScreenSnapshots.store!.warmScreens(
        connectionId: 'demo-node',
        profile: profile ?? 'default',
      ),
    );
    await _settle(tester);
  }

  group('FASE 1: el primer frame de Voz con todas las lecturas pendientes', () {
    testWidgets('el primer frame ya enseña las filas de Voz (Dictado, Voz de '
        'las respuestas) sin esperar a ninguna lectura; sin nada leído '
        'nunca, «Modelo de la voz» espera con «…»', (tester) async {
      launch();
      final gate = Completer<void>();
      await open(tester, _dashboard(gate: gate));
      expect(_key('voice_main_list'), findsOneWidget);
      expect(_key('voice_main_dictation'), findsOneWidget);
      expect(_key('voice_main_reply_voice'), findsOneWidget);
      expect(_key('voice_model_block'), findsOneWidget);
      expect(_modelName(tester), '…');
      expect(find.byType(CircularProgressIndicator), findsNothing);
      gate.complete();
      await _settle(tester);
      expect(_modelName(tester), 'gpt-6-luna');
    });

    testWidgets('la primera vez tras arrancar, el primer frame enseña el '
        'último modelo de la voz, no «…», con la lectura pendiente', (
      tester,
    ) async {
      await readThenRelaunch(tester);
      final gate = Completer<void>();
      await open(tester, _dashboard(gate: gate, model: 'gpt-6.1-sol'));
      expect(_modelName(tester), 'gpt-6-luna');
      expect(_key('voice-model-reasoning'), findsOneWidget);
      // Nothing is written from what was kept: «Cambiar» waits for the read.
      await tester.tap(_key('voice-model-change'));
      await tester.pump();
      expect(_key('voice-model-picker'), findsNothing);
      gate.complete();
      await _settle(tester);
      expect(_modelName(tester), 'gpt-6.1-sol');
      expect(_key('voice-model-stale'), findsNothing);
    });

    testWidgets('al reabrir sin reiniciar, el primer frame enseña el último '
        'modelo, no «…», con la lectura pendiente', (tester) async {
      launch();
      await open(tester, _dashboard());
      await _settle(tester);
      await close(tester);
      final gate = Completer<void>();
      await open(tester, _dashboard(gate: gate));
      expect(_modelName(tester), 'gpt-6-luna');
      gate.complete();
      await _settle(tester);
      expect(_modelName(tester), 'gpt-6-luna');
    });
  });

  testWidgets('si la primera lectura falla, se ve su error como antes: lo '
      'guardado no prueba que el servidor responda', (tester) async {
    await readThenRelaunch(tester);
    await open(tester, _dashboard(down: true));
    expect(_modelName(tester), 'gpt-6-luna');
    await _settle(tester);
    expect(_modelName(tester), '—');
    expect(find.text('No se pudo leer el modelo de la voz.'), findsOneWidget);
    expect(_key('voice-model-stale'), findsNothing);
  });

  testWidgets('un refresco fallido tras una lectura confirmada conserva el '
      'modelo con un aviso discreto', (tester) async {
    Widget block(VoiceModelSource source) => MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      theme: AppTheme.fromId('dark'),
      home: Scaffold(body: VoiceModelBlock(source: source)),
    );
    await tester.pumpWidget(block(_Source('gpt-6-luna')));
    await _settle(tester);
    expect(_modelName(tester), 'gpt-6-luna');
    // Models was opened and closed: a new source reads it again, and fails.
    await tester.pumpWidget(block(_Source('gpt-6-luna')..fail = true));
    await _settle(tester);
    expect(_modelName(tester), 'gpt-6-luna');
    expect(
      find.text(
        'No se pudo leer el modelo de la voz. Se conserva la última vista.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('no cruza: el modelo guardado de otro perfil o de otra '
      'instancia no se pinta', (tester) async {
    await readThenRelaunch(tester, profile: 'ops');
    final gate = Completer<void>();
    await open(tester, _dashboard(gate: gate), profile: 'research');
    await _settle(tester);
    expect(_modelName(tester), '…');
    await close(tester);

    await open(
      tester,
      _dashboard(gate: gate),
      connection: 'other-node',
      profile: 'ops',
    );
    await _settle(tester);
    expect(_modelName(tester), '…');
    gate.complete();
    await _settle(tester);
  });
}
