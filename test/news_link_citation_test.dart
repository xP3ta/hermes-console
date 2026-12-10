// Noticias citadas con enlaces del medio al final de la viñeta.
//
// Respuesta real de Hermes (06-dic, «Noticias de hoy en España #4»): cada
// viñeta es `- **Titular.** texto. [Medio](url)[, [Medio2](url2)]`, sin una
// sola referencia `[n]`. Con la 14071 ninguna de sus 17 viñetas era tarjeta:
// el camino `[n]` no ve fuentes y el emparejado con `web_search` descarta
// toda viñeta con enlaces. La tarjeta abre el primer enlace de la cita.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/tool_output.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/chat_markdown_body.dart';
import 'package:hermes_android/core/widgets/chat/chat_news_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

final String _real = File(
  'test/fixtures/news_link_cited_20261206.md',
).readAsStringSync();

const String _rtve = 'https://www.rtve.es/noticias/';
const String _europa = 'https://www.europapress.es/nacional/';
const String _antena3 = 'https://www.antena3.com/noticias/';
const String _paisUltimas = 'https://elpais.com/ultimas-noticias/';

/// Titular y primer enlace de la cita final de cada viñeta de [_real].
const List<(String, String)> _expected = [
  ('Día de la Constitución (48.º aniversario).', _rtve),
  ('Feijóo y Vox.', _europa),
  ('Indultos.', _europa),
  ('PSOE.', _antena3),
  ('Melilla.', _europa),
  ('Migración.', _antena3),
  ('Valencia.', _paisUltimas),
  ("L'Hospitalet.", _antena3),
  ('Violencia machista.', _antena3),
  ('Detención en Barajas.', _antena3),
  ('Vivienda.', _rtve),
  ('AVE Madrid-Sevilla.', _antena3),
  ('Barça.', 'https://elpais.com/hemeroteca/2026-12-06/'),
  ('LaLiga.', _paisUltimas),
  ('Maratón de Valencia.', _antena3),
  ('Lotería.', 'https://elpais.com/noticias/espana/'),
];

List<ChatNewsItemPart> _items(List<ChatNewsSplitPart>? parts) =>
    (parts ?? const []).whereType<ChatNewsItemPart>().toList();

List<(String, String)> _pairs(List<ChatNewsItemPart> items) => [
  for (final item in items) (item.headline, item.url),
];

Widget _app(Widget child) => MaterialApp(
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
        width: 390,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  ),
);

