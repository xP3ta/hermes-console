import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/cron_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A listing read for one scope that lands after the user switched to the
/// other one belongs to the old scope: it must not be painted (nor handed
/// to the launcher widget) under the new one.
void main() {
  testWidgets('a late read of the previous scope is not shown', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final reads = <(String?, Completer<void>)>[];
    final client = DashboardClient(
      host: 'hermes.local',
      manualToken: 'token',
      httpClientOverride: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/cron/jobs') {
          final profile = request.url.queryParameters['profile'];
          final gate = Completer<void>();
          reads.add((profile, gate));
          await gate.future;
          return http.Response(
            jsonEncode([
              {
                'id': profile == 'all' ? 'all-job' : 'active-job',
                'name': profile == 'all' ? 'Other profile job' : 'Active job',
                'profile': profile == 'all' ? 'research' : 'default',
                'schedule': '0 9 * * *',
                'enabled': true,
              },
            ]),
            200,
          );
        }
        return http.Response('{}', 404);
      }),
    );

    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        theme: AppTheme.fromId('dark'),
        home: CronScreen(
          connection: SavedConnection(
            id: 'cron-scope-race',
            label: 'QA',
            host: 'hermes.local',
            port: 8642,
            apiKey: 'gateway-key',
            useHttps: true,
          ),
          clientOverride: client,
          profileOverride: 'research',
        ),
      ),
    );
    await settle();
    expect(reads.single.$1, 'research');
    reads.single.$2.complete();
    await settle();
    expect(find.text('Active job'), findsOneWidget);

    // «All» is read; before it answers the user goes back to this profile.
    await tester.tap(find.text('All'));
    await settle();
    expect(reads.last.$1, 'all');
    final allRead = reads.last.$2;
    await tester.tap(find.text('This profile'));
    await settle();
    allRead.complete();
    await settle();

    expect(
      find.text('Other profile job'),
      findsNothing,
      reason: 'the listing of «All» was painted under «This profile»',
    );
    expect(reads.last.$1, 'research');

    reads.last.$2.complete();
    await settle();
    expect(find.text('Active job'), findsOneWidget);
    expect(find.text('Other profile job'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
