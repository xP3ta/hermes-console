// Barrido visual F7 (solo captura): los paneles del hilo (Cambios,
// Uso con Límites y Tokens) y la cabecera del hilo con la píldora de
// caras. SEGUNDO_NIVEL_DIR=<carpeta> escribe PNG; SEGUNDO_NIVEL_THEME=light
// para el tema claro.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/git_review.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/hilos/p_panes_support.dart';
import 'console_agents/support/fake_console_agents_server.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'console_agents/support/work_fake_client.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

/// The fixture's window resets at this second (27 Nov 2026 19:50 UTC).
const _resetsAt = 1795809000;

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
);

Future<void> _view(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_dir == null) return;
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() async {
    final boundary =
        _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_dir/${_light ? 'claro' : 'oscuro'}/$name.png')
      ..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// The mock's two files, the first with its diff.
void _git() {
  final git = pUseGit(
    files: const [
      GitReviewFile(path: 'src/login.dart', added: 22, removed: 4),
      GitReviewFile(path: 'src/tema.dart', added: 9, removed: 2),
    ],
  );
  git.diffs['src/login.dart'] = parseGitDiff(
    '@@ -1,2 +1,3 @@ validar sesión\n'
    "-final t = prefs.getString('tk');\n"
    "+final t = await store.read('token');\n"
    '+if (t == null) return Login.vacio;\n',
  );
}

/// The mock's windows: 5 h at 38 % used, the week at 19 %.
void _usage(FakeWork env) {
  env.client.answers['usage.get'] = (_) {
    final result = FakeConsoleAgentsServer.resultOf('usage.get');
    for (final list in [result['agents'], result['accounts']]) {
      final claude = (list as List).first as Map;
      claude['windows'] = {
        'five_hour': {'used_percent': 38, 'resets_at': _resetsAt},
        'seven_day': {
          'used_percent': 19,
          'resets_at': _resetsAt + 86400 * 2 + 3600,
        },
      };
    }
    return result;
  };
}

Future<void> _tapIf(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  if (finder.evaluate().isEmpty) return;
  await tester.tap(finder.first);
  await settle(tester);
}

void main() {
  // v31 (owner 1 Dec, G1): the thread's «Cambios» tab is the chat's one
  // panel on the thread's copy, with its «Guardar» (owner, 30 Nov).
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    debugWorkChangesGateway = null;
    debugWorkUsageNow = null;
    WorkFeed.disposeShared();
  });

  for (final pane in [
    WorkPane.changes,
    WorkPane.usage,
  ]) {
    testWidgets('F7 panel ${pane.name}', (tester) async {
      await _view(tester);
      debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
        _resetsAt * 1000,
      ).subtract(const Duration(hours: 3, minutes: 12));
      final env = FakeWork();
      if (pane == WorkPane.changes) _git();
      if (pane == WorkPane.usage) _usage(env);
      await tester.pumpWidget(_frame(PPanePushed(env: env, pane: pane)));
      await settle(tester);
      await settle(tester);
      await _shot(tester, 'F7-panel-${pane.name}');
      if (pane == WorkPane.changes) {
        // The file opens its diff over the panel: a capture of its own.
        final file = find.byKey(const ValueKey('git-file-src/login.dart'));
        expect(file, findsOneWidget);
        await tester.tap(file);
        await settle(tester);
        await _shot(tester, 'F7-panel-changes-diff');
      }
      if (pane == WorkPane.usage) {
        await _tapIf(tester, 'work-usage-tab-tokens');
        await _shot(tester, 'F7-panel-usage-tokens');
      }
      await endWork(tester);
    });
  }

  testWidgets('F7 cabecera del hilo', (tester) async {
    await _view(tester);
    final env = FakeWork();
    await tester.pumpWidget(
      _frame(
        WorkScreen(connection: env.connection, workId: pWorkId, hub: env.hub),
      ),
    );
    await settle(tester);
    await _shot(tester, 'F7-cabecera-hilo');
    await endWork(tester);
  });
}
