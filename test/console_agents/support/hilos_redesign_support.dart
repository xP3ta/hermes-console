// Scenarios of the approved Hilos design (28 nov) over the work fixtures:
// a profile's chat with a running thread (no proposal), one asking for a
// file change, one ready to save; real fonts for the review screenshots.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_console_agents_server.dart';
import 'work_fake_client.dart';

const runningWork = 'wrk_Lg1nF1xAAAAAAAAAAAAAAA';
const proposedWork = 'wrk_Pr0p0salAAAAAAAAAAAAAA';
const chatSession = 'fb4d759a';

/// Screenshots are written only when asked (never in the gate).
final bool shotsWanted = Platform.environment['HILOS_SHOTS'] == '1';
const String shotsDir = '/var/tmp/hilos-impl-android';

/// The fixture's running thread, shaped by [edit].
Map<String, dynamic> runningRow([
  void Function(Map<String, dynamic> work)? edit,
]) {
  final list = FakeConsoleAgentsServer.resultOf('work.list');
  final row = (list['works'] as List<dynamic>)
      .cast<Map<String, dynamic>>()
      .firstWhere((w) => w['id'] == runningWork);
  edit?.call(row);
  return row;
}

/// Claude at work with its helpers, nothing waiting for the owner.
Map<String, dynamic> workingRow() => runningRow((w) {
  w['attention'] = null;
  w['needs_count'] = 0;
  for (final agent in (w['agents'] as List).cast<Map<String, dynamic>>()) {
    if (agent['session'] == 'cas_C0deAAAAAAAAAAAAAAAAAA') {
      agent['turn'] = 'running';
    }
  }
  w['current'] = {
    'stage': 1,
    'session': 'cas_C0deAAAAAAAAAAAAAAAAAA',
    'kind': 'tool',
    'task': null,
    'tool': {'name': 'read_file', 'detail': 'README.md'},
    'since': 1795800121.0,
  };
  for (final stage in (w['stages'] as List).cast<Map<String, dynamic>>()) {
    if (stage['kind'] == 'code') stage['state'] = 'now';
  }
});

/// The thread done, its changes not saved.
Map<String, dynamic> toSaveRow() => runningRow((w) {
  w['state'] = 'done';
  w['attention'] = null;
  w['needs_count'] = 0;
  w['current'] = null;
  for (final agent in (w['agents'] as List).cast<Map<String, dynamic>>()) {
    agent['turn'] = 'idle';
  }
  for (final sub in (w['subagents'] as List).cast<Map<String, dynamic>>()) {
    sub['status'] = 'completed';
  }
  for (final stage in (w['stages'] as List).cast<Map<String, dynamic>>()) {
    stage['state'] = stage['kind'] == 'save' ? 'now' : 'done';
    stage['ended_at'] = 1795800160.0;
    stage['started_at'] ??= 1795800130.0;
  }
});

/// A card to change one file (with its diff), safe to allow from the strip.
Map<String, dynamic> fileNeed() => {
  'id': 'need_apr_file',
  'kind': 'approval',
  'work': runningWork,
  'session': 'cas_C0deAAAAAAAAAAAAAAAAAA',
  'agent': 'claude',
  'title': 'Arreglar el inicio de sesión',
  'since': 1795800125.0,
  'subagent': null,
  'approval': {
    'request_id': 'apr_file',
    'title': 'Allow Claude Code to change README.md?',
    'command': '',
    'choices': ['deny', 'once'],
    'cwd': '/home/me/work/tienda',
    'files': [
      {
        'path': 'README.md',
        'kind': 'update',
        'diff': '@@ -1,2 +1,3 @@\n # Tienda\n Repositorio de pruebas.\n+Hecho con Hilos.\n',
      },
    ],
    'files_total': 1,
  },
};

/// [env] lists only [works] and [needs].
void serve(
  FakeWork env,
  List<Map<String, dynamic>> works, {
  List<Map<String, dynamic>> needs = const [],
}) {
  env.client.answers['work.list'] = (_) => {
    'works': works,
    'rev': 9,
    'more': false,
  };
  env.client.answers['needs.list'] = (_) => {
    'needs': needs,
    'count': needs.length,
  };
  env.client.answers['work.get'] = (params) => {
    'work': {
      ...works.firstWhere(
        (w) => w['id'] == params['work'],
        orElse: () => works.first,
      ),
      'brief': 'Añade una línea al final del README.',
    },
    'sessions': <Object>[],
  };
  env.client.answers['session.resume'] = (params) {
    final sessions =
        FakeConsoleAgentsServer.resultOf('session.list')['sessions']
            as List<dynamic>;
    final row = sessions.cast<Map<String, dynamic>>().firstWhere(
      (s) => s['id'] == params['session'],
      orElse: () => {...sessions.first as Map, 'id': params['session']},
    );
    return {
      'session': row,
      'events': <Object>[],
      'more': false,
      'open_approvals': <Object>[],
      'running': false,
    };
  };
  env.client.answers['session.detach'] = (_) => <String, dynamic>{};
  env.client.answers['approval.respond'] = (_) => <String, dynamic>{};
}

/// The app's own fonts, so a screenshot reads as the phone does.
Future<void> loadAppFonts() async {
  for (final (family, asset) in const [
    ('Inter', 'assets/fonts/Inter.ttf'),
    ('Montserrat', 'assets/fonts/Montserrat.ttf'),
    ('Nunito', 'assets/fonts/Nunito.ttf'),
    ('JetBrainsMono', 'assets/fonts/JetBrainsMono.ttf'),
    ('HermesSymbols', 'assets/fonts/HermesSymbols.ttf'),
    ('HermesSymbolsFilled', 'assets/fonts/HermesSymbolsFilled.ttf'),
    // The whole app under test resolves the default family to Roboto (no
    // theme profile is read): the app's Inter stands in for it.
    ('Roboto', 'assets/fonts/Inter.ttf'),
  ]) {
    await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
  }
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File(
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  if (root != null && icons.existsSync()) {
    final bytes = ByteData.sublistView(icons.readAsBytesSync());
    await (FontLoader('MaterialIcons')..addFont(Future.value(bytes))).load();
  }
}

/// Writes what [finder] paints (a [RepaintBoundary] or under one) to
/// [shotsDir]/[name].png, when screenshots are wanted.
Future<void> shoot(WidgetTester tester, Finder finder, String name) async {
  if (!shotsWanted) return;
  await tester.runAsync(() async {
    var object = tester.renderObject(finder);
    while (object is! RenderRepaintBoundary) {
      object = object.parent!;
    }
    final image = await object.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$shotsDir/$name.png')..createSync(recursive: true);
    file.writeAsBytesSync(data!.buffer.asUint8List());
  });
}
