// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Hermes Console contributors
//
// A2UI prototype (FeatureFlags.a2uiCards, off by default): a finished reply's
// ```a2ui fence draws Console's own NoticiaCard. The agent is not trusted:
// anything outside the catalog, invalid or oversized falls back to the code
// block it always was, and nothing reaches the network or opens a link
// without the reader's tap.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/browser/in_app_browser_screen.dart';
import 'package:hermes_android/core/config/feature_flags.dart';
import 'package:hermes_android/core/screens/chat_screen.dart'
    show splitAssistantMarkdownForViewport;
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/chat/a2ui/console_a2ui_catalog.dart';
import 'package:hermes_android/core/widgets/chat/chat_markdown_body.dart';
import 'package:hermes_android/core/widgets/chat/chat_news_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fake_webview_platform.dart';

class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

/// Records every HttpClient anyone creates; none is ever handed out.
class _NoNetwork extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('network is not allowed here');
  }
}

/// Every route pushed after the first: a navigation the card caused.
class _Pushes extends NavigatorObserver {
  final routes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) routes.add(route);
  }
}

Widget _app(Widget child, {NavigatorObserver? observer}) => MaterialApp(
  navigatorObservers: [?observer],
  theme: AppTheme.fromId('dark'),
  locale: const Locale('en'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

const _headline = r'Sube el IPC al 3,1 % en *noviembre* $ <b>fuerte</b> _ya_';

Map<String, Object?> _noticia({
  String titular = _headline,
  String resumen = 'La inflación repunta por la electricidad.',
  String medio = 'El País',
  String url = 'https://elpais.com/economia/2026-12-05/ipc.html',
  String? imagen,
}) => {
  'id': 'root',
  'component': 'NoticiaCard',
  'titular': titular,
  'resumen': resumen,
  'medio': medio,
  'url': url,
  'imagen': ?imagen,
};

String _fence(
  List<Map<String, Object?>> components, {
  String catalogId = kConsoleA2uiCatalogId,
  List<Map<String, Object?>> extra = const [],
}) {
  final messages = [
    {
      'version': '1.0',
      'createSurface': {'surfaceId': 'noticia', 'catalogId': catalogId},
    },
    {
      'version': '1.0',
      'updateComponents': {'surfaceId': 'noticia', 'components': components},
    },
    ...extra,
  ];
  return 'Esto es lo más relevante:\n\n'
      '```a2ui\n${const JsonEncoder.withIndent('  ').convert(messages)}\n```\n\n'
      'Fin.';
}

final _card = find.byKey(const ValueKey('a2ui-noticia-card'));

/// One ```a2ui fence per news item, as the seeded instruction asks for.
String _fenceOf(int n, {String? url}) {
  final messages = [
    {
      'version': '1.0',
      'createSurface': {'surfaceId': 'n$n', 'catalogId': kConsoleA2uiCatalogId},
    },
    {
      'version': '1.0',
      'updateComponents': {
        'surfaceId': 'n$n',
        'components': [
          _noticia(
            titular: 'Titular número $n',
            resumen: 'Resumen de la noticia $n.',
            url: url ?? 'https://elpais.com/n$n.html',
          ),
        ],
      },
    },
  ];
  return '```a2ui\n${const JsonEncoder.withIndent('  ').convert(messages)}\n```';
}

String _reply(List<String> fences) =>
    'Estas son las noticias de hoy:\n\n${fences.join('\n\n')}\n';

void main() {
  // What the app ships with, read before any setUp turns it on.
  final shippedA2uiCards = FeatureFlags.instance.a2uiCards;
  late _Launcher launcher;
  late _Pushes pushes;
  late UrlLauncherPlatform previousLauncher;
  late _NoNetwork network;

  setUp(() {
    FeatureFlags.instance.a2uiCards = true;
    previousLauncher = UrlLauncherPlatform.instance;
    launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    network = _NoNetwork();
    pushes = _Pushes();
    WebViewPlatform.instance = FakeWebViewPlatform();
  });

  tearDown(() {
    FeatureFlags.instance.a2uiCards = false;
    UrlLauncherPlatform.instance = previousLauncher;
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = network;
    addTearDown(() => HttpOverrides.global = previous);
    await tester.pumpWidget(_app(child, observer: pushes));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// The raw fence is drawn as code: what every fallback must show.
  Finder rawJson() => find.textContaining('"updateComponents"');

  testWidgets('the flag ships off', (tester) async {
    expect(shippedA2uiCards, isFalse);
    expect(FeatureFlags.instance.a2uiCards, isTrue, reason: 'setUp');
    FeatureFlags.instance.a2uiCards = false;
    await pump(
      tester,
      ChatMarkdownBody(data: _fence([_noticia()]), embeds: true),
    );
    expect(_card, findsNothing);
    expect(rawJson(), findsWidgets);
  });

  testWidgets('a finished reply draws the NoticiaCard from the catalog', (
    tester,
  ) async {
    await pump(
      tester,
      ChatMarkdownBody(data: _fence([_noticia()]), embeds: true),
    );
    expect(tester.takeException(), isNull);
    expect(_card, findsOneWidget);
    // The text survives the Markdown repairs untouched ($, *, _, <b>).
    expect(
      find.descendant(of: _card, matching: find.text(_headline)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _card,
        matching: find.text('La inflación repunta por la electricidad.'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _card, matching: find.textContaining('El País')),
      findsOneWidget,
    );
    expect(rawJson(), findsNothing);
    // The text around the fence stays.
    expect(find.textContaining('Esto es lo más relevante'), findsOneWidget);
    // Not the heuristic news card: the catalog's own.
    expect(find.byType(ChatNewsCard), findsNothing);
    expect(network.clients, 0);
    expect(launcher.opened, isEmpty);
    expect(pushes.routes, isEmpty);
  });

  testWidgets('the source opens on a tap, and only then', (tester) async {
    await pump(
      tester,
      ChatMarkdownBody(data: _fence([_noticia()]), embeds: true),
    );
    expect(pushes.routes, isEmpty);
    expect(launcher.opened, isEmpty);
    await tester.tap(find.text(_headline));
    await tester.pump();
    // The chat's own opener: the in-app browser, at the card's address.
    expect(pushes.routes, hasLength(1));
    final route = pushes.routes.single as MaterialPageRoute<dynamic>;
    final screen = route.builder(tester.element(_card));
    expect(screen, isA<InAppBrowserScreen>());
    expect(
      (screen as InAppBrowserScreen).initialUrl.toString(),
      'https://elpais.com/economia/2026-12-05/ipc.html',
    );
    expect(launcher.opened, isEmpty);
    expect(network.clients, 0);
  });

  testWidgets('a streaming reply keeps the plain code block', (tester) async {
    await pump(
      tester,
      ChatMarkdownBody(
        data: _fence([_noticia()]),
        embeds: true,
        isStreaming: true,
      ),
    );
    expect(_card, findsNothing);
    expect(rawJson(), findsWidgets);
  });

  testWidgets('invalid JSON falls back to the code block, chat intact', (
    tester,
  ) async {
    const broken = 'Antes.\n\n```a2ui\n[{"version": "1.0", "createSurface": \n```'
        '\n\nDespués.';
    await pump(tester, const ChatMarkdownBody(data: broken, embeds: true));
    expect(tester.takeException(), isNull);
    expect(_card, findsNothing);
    expect(find.textContaining('"createSurface"'), findsWidgets);
    expect(find.textContaining('Antes.'), findsOneWidget);
    expect(find.textContaining('Después.'), findsOneWidget);
  });

  group('hostile but well-formed payloads fall back, with no network', () {
    final cases = <String, String>{
      'a basic-catalog Image': _fence([
        {
          'id': 'root',
          'component': 'Image',
          'url': 'https://tracker.example/pixel.png',
        },
      ]),
      'a basic-catalog Button': _fence([
        {
          'id': 'root',
          'component': 'Button',
          'child': 'l',
          'action': {
            'functionCall': {
              'call': 'openUrl',
              'args': {'url': 'https://evil.example'},
            },
          },
        },
        {'id': 'l', 'component': 'Text', 'text': 'x'},
      ]),
      'the basic catalog id': _fence([
        _noticia(),
      ], catalogId: 'https://a2ui.org/specification/v1_0/basic_catalog.json'),
      'a NoticiaCard without titular': _fence([
        {
          'id': 'root',
          'component': 'NoticiaCard',
          'resumen': 'x',
          'medio': 'y',
          'url': 'https://elpais.com/a',
        },
      ]),
      'a javascript: url': _fence([_noticia(url: 'javascript:alert(1)')]),
      'an intent: url': _fence([
        _noticia(url: 'intent://scan/#Intent;scheme=zxing;end'),
      ]),
      'a \$ref object where a string goes': _fence([
        {
          ..._noticia(),
          'resumen': {r'$ref': 'https://evil.example/schema.json'},
        },
      ]),
      'a callRendererFunction message': _fence(
        [_noticia()],
        extra: [
          {
            'version': '1.0',
            'callRendererFunction': {
              'surfaceId': 'noticia',
              'call': 'openUrl',
              'args': {'url': 'https://evil.example'},
            },
          },
        ],
      ),
      // Dynamic values inside a NoticiaCard of our own catalog: a function
      // call or a data binding where a literal string goes (v1.0 `@call` /
      // `@path`, and the v0.9 `call` / `path` spelling).
      'an @call openUrl as the titular': _fence([
        {
          ..._noticia(),
          'titular': {
            '@call': 'openUrl',
            'args': {'url': 'https://evil.example'},
          },
        },
      ]),
      'an @path binding as the url': _fence([
        {
          ..._noticia(),
          'url': {'@path': '/x'},
        },
      ]),
      'a v0.9 call object as the resumen': _fence([
        {
          ..._noticia(),
          'resumen': {
            'call': 'openUrl',
            'args': {'url': 'https://evil.example'},
          },
        },
      ]),
      'a v0.9 path binding as the medio': _fence([
        {
          ..._noticia(),
          'medio': {'path': '/x'},
        },
      ]),
      'a data-model write': _fence(
        [_noticia()],
        extra: [
          {
            'version': '1.0',
            'updateDataModel': {
              'surfaceId': 'noticia',
              'path': '/',
              'value': {'x': 1},
            },
          },
        ],
      ),
      'a root that is not a NoticiaCard': _fence([
        {'id': 'root', 'component': 'Column', 'children': []},
      ]),
    };
    for (final MapEntry(key: name, value: data) in cases.entries) {
      testWidgets(name, (tester) async {
        await pump(tester, ChatMarkdownBody(data: data, embeds: true));
        expect(tester.takeException(), isNull);
        expect(_card, findsNothing, reason: name);
        expect(rawJson(), findsWidgets, reason: name);
        expect(network.clients, 0, reason: name);
        expect(launcher.opened, isEmpty, reason: name);
      });
    }
  });

  testWidgets('an oversized fence is not processed', (tester) async {
    // A valid payload, only padded with JSON whitespace past the cap.
    final valid = _fence([_noticia()]);
    final huge = valid.replaceFirst(
      '```a2ui\n[',
      '```a2ui\n[${' ' * kA2uiMaxFenceChars}',
    );
    expect(huge.length, greaterThan(valid.length + kA2uiMaxFenceChars - 1));
    await pump(tester, ChatMarkdownBody(data: huge, embeds: true));
    expect(tester.takeException(), isNull);
    expect(_card, findsNothing);
    expect(rawJson(), findsWidgets);
  });

  testWidgets('an image waits for a tap: nothing is fetched on its own', (
    tester,
  ) async {
    await pump(
      tester,
      ChatMarkdownBody(
        data: _fence([_noticia(imagen: 'https://elpais.com/foto.jpg')]),
        embeds: true,
      ),
    );
    expect(_card, findsOneWidget);
    expect(
      find.descendant(of: _card, matching: find.byType(ChatGatedImage)),
      findsOneWidget,
    );
    expect(find.byType(Image), findsNothing);
    expect(network.clients, 0);
  });

  testWidgets('an image that is not http(s) is dropped, the card stays', (
    tester,
  ) async {
    await pump(
      tester,
      ChatMarkdownBody(
        data: _fence([_noticia(imagen: 'file:///data/data/x/secret.png')]),
        embeds: true,
      ),
    );
    expect(_card, findsOneWidget);
    expect(find.byType(ChatGatedImage), findsNothing);
  });

  testWidgets('any other fence language is untouched with the flag on', (
    tester,
  ) async {
    await pump(
      tester,
      const ChatMarkdownBody(
        data: '```json\n{"component": "NoticiaCard"}\n```',
        embeds: true,
      ),
    );
    expect(_card, findsNothing);
    expect(find.textContaining('"component"'), findsWidgets);
  });

  group('several fences in one reply', () {
    testWidgets('three fences draw three cards, in order', (tester) async {
      await pump(
        tester,
        ChatMarkdownBody(
          data: _reply([_fenceOf(1), _fenceOf(2), _fenceOf(3)]),
          embeds: true,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(_card, findsNWidgets(3));
      final shown = [
        for (final card in tester.widgetList<A2uiNoticiaCard>(_card))
          card.titular,
      ];
      expect(shown, ['Titular número 1', 'Titular número 2', 'Titular número 3']);
      expect(rawJson(), findsNothing);
      expect(network.clients, 0);
    });

    testWidgets('a broken fence among good ones stays code, alone', (
      tester,
    ) async {
      await pump(
        tester,
        ChatMarkdownBody(
          data: _reply([
            _fenceOf(1),
            _fenceOf(2, url: 'javascript:alert(1)'),
            _fenceOf(3),
          ]),
          embeds: true,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(_card, findsNWidgets(2));
      // The bad one is its code block (folded past its first lines, so the
      // url line itself is not on screen).
      expect(rawJson(), findsWidgets);
      expect(find.text('Titular número 2'), findsNothing);
    });

    testWidgets('the long-reply split never cuts a fence', (tester) async {
      final reply = _reply([for (var n = 1; n <= 5; n++) _fenceOf(n)]);
      // Forced far below the chat's own sizes (3200/5200), so it splits.
      final parts = splitAssistantMarkdownForViewport(
        reply,
        targetChars: 300,
        maxChars: 600,
      );
      expect(parts.length, greaterThan(1));
      expect(parts.join(), reply);
      for (final part in parts) {
        final fences = RegExp(r'^```', multiLine: true).allMatches(part);
        expect(fences.length.isEven, isTrue, reason: part);
      }
      await pump(
        tester,
        Column(
          children: [
            for (final part in parts)
              ChatMarkdownBody(data: part, embeds: true),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      expect(_card, findsNWidgets(5));
      expect(rawJson(), findsNothing);
    });
  });

  test('the catalog holds NoticiaCard only, and no function', () {
    final catalog = consoleA2uiCatalog();
    expect(catalog.id, kConsoleA2uiCatalogId);
    expect(catalog.components.keys, ['NoticiaCard']);
    expect(catalog.functions, isEmpty);
  });
}
