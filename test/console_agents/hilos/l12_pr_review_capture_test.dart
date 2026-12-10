// Evidencia visual de L12 (es, claro y oscuro) a 390 y 630 dp: el detalle
// de una PR abierta desde «Cambios», con «Pedir cambios» y «Aprobar» junto
// a «Comentar», «Que lo revise» y «Fusionar…» (la única acción primaria);
// la confirmación de «Aprobar», el texto obligatorio de «Pedir cambios» y
// el aviso cuando el servidor rechaza. Escribe los PNG solo con
// L12_SHOTS_DIR; si no, es una prueba de maquetación (sin excepciones de
// layout). Datos sintéticos; GitHub es un doble.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_work_models.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_forge_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/design_shots.dart' show loadDesignFonts;
import '../support/work_fake_client.dart';

const _shotKey = ValueKey('l12-shot');

Map<String, dynamic> _view() => {
  'item': {
    'number': 1468,
    'title': 'Console 1.5.0: aprobar o pedir cambios desde «Cambios»',
    'state': 'open',
    'url': 'https://github.com/acme/hermes-console/pull/1468',
    'labels': <Object>[],
    'author': 'xpeta',
    'created': 1795800500,
    'updated': 1795800600,
  },
  'body':
      'El detalle de la PR gana «Aprobar» y «Pedir cambios», con '
      'confirmación previa, por la ruta prs.review del plugin.',
  'comments': [
    {
      'author': 'jose',
      'body': '¿Se ve en el Fold a 390?',
      'created': 1795800700,
    },
  ],
  'checks': <Object>[],
};

/// El aviso (SnackBar) no fija familia: en el arnés cae en la fuente de
/// bloques de flutter_test. Solo para la foto, Inter (la del resto de la
/// app); no cambia el producto.
ThemeData _shotTheme(ThemeData base) => base.copyWith(
  snackBarTheme: base.snackBarTheme.copyWith(
    contentTextStyle: base.snackBarTheme.contentTextStyle?.copyWith(
      fontFamily: 'Inter',
    ),
  ),
);

Future<FakeWork> _pump(WidgetTester tester, double width, bool dark) async {
  await loadDesignFonts();
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final env = FakeWork();
  env.client.answers['issues.view'] = (_) => _view();
  env.client.answers['prs.review'] = (_) =>
      throw const ConsoleAgentsRpcException(
        method: 'prs.review',
        code: -32000,
        reason: ConsoleAgentsRpcReason.refused,
        message: 'Can not approve your own pull request',
      );
  await tester.pumpWidget(workApp(const SizedBox()));
  final feed = WorkFeed.acquire(env.connection, hub: env.hub);
  await settle(tester);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('es'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: _shotTheme(
          dark ? AppTheme.hermesRedDark : AppTheme.hermesRedLight,
        ),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: WorkForgeDetailScreen(
              connection: env.connection,
              feed: feed,
              hub: env.hub,
              folder: '/home/user/hermes-console-wt/r150-l12-pr-repo',
              source: 'github',
              kind: 'prs',
              item: ForgeDetail.fromJson(_view())!.item,
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return env;
}

Future<void> _save(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final dir = Platform.environment['L12_SHOTS_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary =
      tester.renderObject(find.byKey(_shotKey)) as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final width in [390.0, 630.0]) {
    for (final dark in [false, true]) {
      final tag = '${dark ? 'oscuro' : 'claro'}-${width.toInt()}';
      testWidgets('L12 · $tag', (tester) async {
        final env = await _pump(tester, width, dark);
        expect(_key('work-forge-approve'), findsOneWidget);
        expect(_key('work-forge-request-changes'), findsOneWidget);
        expect(find.byType(FilledButton), findsOneWidget);
        await _save(tester, 'L12-1-barra-$tag');

        await _tap(tester, _key('work-forge-request-changes'));
        await _save(tester, 'L12-2-pedir-cambios-$tag');
        await _tap(tester, find.text('Cancelar'));

        await _tap(tester, _key('work-forge-approve'));
        await _save(tester, 'L12-3-aprobar-confirmar-$tag');
        await _tap(
          tester,
          find.descendant(
            of: _key('hermes-confirm-dialog'),
            matching: find.text('Aprobar'),
          ),
        );
        expect(env.client.sent('prs.review'), hasLength(1));
        await _save(tester, 'L12-4-rechazo-$tag');
        await endWork(tester);
      });
    }
  }
}
