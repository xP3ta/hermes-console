// Family I captures (official marks without a tile, the profile's own face in
// the thread header): the Equipo pane with every agent of the plugin's
// catalog, connector rows, and the thread header led by the main profile, at
// 412×915 and on the Fold open (≈1020×770, estimated), with the geometry
// printed. SEGUNDO_NIVEL_DIR=<dir> writes PNG; SEGUNDO_NIVEL_THEME=light
// uses the light theme.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/connector_logo.dart';
import 'package:hermes_android/core/console_agents/ui/work/work_widgets.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/design/list.dart';
import 'package:hermes_android/core/design/tokens.dart';
import 'package:hermes_android/core/models/profile_identity.dart';
import 'package:hermes_android/core/services/bot_roster_store.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart'
    show HeaderMascotScope;
import 'package:hermes_android/core/widgets/mascot/header_mascot.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'console_agents/support/hilos_redesign_support.dart'
    show loadAppFonts;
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
    out.add('  appbar ${_r(tester.getRect(bar.first))}');
  }
  for (final e
      in find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                [
                  'agent-mark-',
                  'agent-initials-',
                  'agent-neutral-',
                  'work-available-',
                  'header-mascot',
                  'mission-avatar-',
                  'connector-',
                  'service-brand-',
                  'i-row-',
                ].any((p) => (w.key! as ValueKey<String>).value.startsWith(p)),
          )
          .evaluate()) {
    final k = (e.widget.key! as ValueKey<String>).value;
    final box = e.renderObject;
    if (box is RenderBox && box.hasSize) {
      final rect = box.localToGlobal(Offset.zero) & box.size;
      out.add('  $k ${_r(rect)}');
    }
  }
  // ignore: avoid_print
  print(out.join('\n'));
}

Widget _frame(Widget home) => RepaintBoundary(
  key: _key,
  child: HeaderMascotScope(
    builder: buildHeaderMascot,
    child: workApp(home, theme: _light ? AppTheme.hermesRedLight : null),
  ),
);

class _Connectors extends StatelessWidget {
  const _Connectors();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Conectores')),
    body: ListView(
      padding: const EdgeInsets.all(HermesSpace.x4),
      children: [
        HermesListGroup(
          children: [
            for (final (slug, name) in const [
              ('github', 'GitHub'),
              ('notion', 'Notion'),
              ('linear', 'Linear'),
              ('mi-servidor', 'Mi servidor'),
            ])
              HermesListRow(
                key: ValueKey('i-row-connector-$slug'),
                leading: ConnectorLogo(name: slug, title: name),
                title: name,
                value: 'Conectado',
              ),
          ],
        ),
        const SizedBox(height: HermesSpace.x4),
        HermesListGroup(
          children: [
            for (final (slug, name) in const [
              ('github', 'GitHub'),
              ('sentry', 'Sentry'),
              ('airtable', 'Airtable'),
            ])
              HermesListRow(
                key: ValueKey('i-row-service-$slug'),
                leading: ServiceMark(slug: slug, label: name, size: 32),
                title: name,
                value: 'Del hilo',
              ),
          ],
        ),
      ],
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProfileIdentities.instance.reset();
    BotRosterRegistry.shared.forget('c1');
  });
  tearDown(() {
    ProfileIdentities.instance.reset();
    BotRosterRegistry.shared.forget('c1');
    WorkFeed.disposeShared();
  });

  for (final MapEntry(key: size, value: logical) in _sizes.entries) {
    testWidgets('I: filas de conector a $size', (tester) async {
      tester.view.physicalSize = logical;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_frame(const _Connectors()));
      await tester.pump();
      _measure(tester, 'I-conectores-$size');
      await _shot(tester, 'I-conectores-$size');
    });
  }
}
