// L15 · Tarjeta de noticia (estudio ChatGPT, «rich card» de citas).
//
// Formato fijado con lo que Hermes ya escribe (skill `grounded-citations`,
// respuesta real «Resumen de hoy» del 04-dic): una viñeta que abre con un
// titular en negrita de al menos tres palabras, sin dos puntos, y que termina
// en citas `[n]` que apuntan a una fuente `http(s)` de la misma respuesta.
// Hacen falta dos en la respuesta. Las respuestas técnicas reales con
// etiquetas en negrita («**Disponible:**») y enlaces siguen como hoy.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/models/tool_output.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/utils/byte_bounded_lru_cache.dart';
import 'package:hermes_android/core/widgets/chat/chat_markdown_body.dart';
import 'package:hermes_android/core/widgets/chat/chat_news_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_api_client.dart';

/// Trozo de la respuesta real de noticias del 04-dic (mismo formato).
const String _news = '''
Resumen de hoy, **viernes 4 de diciembre de 2026**.

## España

- **PP y Vox cierran el Gobierno de coalición.** Tras la reunión Feijóo–Abascal, acuerdan un mando político único de comunicación [2][3].
- **Detenido el hacker «Alcasec» en prisión** y un colaborador de televisión, en una operación por blanqueo [27][4].
- **Ola judicial y laboral:** 12 detenidos por narcotráfico en Vallecas; Cabify prepara un ERE [4][3].

## Internacional

- **Kyiv, tercer día consecutivo de ataques.** Un misil impactó el centro comercial Oasis [16][17].
- **Al menos 5 muertos en el centro nuclear federal de Sarov (Rusia)**, según el ministerio de Emergencias [26].
- **Una cita sin fuente listada en ningún sitio** del texto [5].

## Sources

[2] https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml
[3] https://elpais.com/ultimas-noticias
[4] https://elpais.com/actualidad
[16] https://apnews.com/article/c46876006df0b3579938a48d934652c6
[17] https://www.reuters.com/world/europe/russian-strike-kyiv-2026-12-03
[26] https://efe.com/mundo/2026-12-04/centro-nuclear-rusia-emergencia-victimas/
[27] https://efe.com/espana/2026-12-04/detenido-en-prision-hacker-alcasec/
''';

/// Respuesta técnica real (16-nov, Qwen4): etiquetas con dos puntos y citas.
const String _technical = '''
**Sí, ya salió Qwen4-Max, pero todavía no para descargar.** Alibaba lo ha anunciado hoy.[1]

- **Disponible:** mediante API en QwenCloud y en sus aplicaciones web.[1]
- **Para descargar:** las versiones pequeñas llegarán «próximamente».[1]

**Fuente:** [1] [Anuncio oficial de Alibaba](https://www.alibabacloud.com/blog/qwen4-max_603783).
''';

/// Respuesta medida al pedir «dame las noticias»: lista numerada con titular
/// en negrita, pero sin URLs ni sección «Fuentes».
const String _newsNumberedNoUrls = '''
Aquí tienes las principales noticias de hoy:

1. **PP y Vox cierran el Gobierno de coalición.** Tras la reunión Feijóo–Abascal, acuerdan un mando político único de comunicación.
2. **Detenido el hacker «Alcasec» en prisión.** Operación policial por blanqueo junto a un colaborador de televisión.
3. **Kyiv sufre su tercer día consecutivo de ataques.** Un misil impactó el centro comercial Oasis.
''';

/// Resultados de `web_search` del mismo turno (`tools/web_tools.py`), en orden
/// distinto al de la lista y con un resultado extra irrelevante.
const List<WebSearchResult> _turnSearchHits = [
  WebSearchResult(
    title: 'Previsión del tiempo hoy en Madrid y Barcelona',
    url: 'https://www.aemet.es/es/eltiempo/prediccion',
    description: 'Lluvias débiles en el norte peninsular.',
    position: 1,
  ),
  WebSearchResult(
    title: 'Tercer día consecutivo de ataques rusos en Kyiv',
    url: 'https://www.reuters.com/world/europe/russian-strike-kyiv-2026-12-03',
    description: 'Un misil impactó el centro comercial Oasis.',
    position: 2,
  ),
  WebSearchResult(
    title: 'PP y Vox cierran el Gobierno de coalición en España',
    url: 'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
    description: 'Feijóo y Abascal pactan un mando político único.',
    position: 3,
  ),
  WebSearchResult(
    title: 'Detenido en prisión el hacker Alcasec por blanqueo',
    url: 'https://efe.com/espana/2026-12-04/detenido-en-prision-hacker-alcasec/',
    description: 'También detenido un colaborador de televisión.',
    position: 4,
  ),
];

