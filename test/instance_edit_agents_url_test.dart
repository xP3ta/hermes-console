// SPDX-License-Identifier: GPL-3.0-only
// The Console Agents URL in the instance editor (1.5.0 plan D6): explicit
// field under «Advanced», empty derives it, public cleartext is refused, and
// so is cleartext the Hermes sign-in would never travel to.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/instance_edit_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations_en.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connection_editor_actions.dart';

void main() {
  testWidgets('the agents URL is saved; a public http one is refused', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final storage = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = (call.arguments as Map?) ?? {};
          if (call.method == 'readAll') return storage;
          if (call.method == 'read') return storage[args['key']];
          if (call.method == 'write') storage[args['key']] = args['value'];
          if (call.method == 'delete') storage.remove(args['key']);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final manager = await ConnectionManager.create(
      await SharedPreferences.getInstance(),
    );
    addTearDown(manager.dispose);
    final original = SavedConnection(
      id: 'agents-url-owner',
      label: 'Loopback Hermes',
      host: '127.0.0.1',
      port: 8642,
      apiKey: 'synthetic-gateway',
    );
    await manager.upsertConnection(original);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: InstanceEditScreen(connManager: manager, initial: original),
      ),
    );
    await tester.pumpAndSettle();
    await openEditorAdvanced(tester);
    final field = find.byKey(const ValueKey('agents-url-field'));
    await revealEditorControl(tester, field);
    final en = StringsEn();
    // Empty: the help says when port 9131 is used.
    expect(find.text(en.acpConnectionUrlHint), findsOneWidget);

    await tester.enterText(field, 'http://agents.example.org');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    // Said under the field while typing…
    expect(find.text(en.acpBadEndpoint), findsWidgets);
    final save = find.byKey(const ValueKey('instance-save'));
    await revealEditorControl(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    // …and nothing is saved.
    expect(manager.getConnections().single.agentsUrl, isNull);

    // A LAN http URL: the Hermes sign-in would never travel there, so the
    // agents behind it could never be used (1.5.0 fix 2, item 6).
    await revealEditorControl(tester, field);
    await tester.enterText(field, 'http://192.168.1.10:9131');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text(en.acpUrlNoSignIn), findsWidgets);
    expect(find.text(en.acpBadEndpoint), findsNothing);
    await revealEditorControl(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(manager.getConnections().single.agentsUrl, isNull);

    await revealEditorControl(tester, field);
    await tester.enterText(field, ' http://127.0.0.1:9200 ');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text(en.acpBadEndpoint), findsNothing);
    await revealEditorControl(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(manager.getConnections().single.agentsUrl, 'http://127.0.0.1:9200');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
