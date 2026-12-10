// The client of Hilos for widget tests: ready from the start, no socket and
// no timers. It answers from the same fixtures as the fake service and
// records every request, so a test can assert exactly what would be sent.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/console_agents/console_agents_client.dart';
import 'package:hermes_android/core/console_agents/console_agents_errors.dart';
import 'package:hermes_android/core/console_agents/console_agents_hub.dart';
import 'package:hermes_android/core/console_agents/work_feed.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'fake_console_agents_server.dart';

typedef FakeWorkAnswer =
    FutureOr<Object?> Function(Map<String, dynamic> params);

class FakeWorkClient extends ConsoleAgentsClient {
  FakeWorkClient({List<String>? features, super.readOnly})
    : said = {...features ?? FakeConsoleAgentsServer.allFeatures},
      super(
        resolveEndpoint: () async => throw StateError('no socket in tests'),
        bearer: _noBearer,
      );

  static Future<String?> _noBearer({bool forceRefresh = false}) async => null;

  final Set<String> said;
  final List<(String, Map<String, dynamic>)> calls = [];
  final Map<String, FakeWorkAnswer> answers = {};

  /// Agents the server lists, with the marks the app bundles.
  List<Map<String, dynamic>> agentRows = [
    for (final (id, label, mark) in const [
      ('claude', 'Claude Code', 'claudecode-color.svg'),
      ('codex', 'Codex', 'codex-color.svg'),
      ('opencode', 'OpenCode', 'opencode'),
    ])
      {
        'id': id,
        'label': label,
        'kind': 'builtin',
        'custom': false,
        'program': id,
        'args': <String>[],
        'installed': true,
        'login': '$id login',
        'install': 'install $id',
        'mark': mark,
        'continues': true,
        'asks_checked': true,
      },
  ];

  final ValueNotifier<ConsoleAgentsStatus> fakeStatus = ValueNotifier(
    const ConsoleAgentsStatus(
      ConsoleAgentsConnectionState.ready,
      generation: 1,
    ),
  );
  final StreamController<ConsoleAgentsGlobalEvent> fakeEvents =
      StreamController<ConsoleAgentsGlobalEvent>.broadcast(sync: true);

  /// Plugin 1.2.0 (`dashboard/personal/methods.py`): `work.confirm` of a
  /// bot's thread refuses `full` (`bot_forbidden`). Every proposal of these
  /// tests is a bot's.
  void refuseFullForBots() => answers['work.confirm'] = (p) {
    final edits = p['edits'];
    if (edits is Map && edits['permissions'] == 'full') {
      throw const ConsoleAgentsRpcException(
        method: 'work.confirm',
        code: -32000,
        reason: ConsoleAgentsRpcReason.botForbidden,
        message: "a bot's work cannot have full access",
      );
    }
    return FakeConsoleAgentsServer.resultOf('work.confirm');
  };

  List<Map<String, dynamic>> sent(String method) => [
    for (final (m, p) in calls)
      if (m == method) p,
  ];

  @override
  ValueListenable<ConsoleAgentsStatus> get status => fakeStatus;

  @override
  Set<String> get features => said;

  @override
  bool supports([String word = 'work']) =>
      said.contains('work') && said.contains(word);

  @override
  Stream<ConsoleAgentsGlobalEvent> get globalEvents => fakeEvents.stream;

  @override
  void start() {}

  @override
  void reconnect() {}

  @override
  Future<Object?> request(String method, [Map<String, dynamic>? params]) async {
    final p = params == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(params);
    calls.add((method, p));
    final answer = answers[method];
    if (answer != null) return answer(p);
    if (method == 'agents.list') return {'agents': agentRows};
    if (method == 'work.get') {
      // Another thread of the list: its own row, with a brief (`work.get`
      // gives it whole), never the fixture's thread under another id.
      final detail = FakeConsoleAgentsServer.resultOf('work.get');
      final id = p['work'];
      if (id is String && (detail['work'] as Map)['id'] != id) {
        final list = answers['work.list'];
        final listed = list == null
            ? FakeConsoleAgentsServer.resultOf('work.list')
            : await list(<String, dynamic>{});
        final rows = (listed as Map)['works'] as List;
        for (final row in rows.cast<Map<String, dynamic>>()) {
          if (row['id'] != id) continue;
          return {
            'work': {
              ...row,
              'brief': row['brief'] ?? 'Encargo: ${row['title']}',
            },
            'sessions': <Object>[],
          };
        }
      }
      return detail;
    }
    if (FakeConsoleAgentsServer.workFixtures.containsKey(method)) {
      return FakeConsoleAgentsServer.resultOf(method);
    }
    throw ConsoleAgentsRpcException(
      method: method,
      code: -32601,
      reason: ConsoleAgentsRpcReason.other,
      message: '',
    );
  }
}

/// A fake client with the hub and the saved connection that lead to it.
class FakeWork {
  FakeWork({List<String>? features, this.readOnly = false})
    : client = FakeWorkClient(features: features, readOnly: readOnly) {
    hub = ConsoleAgentsHub(
      healthProbe: (_) async => true,
      healthRetry: Duration.zero,
      bearerSource: (_) =>
          (bearer: ({bool forceRefresh = false}) async => 'tok', close: () {}),
      clientFactory: (_, _, _) => client,
    );
  }

  final FakeWorkClient client;
  final bool readOnly;
  late final ConsoleAgentsHub hub;

  SavedConnection get connection => SavedConnection(
    id: 'c1',
    label: 'Mi servidor',
    host: '127.0.0.1',
    port: 8642,
    apiKey: '',
    agentsUrl: 'http://127.0.0.1:9',
    readOnly: readOnly,
  );
}

/// The app around a screen, in Spanish.
Widget workApp(Widget home, {double textScale = 1, ThemeData? theme}) =>
    MaterialApp(
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      locale: const Locale('es'),
      theme: theme ?? AppTheme.hermesRedDark,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: home,
    );

/// Lets the fake answers and the feed's batched notice arrive. The loaders
/// animate forever, so `pumpAndSettle` is not used.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Ends a test with no feed or timer left behind.
Future<void> endWork(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  WorkFeed.disposeShared();
  await tester.pump(const Duration(seconds: 1));
}