void main() {
  group('respuesta real con citas [Medio](url)', () {
    test('cada viñeta «**Titular.** texto. [Medio](url)» es noticia', () {
      final items = _items(splitNewsItems(_real, reply: _real));
      expect(_pairs(items), _expected);
      // El resumen sigue entero, con sus enlaces de cita.
      expect(
        items.first.summary,
        startsWith('Fue el primer acto con Sánchez, Feijóo y Vox'),
      );
      expect(
        items.first.summary,
        endsWith(
          'por la niebla. [RTVE](https://www.rtve.es/noticias/), '
          '[El País](https://elpais.com/noticias/espana/)',
        ),
      );
      expect(items.first.domain, 'rtve.es');
      // Sin `[n]`, el número es el orden de la noticia en la respuesta.
      expect(
        [for (final i in items) i.number],
        [for (var n = 1; n <= _expected.length; n++) n],
      );
    });

    test('una URL con paréntesis (Swissinfo) también es noticia', () {
      // 14073 en el Pixel: las cinco viñetas citadas con swissinfo.ch
      // (`.../hoy-es-noticia-en-el-mundo-(19:00-horas)/92496971`) salían como
      // viñeta suelta porque el enlace no admitía paréntesis.
      const url =
          'https://www.swissinfo.ch/spa/hoy-es-noticia-en-el-mundo-(19:00-horas)/92496971';
      const text =
          '- **Dakar protesta por la tragedia migratoria.** Una marcha pide '
          'más visados. [Swissinfo]($url)\n'
          '- **Nueva búsqueda del MH370.** Arranca en el Índico. '
          '[Swissinfo]($url), [El País](https://elpais.com/ultimas-noticias/)';
      final items = _items(splitNewsItems(text, reply: text));
      expect(_pairs(items), [
        ('Dakar protesta por la tragedia migratoria.', url),
        ('Nueva búsqueda del MH370.', url),
      ]);
    });

    test('nada se pierde: lo que no es noticia sigue como texto', () {
      final parts = splitNewsItems(_real, reply: _real)!;
      final text = parts
          .whereType<ChatNewsTextPart>()
          .map((p) => p.markdown)
          .join('\n');
      expect(text, contains('**Noticias de España, domingo 6 de diciembre'));
      expect(text, contains('**Política**'));
      expect(text, contains('**Sociedad y sucesos**'));
      expect(text, contains('**Deportes**'));
      // Negrita sin punto: es el sujeto de una frase, no un titular.
      expect(text, contains('- **Sánchez** reivindicó su legado'));
      expect(text, contains('Son titulares de las portadas'));
    });

    test('un bloque cuenta las noticias de toda la respuesta', () {
      // chat_screen pinta la respuesta por bloques con `reply` entera.
      final start = _real.indexOf('**Política**');
      final end = _real.indexOf('**Sociedad y sucesos**');
      final block = _real.substring(start, end).trimRight();
      expect(_pairs(_items(splitNewsItems(block, reply: _real))), [
        ..._expected.take(5),
      ]);
    });

    test('la cita del texto gana a los resultados de web_search', () {
      const hits = [
        WebSearchResult(
          title: 'Noticias del 06 de diciembre de 2026 en EL PAÍS',
          url: 'https://elpais.com/hemeroteca/2026-12-06/',
          description: 'Día de la Constitución, Feijóo y Vox, Pedri.',
          position: 1,
        ),
        WebSearchResult(
          title: 'Noticias de hoy, domingo 6 de diciembre de 2026',
          url: 'https://www.antena3.com/noticias/sociedad/hoy.html',
          description: 'Migrantes en El Hierro, maratón de Valencia.',
          position: 2,
        ),
      ];
      final items = _items(
        splitNewsItems(_real, reply: _real, searchResults: hits),
      );
      expect(_pairs(items), _expected);
    });
  });

  group('siguen como texto', () {
    void expectText(String markdown) {
      expect(splitNewsItems(markdown, reply: markdown), isNull);
      expect(chatReplyHasNews(markdown), isFalse);
    }

    test('enlaces dentro de la prosa, a mitad de frase', () {
      expectText(
        '- **El Gobierno aprueba el decreto.** Según '
        '[El País](https://elpais.com/a) la norma entra en vigor mañana.\n'
        '- **La oposición recurre la norma.** '
        '[RTVE](https://www.rtve.es/b) dice que irá al Constitucional.\n',
      );
    });

    test('listas de enlaces sin titular en negrita', () {
      expectText(
        '- [El País](https://elpais.com/a)\n'
        '- [RTVE](https://www.rtve.es/b)\n',
      );
      expectText(
        '- El Gobierno aprueba el decreto. [El País](https://elpais.com/a)\n'
        '- La oposición recurre la norma. [RTVE](https://www.rtve.es/b)\n',
      );
    });

    test('viñetas con continuación', () {
      expectText(
        '- **El Gobierno aprueba el decreto.** Entra en vigor mañana. '
        '[El País](https://elpais.com/a)\n'
        '  Detalle en otra línea sangrada.\n'
        '- **La oposición recurre la norma.** Irá al Constitucional. '
        '[RTVE](https://www.rtve.es/b)\n'
        'y una línea perezosa.\n',
      );
      // Solo la viñeta con continuación se queda como texto.
      const mixed =
          '- **El Gobierno aprueba el decreto.** Entra en vigor mañana. '
          '[El País](https://elpais.com/a)\n'
          '  - detalle anidado\n'
          '- **La oposición recurre la norma.** Irá al Constitucional. '
          '[RTVE](https://www.rtve.es/b)\n'
          '- **Huelga de transporte el lunes.** Paran autobuses. '
          '[EFE](https://efe.com/c), [RTVE](https://www.rtve.es/d)\n';
      expect(_pairs(_items(splitNewsItems(mixed, reply: mixed))), [
        ('La oposición recurre la norma.', 'https://www.rtve.es/b'),
        ('Huelga de transporte el lunes.', 'https://efe.com/c'),
      ]);
    });

    test('bloques de código', () {
      expectText(
        '```\n'
        '- **El Gobierno aprueba el decreto.** Entra en vigor. '
        '[El País](https://elpais.com/a)\n'
        '- **La oposición recurre la norma.** Al Constitucional. '
        '[RTVE](https://www.rtve.es/b)\n'
        '```\n',
      );
    });

    test('respuestas técnicas: etiquetas y negritas que no son titular', () {
      expectText(
        '- **Firmware 01.07.00.00 o superior** en la impresora. '
        '[Guía oficial](https://wiki.bambulab.com/en/a1/manual/ams-connection-guide)\n'
        '- **Soporte del hub impreso** en la caja. '
        '[Modelo oficial](https://makerworld.com/en/models/1873419)\n'
        '- **Disponible:** mediante API. '
        '[Anuncio](https://www.alibabacloud.com/blog/qwen4-max_603783)\n',
      );
    });

    test('enlace entre paréntesis o una sola noticia', () {
      expectText(
        '- **El Gobierno aprueba el decreto.** Entra en vigor '
        '([El País](https://elpais.com/a)).\n'
        '- **La oposición recurre la norma.** Al Constitucional '
        '([RTVE](https://www.rtve.es/b)).\n',
      );
      expectText(
        '- **El Gobierno aprueba el decreto.** Entra en vigor mañana. '
        '[El País](https://elpais.com/a)\n',
      );
    });
  });

  testWidgets('la respuesta real pinta una tarjeta por noticia', (
    tester,
  ) async {
    final taps = <String?>[];
    await tester.pumpWidget(
      _app(ChatMarkdownBody(data: _real, embeds: true, onLinkTap: taps.add)),
    );
    final cards = find.byKey(const ValueKey('chat-news-card'));
    expect(cards, findsNWidgets(_expected.length));
    expect(
      find.descendant(of: cards.first, matching: find.text('rtve.es')),
      findsOneWidget,
    );
    expect(find.textContaining('reivindicó su legado'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-news-card-head')).first);
    expect(taps, [_rtve]);
  });

  testWidgets('por bloques, como chat_screen, también son tarjetas', (
    tester,
  ) async {
    // chat_screen normaliza la respuesta (buildAssistantAnswerBlocks) y pinta
    // cada bloque con `sourcesFrom` = la respuesta entera.
    await tester.pumpWidget(
      _app(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: buildAssistantAnswerBlocks(
            _real,
            isStreaming: false,
            markdown: (data) =>
                ChatMarkdownBlock(data: data, embeds: true, sourcesFrom: _real),
            callout: (_) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('chat-news-card')),
      findsNWidgets(_expected.length),
    );
  });

  group('web_search guardado con su envoltorio', () {
    // La fila `tool` de state.db (06-dic, 585054, recortada a dos
    // resultados): `<untrusted_tool_result …>`, el aviso, una línea en
    // blanco y el JSON. Al reabrir el chat es lo que llega a la app.
    final wrapped = File(
      'test/fixtures/web_search_untrusted_20261206.txt',
    ).readAsStringSync();

    test('la fila durable se lee con el envoltorio real', () {
      expect(
        wrapped,
        startsWith('<untrusted_tool_result source="web_search">'),
      );
      final record = ToolOutputRecord.fromToolRow({
        'tool_call_id': 'call-web-1',
        'tool_name': 'web_search',
        'content': wrapped,
      });
      expect(record, isNotNull);
      expect(
        [for (final hit in record!.searchResults) hit.url],
        [
          'https://elpais.com/hemeroteca/2026-12-06/',
          'https://amp.antena3.com/noticias/sociedad/noticias-hoy-domingo-6-diciembre-2026_202612066b156bfccbdd9a279d9373af.html',
        ],
      );
      expect(record.searchResults.first.position, 1);
    });

    test(
      'el historial del chat reabierto da los resultados de la búsqueda',
      () {
        // Como l15_news_card_test (indexDurableToolOutputs), pero con la fila
        // tal y como la guarda state.db.
        final durable = indexDurableToolOutputs([
          {
            'role': 'assistant',
            'content': _real,
            'tool_calls': [
              {
                'id': 'call-web-1',
                'function': {'name': 'web_search', 'arguments': '{}'},
              },
            ],
            '_activity_tool_results': [
              {
                'role': 'tool',
                'tool_call_id': 'call-web-1',
                'content': wrapped,
              },
            ],
          },
        ], toolResultsKey: '_activity_tool_results');
        expect(durable['call-web-1']?.searchResults, hasLength(2));
      },
    );

    test('un envoltorio sin cierre o sin JSON no inventa resultados', () {
      final open = wrapped.substring(
        0,
        wrapped.indexOf('</untrusted_tool_result>'),
      );
      for (final content in [
        open,
        '<untrusted_tool_result source="web_search">\naviso\n\nsin json\n'
            '</untrusted_tool_result>',
      ]) {
        expect(
          ToolOutputRecord.fromToolRow({
            'tool_call_id': 'call-web-1',
            'tool_name': 'web_search',
            'content': content,
          }),
          isNull,
        );
      }
    });
  });
}
