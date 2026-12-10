// Family P captures (the thread's panes: Cambios,
// Consumo) at 412×915 and on the Fold open (≈1020×770, estimated), with the
// geometry printed. SEGUNDO_NIVEL_DIR=<dir> writes PNG;
// SEGUNDO_NIVEL_THEME=light uses the light theme.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_scope.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_screen.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_usage_view.dart'
    show debugWorkUsageNow;
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart'
    show HermesSegmentedControl;
import 'package:hermes_android/core/work_hermes/work_git_copy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/hilos/p_panes_support.dart';
import 'console_agents/support/hilos_redesign_support.dart' show loadAppFonts;
import 'console_agents/support/work_fake_client.dart';

final _dir = Platform.environment['SEGUNDO_NIVEL_DIR'];
final _light = Platform.environment['SEGUNDO_NIVEL_THEME'] == 'light';
final _key = GlobalKey();

const _sizes = {'412': Size(412, 915), 'fold': Size(1020, 770)};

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

String _r(Rect r) =>
    '${r.width.toStringAsFixed(1)}×${r.height.toStringAsFixed(1)} '
    '@(${r.left.toStringAsFixed(1)},${r.top.toStringAsFixed(1)})';

void _measure(WidgetTester tester, String name) {
  final out = <String>['[$name]'];
  final bar = find.byType(AppBar);
  if (bar.evaluate().isNotEmpty) {
    final title = find.descendant(of: bar.first, matching: find.byType(Text));
    out.add(
      '  appbar ${_r(tester.getRect(bar.first))}, '
      'texts=${title.evaluate().length}',
    );
  }
  for (final e
      in find
          .byWidgetPredicate((w) => w is HermesSegmentedControl)
          .evaluate()) {
    out.add('  segmented ${_r(tester.getRect(find.byWidget(e.widget)))}');
  }
  for (final key in [
    'work-review',
    'git-files-card',
    'git-file-list',
    'ght-stage-all',
    'ght-scope',
    'ght-file-count',
    'git-commit-bar',
    'git-commit',
  ]) {
    final f = find.byKey(ValueKey(key));
    if (f.evaluate().isNotEmpty) {
      out.add('  $key ${_r(tester.getRect(f.first))}');
    }
  }
  for (final prefix in [
    'work-usage-',
    'p-usage-window-',
  ]) {
    for (final e
        in find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(prefix),
            )
            .evaluate()) {
      final k = (e.widget.key! as ValueKey<String>).value;
      out.add('  $k ${_r(tester.getRect(find.byKey(ValueKey(k)).first))}');
    }
  }
  // ignore: avoid_print
  print(out.join('\n'));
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

  for (final MapEntry(key: size, value: logical) in _sizes.entries) {
    for (final pane in [
      WorkPane.changes,
      WorkPane.usage,
    ]) {
      testWidgets('P: panel ${pane.name} a $size', (tester) async {
        tester.view.physicalSize = logical;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final env = FakeWork();
        if (pane == WorkPane.changes) pUseGit();
        // The fixture's window resets on 27 Nov 2026 19:50 UTC; the capture
        // is read two hours before it.
        debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
          1795809000 * 1000,
        ).subtract(const Duration(hours: 2));
        await tester.pumpWidget(
          RepaintBoundary(
            key: _key,
            child: workApp(
              PPanePushed(env: env, pane: pane),
              theme: _light ? AppTheme.hermesRedLight : null,
            ),
          ),
        );
        await settle(tester);
        await settle(tester);
        _measure(tester, 'P-${pane.name}-$size');
        await _shot(tester, 'P-${pane.name}-$size');
        await endWork(tester);
      });
    }
    testWidgets('P: consumo con ayudantes a $size', (tester) async {
      tester.view.physicalSize = logical;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      pUseUsageTree(env);
      debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
        1795809000 * 1000,
      ).subtract(const Duration(hours: 2));
      await tester.pumpWidget(
        RepaintBoundary(
          key: _key,
          child: workApp(
            PPanePushed(env: env, pane: WorkPane.usage),
            theme: _light ? AppTheme.hermesRedLight : null,
          ),
        ),
      );
      await settle(tester);
      await settle(tester);
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -4000));
      await settle(tester);
      _measure(tester, 'P-usage-ayudantes-$size');
      await _shot(tester, 'P-usage-ayudantes-$size');
      await endWork(tester);
    });
  }

  // On the Fold open the thread's screen is wide (≥ 840): the pane sits in
  // a column beside the thread (`WorkPaneBody`), not over it.
  for (final pane in [
    WorkPane.changes,
    WorkPane.usage,
  ]) {
    testWidgets('P: panel ${pane.name} al lado del hilo (Fold)', (
      tester,
    ) async {
      tester.view.physicalSize = _sizes['fold']!;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = FakeWork();
      if (pane == WorkPane.changes) pUseGit();
      debugWorkUsageNow = () => DateTime.fromMillisecondsSinceEpoch(
        1795809000 * 1000,
      ).subtract(const Duration(hours: 2));
      await tester.pumpWidget(
        RepaintBoundary(
          key: _key,
          child: workApp(
            WorkScreen(
              connection: env.connection,
              workId: pWorkId,
              hub: env.hub,
              initialPane: pane,
            ),
            theme: _light ? AppTheme.hermesRedLight : null,
          ),
        ),
      );
      await settle(tester);
      await settle(tester);
      _measure(tester, 'P-${pane.name}-fold-lado');
      await _shot(tester, 'P-${pane.name}-fold-lado');
      await endWork(tester);
    });
  }
}