/// Respuesta técnica real (A1 mini): titulares largos, pero con enlaces en
/// el texto y sin citas numeradas.
const String _linkedSteps = '''
1. **Firmware 01.07.00.00 o superior** en la impresora. [Guía oficial](https://wiki.bambulab.com/en/a1/manual/ams-connection-guide)
2. **Soporte del hub impreso** — no viene en la caja ([modelo oficial](https://makerworld.com/en/models/1873419)).
''';

Widget _app(Widget child, {double width = 390}) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  theme: AppTheme.fromMode(AppThemeMode.dark),
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: home!,
  ),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: width,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  ),
);

List<ChatNewsItemPart> _items(List<ChatNewsSplitPart>? parts) =>
    (parts ?? const []).whereType<ChatNewsItemPart>().toList();

class _NewsIdleGateway
    implements HermesDesktopGateway, HermesDesktopSessionLifecycleGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();

  void emit(String type, [Map<String, dynamic> payload = const {}]) {
    _events.add(
      TuiGatewayEvent(
        type: type,
        sessionId: 'rt-l15-news',
        payload: payload,
      ),
    );
  }

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => true;

  @override
  Future<void> connect() async {}

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionBinding(
    runtimeSessionId: 'rt-l15-news',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async => DesktopSessionSnapshot(
    runtimeSessionId: 'rt-l15-news',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'rt-l15-news',
    storedSessionId: 'sess-l15-news',
    created: true,
  );

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {}

  @override
  Future<void> steer(String runtimeSessionId, String text) async {}

  @override
  Future<void> interrupt(String runtimeSessionId) async {}

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

void main() {
  group('formato de noticia', () {
    test('las viñetas de titular con fuentes citadas son noticias', () {
      final parts = splitNewsItems(_news, reply: _news);
      final items = _items(parts);
      expect(items.map((i) => i.headline), [
        'PP y Vox cierran el Gobierno de coalición.',
        'Detenido el hacker «Alcasec» en prisión',
        'Kyiv, tercer día consecutivo de ataques.',
        'Al menos 5 muertos en el centro nuclear federal de Sarov (Rusia)',
      ]);
      final first = items.first;
      expect(
        first.url,
        'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
      );
      expect(first.number, 2);
      expect(first.domain, 'rtve.es');
      // El resumen sigue entero, con sus citas.
      expect(
        first.summary,
        'Tras la reunión Feijóo–Abascal, acuerdan un mando político único '
        'de comunicación [2][3].',
      );
      // La primera cita resuelta manda, aunque la primera no esté listada.
      expect(items[1].number, 27);
      // La coma que unía titular y resumen no abre el resumen.
      expect(items[3].summary, 'según el ministerio de Emergencias [26].');
    });

    test('nada del texto se pierde: lo que no es noticia sigue como texto', () {
      final parts = splitNewsItems(_news, reply: _news)!;
      final text = parts
          .whereType<ChatNewsTextPart>()
          .map((p) => p.markdown)
          .join('\n');
      expect(text, contains('Resumen de hoy'));
      expect(text, contains('## España'));
      expect(text, contains('- **Ola judicial y laboral:** 12 detenidos'));
      // Una cita que no apunta a ninguna fuente no hace tarjeta.
      expect(text, contains('- **Una cita sin fuente listada'));
      expect(text, contains('[27] https://efe.com/espana'));
    });

    test('una respuesta técnica con etiquetas y citas queda como hoy', () {
      expect(splitNewsItems(_technical, reply: _technical), isNull);
      expect(splitNewsItems(_linkedSteps, reply: _linkedSteps), isNull);
    });

    test('sin citas, en código o con una sola noticia no hay tarjeta', () {
      const noCitations =
          '- **PP y Vox cierran el Gobierno de coalición.** Acuerdan.\n'
          '- **Kyiv, tercer día consecutivo de ataques.** Un misil.\n';
      expect(splitNewsItems(noCitations, reply: noCitations), isNull);

      const fenced =
          '```\n'
          '- **PP y Vox cierran el Gobierno de coalición.** Acuerdan [1].\n'
          '- **Kyiv, tercer día consecutivo de ataques.** Un misil [1].\n'
          '```\n\n'
          '[1] https://elpais.com/a\n';
      expect(splitNewsItems(fenced, reply: fenced), isNull);

      const single =
          '- **PP y Vox cierran el Gobierno de coalición.** Acuerdan [1].\n\n'
          '[1] https://elpais.com/a\n';
      expect(splitNewsItems(single, reply: single), isNull);
    });

    test('una viñeta con continuación sangrada no se parte', () {
      const nested =
          '- **PP y Vox cierran el Gobierno de coalición.** Acuerdan [1].\n'
          '  - detalle anidado\n'
          '- **Kyiv, tercer día consecutivo de ataques.** Un misil [1].\n'
          '- **Al menos 5 muertos en Sarov (Rusia)**, según Emergencias [1].\n'
          '\n[1] https://elpais.com/a\n';
      final items = _items(splitNewsItems(nested, reply: nested));
      expect(items.map((i) => i.headline), [
        'Kyiv, tercer día consecutivo de ataques.',
        'Al menos 5 muertos en Sarov (Rusia)',
      ]);
    });

    // La memoria guarda como clave el texto entero de respuestas privadas:
    // se vacía con App Lock / desconexión, como ToolResultScanMemo (L6 1b).
    for (final (name, clear) in [
      ('PrivateRenderCaches.clearAll', PrivateRenderCaches.clearAll),
      (
        'PrivateRenderCaches.forgetConnection',
        () => PrivateRenderCaches.forgetConnection('l15'),
      ),
    ]) {
      test('$name vacía la memoria de noticias', () {
        splitNewsItems(_news, reply: _news);
        expect(debugChatNewsCacheLength, greaterThan(0));
        clear();
        expect(debugChatNewsCacheLength, 0);
      });
    }

    test('un bloque cuenta las noticias de toda la respuesta', () {
      // chat_screen pinta el texto y las fuentes en bloques distintos.
      final block = _news.substring(0, _news.indexOf('## Sources'));
      expect(_items(splitNewsItems(block, reply: _news)), hasLength(4));
      expect(splitNewsItems(block, reply: block), isNull);
    });
  });

  group('tarjeta', () {
    testWidgets('una respuesta terminada pinta cada noticia en su tarjeta', (
      tester,
    ) async {
      final taps = <String?>[];
      await tester.pumpWidget(
        _app(ChatMarkdownBody(data: _news, embeds: true, onLinkTap: taps.add)),
      );
      final cards = find.byKey(const ValueKey('chat-news-card'));
      expect(cards, findsNWidgets(4));
      expect(find.text('PP y Vox cierran el Gobierno de coalición.'), findsOneWidget);
      // El dominio de la primera fuente, en su tarjeta (la lista de fuentes
      // de abajo también lo nombra).
      expect(
        find.descendant(of: cards.first, matching: find.text('rtve.es')),
        findsOneWidget,
      );
      // El resumen sigue en la tarjeta.
      expect(find.textContaining('mando político único'), findsOneWidget);
      // La lista de fuentes y lo que no es noticia siguen como hoy.
      expect(find.textContaining('Ola judicial y laboral'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-news-card-head')).first);
      expect(taps, [
        'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
      ]);
      expect(
        tester.getSize(find.byKey(const ValueKey('chat-news-card-head')).first)
            .height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('TalkBack oye la noticia como enlace y el resumen aparte', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _app(const ChatMarkdownBody(data: _news, embeds: true)),
        );
        expect(
          tester.getSemantics(
            find.byKey(const ValueKey('chat-news-card-head')).first,
          ),
          isSemantics(
            label:
                'Fuente 2: PP y Vox cierran el Gobierno de coalición., rtve.es',
            hint:
                'Abre la fuente en el navegador. Pulsación larga: copia el enlace',
            isLink: true,
            hasTapAction: true,
            hasLongPressAction: true,
          ),
        );
        expect(
          find.bySemanticsLabel(RegExp('mando político único')),
          findsOneWidget,
        );
      } finally {
        handle.dispose();
      }
    });

    testWidgets('en vivo y en respuestas técnicas no hay tarjeta', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const ChatMarkdownBody(data: _news, isStreaming: true)),
      );
      expect(find.byKey(const ValueKey('chat-news-card')), findsNothing);
      await tester.pumpWidget(
        _app(const ChatMarkdownBody(data: _technical, embeds: true)),
      );
      expect(find.byKey(const ValueKey('chat-news-card')), findsNothing);
    });
  });

  group('web_search del turno sin URLs en el texto', () {
    test('ToolOutputRecord lee data.web de web_search en vivo y en historial', () {
      final payload = {
        'data': {
          'web': [
            {
              'title': 'PP y Vox cierran el Gobierno de coalición',
              'url':
                  'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
              'description': 'Acuerdo tras la reunión Feijóo–Abascal.',
              'position': 1,
            },
            {
              'title': 'Enlace inválido',
              'url': 'javascript:alert(1)',
              'description': 'No debe entrar.',
              'position': 2,
            },
            {
              'title': 'Detenido el hacker Alcasec en prisión',
              'url':
                  'https://efe.com/espana/2026-12-04/detenido-en-prision-hacker-alcasec/',
              'description': 'Operación por blanqueo.',
              'position': 3,
            },
          ],
        },
      };
      final live = ToolOutputRecord.fromCompletePayload({
        'tool_id': 'call-search-1',
        'name': 'web_search',
        'result': payload,
      });
      expect(live, isNotNull);
      expect(live!.hasSearchResults, isTrue);
      expect(live.hasDiff, isFalse);
      expect(live.hasOutput, isFalse);
      expect(live.searchResults, hasLength(2));
      expect(live.searchResults.first.url, contains('rtve.es'));
      expect(live.searchResults.last.position, 3);

      final durable = indexDurableToolOutputs([
        {
          'role': 'assistant',
          'content': _newsNumberedNoUrls,
          'tool_calls': [
            {
              'id': 'call-search-2',
              'function': {'name': 'web_search', 'arguments': '{}'},
            },
          ],
          '_activity_tool_results': [
            {
              'role': 'tool',
              'tool_call_id': 'call-search-2',
              'content': jsonEncode(payload),
            },
          ],
        },
      ], toolResultsKey: '_activity_tool_results');
      expect(durable['call-search-2'], isNotNull);
      expect(durable['call-search-2']!.searchResults, hasLength(2));
      expect(durable['call-search-2']!.searchResults[1].url, contains('efe.com'));
    });

    test(
      'lista numerada sin URLs + web_search casa cada titular con su URL',
      () {
        expect(chatReplyHasNews(_newsNumberedNoUrls), isFalse);
        expect(
          chatReplyHasNews(
            _newsNumberedNoUrls,
            searchResults: _turnSearchHits,
          ),
          isTrue,
        );
        final parts = splitNewsItems(
          _newsNumberedNoUrls,
          reply: _newsNumberedNoUrls,
          searchResults: _turnSearchHits,
        );
        final items = _items(parts);
        expect(items, hasLength(3));
        expect(items.map((i) => i.headline), [
          'PP y Vox cierran el Gobierno de coalición.',
          'Detenido el hacker «Alcasec» en prisión.',
          'Kyiv sufre su tercer día consecutivo de ataques.',
        ]);
        expect(
          items[0].url,
          'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
        );
        expect(
          items[1].url,
          'https://efe.com/espana/2026-12-04/detenido-en-prision-hacker-alcasec/',
        );
        expect(
          items[2].url,
          'https://www.reuters.com/world/europe/russian-strike-kyiv-2026-12-03',
        );
      },
    );

    test('con al menos un ancla en la búsqueda, los demás caen por orden', () {
      const translated = '''
1. **Las bolsas europeas suben tras la decisión de Reuters.** Los índices cerraron al alza.
2. **Fuertes tormentas azotan el norte italiano.** Protección Civil activó alertas.
''';
      const englishHits = [
        WebSearchResult(
          title: 'Reuters: stocks rally after central bank decision',
          url: 'https://www.reuters.com/markets/rally',
          position: 1,
        ),
        WebSearchResult(
          title: 'Heavy rain floods Alpine valleys',
          url: 'https://www.bbc.com/news/weather-alps',
          position: 2,
        ),
      ];
      final items = _items(
        splitNewsItems(
          translated,
          reply: translated,
          searchResults: englishHits,
        ),
      );
      expect(items, hasLength(2));
      expect(items[0].url, 'https://www.reuters.com/markets/rally');
      expect(items[1].url, 'https://www.bbc.com/news/weather-alps');
    });

    test(
      'pasos técnicos sin dos puntos ni parecido con la búsqueda no hacen tarjeta',
      () {
        const routerSteps = '''
1. **Abre los ajustes del router** desde el navegador local.
2. **Reinicia el equipo durante diez segundos** y espera a que vuelva el piloto verde.
''';
        expect(
          chatReplyHasNews(routerSteps, searchResults: _turnSearchHits),
          isFalse,
        );
        expect(
          splitNewsItems(
            routerSteps,
            reply: routerSteps,
            searchResults: _turnSearchHits,
          ),
          isNull,
        );
      },
    );

    test('sin búsqueda ni URLs no hay tarjeta; las técnicas siguen igual', () {
      expect(
        splitNewsItems(_newsNumberedNoUrls, reply: _newsNumberedNoUrls),
        isNull,
      );
      expect(
        splitNewsItems(
          _technical,
          reply: _technical,
          searchResults: _turnSearchHits,
        ),
        isNull,
      );
      expect(
        splitNewsItems(
          _linkedSteps,
          reply: _linkedSteps,
          searchResults: _turnSearchHits,
        ),
        isNull,
      );
    });

    test('aditivo: con citas en el texto el comportamiento no cambia', () {
      final withoutSearch = _items(splitNewsItems(_news, reply: _news));
      final withSearch = _items(
        splitNewsItems(_news, reply: _news, searchResults: _turnSearchHits),
      );
      expect(
        withSearch.map((i) => (i.headline, i.number, i.url)).toList(),
        withoutSearch.map((i) => (i.headline, i.number, i.url)).toList(),
      );

      // Sin búsqueda, una lista numerada con citas queda texto (como en la base).
      const numberedCited = '''
1. **PP y Vox cierran el Gobierno de coalición.** Acuerdan mando único [1].
2. **Detenido el hacker «Alcasec» en prisión.** Operación por blanqueo [2].

## Sources

[1] https://www.rtve.es/a
[2] https://efe.com/b
''';
      expect(chatReplyHasNews(numberedCited), isFalse);
      expect(splitNewsItems(numberedCited, reply: numberedCited), isNull);

      // Sin búsqueda, una línea `1.` tras una viñeta sigue siendo continuación.
      const bulletFollowedByNumbered = '''
- **PP y Vox cierran el Gobierno de coalición.** Acuerdan mando único [1].
1. detalle numerado que continúa el punto
- **Detenido el hacker «Alcasec» en prisión.** Operación por blanqueo [2].
- **Kyiv sufre su tercer día de ataques.** Un misil impactó Oasis [2].

[1] https://www.rtve.es/a
[2] https://efe.com/b
''';
      final contItems = _items(
        splitNewsItems(
          bulletFollowedByNumbered,
          reply: bulletFollowedByNumbered,
        ),
      );
      expect(contItems.map((i) => i.headline), [
        'Detenido el hacker «Alcasec» en prisión.',
        'Kyiv sufre su tercer día de ataques.',
      ]);

      // Sin búsqueda, `**Titular**. texto` conserva `. texto` como en la base.
      const periodOutsideBold = '''
- **PP y Vox cierran el Gobierno de coalición**. Tras la reunión [1].
- **Detenido el hacker «Alcasec» en prisión**. Operación por blanqueo [2].

[1] https://www.rtve.es/a
[2] https://efe.com/b
''';
      final periodItems = _items(
        splitNewsItems(periodOutsideBold, reply: periodOutsideBold),
      );
      expect(periodItems.first.summary, '. Tras la reunión [1].');
    });

    test('caso mixto: una cita válida en el texto conserva su propia URL', () {
      const mixed = '''
- **PP y Vox cierran el Gobierno de coalición.** Acuerdan mando único [2].
- **Detenido el hacker «Alcasec» en prisión.** Operación por blanqueo.

## Sources

[2] https://www.rtve.es/fuente-citada-en-el-texto
''';
      final items = _items(
        splitNewsItems(mixed, reply: mixed, searchResults: _turnSearchHits),
      );
      expect(items, hasLength(2));
      // `[2]` en `_turnSearchHits` apunta a reuters.com, pero manda la cita
      // explícita del texto (`rtve.es/fuente-citada-en-el-texto`).
      expect(items[0].number, 2);
      expect(items[0].url, 'https://www.rtve.es/fuente-citada-en-el-texto');
      expect(
        items[1].url,
        'https://efe.com/espana/2026-12-04/detenido-en-prision-hacker-alcasec/',
      );
    });

    test('bloques partidos de la misma respuesta no repiten la primera URL', () {
      const twoBlocks = '''
1. **Las bolsas europeas suben tras la decisión de Reuters.** Los índices cerraron al alza.

2. **Fuertes tormentas azotan el norte italiano.** Protección Civil activó alertas.
''';
      const hits = [
        WebSearchResult(
          title: 'Reuters: stocks rally after central bank decision',
          url: 'https://www.reuters.com/markets/rally',
          position: 1,
        ),
        WebSearchResult(
          title: 'Heavy rain floods Alpine valleys',
          url: 'https://www.bbc.com/news/weather-alps',
          position: 2,
        ),
      ];
      final firstBlock = twoBlocks.split('\n\n').first;
      final secondBlock = twoBlocks.split('\n\n').last;
      final firstItems = _items(
        splitNewsItems(firstBlock, reply: twoBlocks, searchResults: hits),
      );
      final secondItems = _items(
        splitNewsItems(secondBlock, reply: twoBlocks, searchResults: hits),
      );
      expect(firstItems.single.url, 'https://www.reuters.com/markets/rally');
      expect(secondItems.single.url, 'https://www.bbc.com/news/weather-alps');

      // Incluso si la normalización del bloque cambia puntuación en el titular,
      // el bloque empareja con su item resuelto en la respuesta completa.
      const escapedFirstBlock =
          '1. **Las bolsas europeas suben tras la decisión de Reuters!** '
          'Los índices cerraron al alza.';
      final normalizedItems = _items(
        splitNewsItems(
          escapedFirstBlock,
          reply: twoBlocks,
          searchResults: hits,
        ),
      );
      expect(
        normalizedItems.single.url,
        'https://www.reuters.com/markets/rally',
      );
    });

    test(
      'la clave de caché distingue description y position; ToolOutputRecord no altera patch/terminal',
      () {
        const reply = '''
1. **Alcasec ingresa hoy en prisión preventiva.** Operación por blanqueo.
2. **Kyiv sufre otra jornada de ataques.** Impacto en zona comercial.
''';
        const withoutDesc = [
          WebSearchResult(
            title: 'Última hora',
            url: 'https://efe.com/a',
            description: 'Resumen general.',
            position: 1,
          ),
          WebSearchResult(
            title: 'Internacional',
            url: 'https://reuters.com/b',
            description: 'Actualidad diaria.',
            position: 2,
          ),
        ];
        const withDesc = [
          WebSearchResult(
            title: 'Última hora',
            url: 'https://efe.com/a',
            description: 'Alcasec ingresa hoy en prisión preventiva por blanqueo.',
            position: 1,
          ),
          WebSearchResult(
            title: 'Internacional',
            url: 'https://reuters.com/b',
            description: 'Kyiv sufre otra jornada de ataques.',
            position: 2,
          ),
        ];
        PrivateRenderCaches.clearAll();
        expect(chatReplyHasNews(reply, searchResults: withoutDesc), isFalse);
        expect(chatReplyHasNews(reply, searchResults: withDesc), isTrue);

        // `ToolOutputRecord` mantiene sin cambios las claves/reglas de patch y terminal.
        expect(
          ToolOutputRecord.fromCompletePayload({
            'tool_call_id': 'call-edit-only',
            'name': 'patch',
            'inline_diff': '@@ -1 +1 @@\n-a\n+b',
          }),
          isNull,
        );
        final durableTerminal = indexDurableToolOutputs([
          {
            'role': 'assistant',
            'tool_calls': [
              {
                'id': 'call-term-no-name',
                'function': {'name': 'terminal', 'arguments': '{}'},
              },
            ],
            '_activity_tool_results': [
              {
                'role': 'tool',
                'tool_call_id': 'call-term-no-name',
                'content': jsonEncode({'output': 'ok', 'exit_code': 0}),
              },
            ],
          },
        ], toolResultsKey: '_activity_tool_results');
        expect(durableTerminal['call-term-no-name'], isNull);
      },
    );

    testWidgets(
      'ChatMarkdownBody pinta tarjetas sin URLs cuando el turno buscó',
      (tester) async {
        final taps = <String?>[];
        await tester.pumpWidget(
          _app(
            ChatMarkdownBody(
              data: _newsNumberedNoUrls,
              embeds: true,
              searchResults: _turnSearchHits,
              onLinkTap: taps.add,
            ),
          ),
        );
        final cards = find.byKey(const ValueKey('chat-news-card'));
        expect(cards, findsNWidgets(3));
        expect(
          find.descendant(of: cards.first, matching: find.text('rtve.es')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('chat-news-card-head')).first);
        expect(taps, [
          'https://www.rtve.es/noticias/20261204/ultima-hora-politica/17343770.shtml',
        ]);

        // Sin resultados de búsqueda del turno, la misma respuesta queda texto.
        await tester.pumpWidget(
          _app(
            const ChatMarkdownBody(data: _newsNumberedNoUrls, embeds: true),
          ),
        );
        expect(find.byKey(const ValueKey('chat-news-card')), findsNothing);
      },
    );

    test(
      'viñetas sin URLs, posición [n] sin sección Fuentes, código y caché',
      () {
        const bulletsNoUrls = '''
- **PP y Vox cierran el Gobierno de coalición.** Acuerdan un mando único.
- **Detenido el hacker «Alcasec» en prisión.** Operación por blanqueo.
''';
        final bulletItems = _items(
          splitNewsItems(
            bulletsNoUrls,
            reply: bulletsNoUrls,
            searchResults: _turnSearchHits,
          ),
        );
        expect(bulletItems, hasLength(2));
        expect(bulletItems[0].domain, 'rtve.es');
        expect(bulletItems[1].domain, 'efe.com');

        // `[n]` sin sección «Fuentes» respeta `position` único de web_search.
        const citedWithoutSources = '''
1. **Primera noticia con texto distinto.** Resumen breve [4].
2. **Segunda noticia con texto distinto.** Otro resumen [3].
''';
        final byPos = _items(
          splitNewsItems(
            citedWithoutSources,
            reply: citedWithoutSources,
            searchResults: _turnSearchHits,
          ),
        );
        expect(byPos, hasLength(2));
        expect(byPos[0].url, contains('efe.com'));
        expect(byPos[1].url, contains('rtve.es'));

        // Bloque de código o noticia única no crean tarjeta aunque haya búsqueda.
        const fenced =
            '```\n'
            '1. **PP y Vox cierran el Gobierno de coalición.** Acuerdan.\n'
            '2. **Detenido el hacker «Alcasec» en prisión.** Operación.\n'
            '```\n';
        expect(
          splitNewsItems(fenced, reply: fenced, searchResults: _turnSearchHits),
          isNull,
        );
        const single =
            '1. **PP y Vox cierran el Gobierno de coalición.** Acuerdan.\n';
        expect(
          splitNewsItems(single, reply: single, searchResults: _turnSearchHits),
          isNull,
        );

        // La memoria no mezcla un falso sin búsqueda con un positivo con búsqueda.
        PrivateRenderCaches.clearAll();
        expect(chatReplyHasNews(bulletsNoUrls), isFalse);
        expect(
          chatReplyHasNews(bulletsNoUrls, searchResults: _turnSearchHits),
          isTrue,
        );
        expect(debugChatNewsCacheLength, greaterThan(0));
        PrivateRenderCaches.clearAll();
        expect(debugChatNewsCacheLength, 0);
      },
    );

    testWidgets(
      'ChatScreen pinta tarjetas desde _toolOutputFor (historial duradero y turno vivo) y no fuga a turnos sin búsqueda',
      (tester) async {
        final secureStore = <String, String>{};
        void mockChannel(String name) {
          TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
        }

        TurnOutboxStore.resetSerializationForTesting();
        TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(
                'plugins.it_nomads.com/flutter_secure_storage',
              ),
              (call) async {
                final args =
                    (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
                switch (call.method) {
                  case 'write':
                    secureStore[args['key'] as String] =
                        args['value'] as String;
                    return null;
                  case 'read':
                    return secureStore[args['key'] as String];
                  case 'delete':
                    secureStore.remove(args['key'] as String);
                    return null;
                  case 'readAll':
                    return Map<String, String>.from(secureStore);
                  case 'containsKey':
                    return secureStore.containsKey(args['key'] as String);
                }
                return null;
              },
            );
        mockChannel('dexterous.com/flutter/local_notifications');
        mockChannel('flutter_foreground_task/methods');
        mockChannel('flutter_foreground_task/background');
        final support = Directory.systemTemp.createTempSync('l15-news-');
        const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
        TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, (_) async => support.path);
        addTearDown(() {
          TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(pathProvider, null);
          if (support.existsSync()) support.deleteSync(recursive: true);
        });

        tester.platformDispatcher.localesTestValue = [const Locale('es')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(420, 1400)
          ..padding = const FakeViewPadding(top: 24, bottom: 16)
          ..viewPadding = const FakeViewPadding(top: 24, bottom: 16);
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({'onboarding_done': true});
        final prefs = await SharedPreferences.getInstance();
        final connectionManager = await ConnectionManager.create(prefs);
        final secureStorage = SecureStorage();
        final activeChats = ActiveChatService();
        final gateway = _NewsIdleGateway();
        final connection = SavedConnection(
          id: 'conn-l15-news',
          label: 'Servidor',
          host: '192.168.255.254',
          port: 8642,
          apiKey: 'test-key',
        );
        final session = Session(
          id: 'sess-l15-news',
          title: 'Noticias de hoy',
          model: 'hermes-agent',
          source: 'mobile',
          messageCount: 4,
          isActive: true,
          preview: '',
          startedAt: 0,
        );
        final chat = activeChats.attach(
          connection: connection,
          sessionId: session.id,
          sessionTitle: session.title,
          api: testApiClient(
            baseUrl: 'http://192.168.255.254:8642',
            httpClient: MockClient((_) async => http.Response('not found', 404)),
          ),
          desktopGateway: gateway,
          disableForegroundKeepAlive: true,
        );

        final searchPayload = {
          'data': {
            'web': [
              for (final hit in _turnSearchHits)
                {
                  'title': hit.title,
                  'url': hit.url,
                  'description': hit.description,
                  'position': hit.position,
                },
            ],
          },
        };

        // Historial newest-first:
        // - Turno 2 (más nuevo): lista numerada SIN web_search -> 0 tarjetas.
        // - Turno 1 (anterior): lista numerada CON web_search duradero -> 3 tarjetas.
        chat
          ..internalMessagesForTesting = [
            {
              'role': 'assistant',
              'content': _newsNumberedNoUrls,
              'created_at': 1700000040,
            },
            {
              'role': 'user',
              'content': 'Repítelo sin buscar',
              'created_at': 1700000030,
            },
            {
              'role': 'assistant',
              'content': _newsNumberedNoUrls,
              '_activity_trace': [
                {
                  'kind': 'tool',
                  'id': 'call-durable-search',
                  'label': 'web_search',
                  'status': 'completed',
                },
              ],
              '_activity_tool_results': [
                {
                  'role': 'tool',
                  'tool_name': 'web_search',
                  'tool_call_id': 'call-durable-search',
                  'content': jsonEncode(searchPayload),
                },
              ],
              'created_at': 1700000020,
            },
            {
              'role': 'user',
              'content': 'Dame las noticias',
              'created_at': 1700000010,
            },
          ]
          ..messagesLoaded = true;

        await tester.pumpWidget(
          HermesApp(
            connManager: connectionManager,
            appLock: AppLockService(prefs),
            approvalPolicy: ApprovalPolicyService(prefs),
            fontSize: FontSizeService(prefs),
            sshManager: SshManager(secureStorage, connectionManager),
            sftpTransfers: SftpTransferService(
              SshManager(secureStorage, connectionManager),
              NotificationService(prefs),
            ),
            sshSessions: SshSessionService(
              SshManager(secureStorage, connectionManager),
            ),
            notifications: NotificationService(prefs),
            activeChats: activeChats,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        final navigatorContext = tester.element(find.byType(Navigator).first);
        unawaited(
          Navigator.of(navigatorContext).push(
            MaterialPageRoute<void>(
              builder: (_) => ChatScreen(
                connection: connection,
                session: session,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(seconds: 1));

        // Solo el turno con web_search pinta las 3 tarjetas; el turno sin
        // búsqueda queda en texto plano (total = 3, no 6).
        final cards = find.byKey(const ValueKey('chat-news-card'));
        expect(cards, findsNWidgets(3));
        expect(find.text('rtve.es'), findsOneWidget);
        expect(find.text('efe.com'), findsOneWidget);
        expect(find.text('reuters.com'), findsOneWidget);

        // Turno en vivo: tool.start + tool.complete de web_search +
        // message.complete sin URLs -> el ledger vivo alimenta las 2 tarjetas
        // nuevas con sus dominios propios (aunque el turno 1 salga del viewport).
        const liveNewsNoUrls = '''
1. **El Banco Central Europeo anuncia cambios hoy.** Mantiene los tipos tras la reunión de diciembre.
2. **La agencia espacial prepara nueva misión lunar.** El lanzamiento está previsto para primavera.
''';
        const liveSearchPayload = {
          'data': {
            'web': [
              {
                'title': 'Banco Central Europeo anuncia decisión sobre tipos',
                'url': 'https://www.ecb.europa.eu/press/rates-2026',
                'description': 'Reunión de diciembre del consejo.',
                'position': 1,
              },
              {
                'title': 'Agencia espacial prepara nueva misión lunar',
                'url': 'https://www.esa.int/Science/lunar-mission-2026',
                'description': 'Lanzamiento en primavera.',
                'position': 2,
              },
            ],
          },
        };
        expect(
          await chat.send(
            fullText: 'Dame más noticias',
            model: 'hermes-agent',
            history: chat.messages,
          ),
          isTrue,
        );
        gateway.emit('message.start');
        gateway.emit('tool.start', const {
          'tool_id': 'call-live-search',
          'name': 'web_search',
          'args': {'query': 'noticias economía ciencia'},
        });
        gateway.emit('tool.complete', const {
          'tool_id': 'call-live-search',
          'name': 'web_search',
          'result': liveSearchPayload,
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        gateway.emit('message.complete', const {'text': liveNewsNoUrls});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(chat.toolOutputs['call-live-search'], isNotNull);
        expect(
          chat.toolOutputs['call-live-search']!.hasSearchResults,
          isTrue,
        );
        expect(find.text('ecb.europa.eu'), findsOneWidget);
        expect(find.text('esa.int'), findsOneWidget);
        expect(
          find.text('El Banco Central Europeo anuncia cambios hoy.'),
          findsOneWidget,
        );
        expect(
          find.text('La agencia espacial prepara nueva misión lunar.'),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  });
}
