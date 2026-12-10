import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/home_dashboard_screen.dart';
import 'package:hermes_android/core/screens/look_feel_screen.dart';
import 'package:hermes_android/core/screens/onboarding_screen.dart';
import 'package:hermes_android/core/screens/session_list_screen.dart';
import 'package:hermes_android/core/screens/settings_screen.dart';

import 'support/a11y_main_screen_harness.dart';

final _bottomNavigation = <String, Finder>{
  'home tab': find.text('Home'),
  'create tab': find.text('Create'),
  'bots tab': find.text('Bots'),
  'settings tab': find.text('Settings'),
};

// The compact dock pins its labels at 1.0x so they fit the fixed 48dp tile
// (see dock_style.dart); the full label stays available via Tooltip and
// Semantics.
final _fixedSizeDockLabels = _bottomNavigation.keys.toSet();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(installA11yPlatformMocks);
  tearDown(clearA11yPlatformMocks);

  testWidgets('home remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final manager = await createA11yManager();

    await tester.pumpWidget(
      a11yHost(HomeDashboardScreen(connManager: manager)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    await expectA11yLayoutUsable(tester, {
      'empty state': find.text(
        'Connect Console to your Hermes to get started.',
      ),
      'connect': find.text('Connect'),
      'navigation menu': find.byTooltip('Open navigation menu'),
      ..._bottomNavigation,
    }, fixedSizeText: _fixedSizeDockLabels);
  });

  testWidgets('session list remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final manager = await createA11yManager();

    await tester.pumpWidget(
      a11yHost(
        SessionListScreen(
          connection: a11yConnection,
          connManager: manager,
          clientOverride: A11yApiClient(sessions: [a11ySession()]),
          eventStreamOverride: const Stream.empty(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    await expectA11yLayoutUsable(tester, {
      'title': find.text('Conversations'),
      'menu': find.byTooltip('Menu'),
      'new session': find.byTooltip('New session'),
      'more options': find.byTooltip('More options'),
      'chats tab': find.text('Chats'),
      'automation tab': find.text('Automation'),
      'all tab': find.text('All'),
      'session title': find.text('Accessible conversation'),
      // m1472: under the title, the row's grey line with its age (a chat
      // in no folder writes none); the preview line is gone.
      'session age': find.byKey(const ValueKey('session-time-a11y-session')),
      ..._bottomNavigation,
    }, fixedSizeText: _fixedSizeDockLabels);
  });

  testWidgets('chat remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    await pumpA11yChat(tester);

    await expectA11yLayoutUsable(tester, {
      'menu': find.byTooltip('Menu'),
      // Vistas v3: [Vistas] [Ajustes] where «+» was (new chat is Ajustes').
      'views': find.byKey(const ValueKey('chat-views-button')),
      'conversation settings': find.byTooltip('This conversation'),
      // Tramo 11: the header's title, where the activity pill was.
      'header title': find.byKey(const ValueKey('chat-header-title')),
      'composer': find.byKey(const ValueKey('chat-composer-host')),
      'user message': find.text('Review the release').last,
      'assistant message': find.text('The release is ready.'),
      'edit message': find.byTooltip('Edit message'),
      'copy message': find.byTooltip('Copy message'),
    });
    await expectA11yChatHeaderUsable(tester);
    // Search and conversation settings live behind «Ajustes» in the header
    // (Vistas v3; the composer notch before). It floats over the transcript
    // like the activity pill, so scrolled messages may pass under it; check
    // it against the fixed chrome only.
    await expectA11yLayoutUsable(tester, {
      'conversation settings': find.byKey(
        const ValueKey('chat-settings-button'),
      ),
      'composer': find.byKey(const ValueKey('chat-composer-host')),
      'views': find.byKey(const ValueKey('chat-views-button')),
    });
  });

  testWidgets('settings remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final manager = await createA11yManager();

    await tester.pumpWidget(
      a11yHost(
        SettingsScreen(connection: a11yConnection, connManager: manager),
      ),
    );
    await tester.pump();

    await expectA11yLayoutUsable(tester, {
      'connection section': find.text('connection'),
      'connection label': find.textContaining('Accessibility fixture').last,
      'manage instances': find.text('Manage instances'),
      // L7: Aspecto is one screen; in the list it is its section's one row
      // (the section caption and the row both say «Appearance»).
      'appearance section and row': find.text('Appearance'),
    });
  });

  // L7: the controls that were cards of the list's Appearance section live
  // on the one Aspecto screen now, and stay usable there at 200 percent.
  testWidgets('Aspecto remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final manager = await createA11yManager();

    await tester.pumpWidget(
      a11yHost(
        LookFeelScreen(connection: a11yConnection, connManager: manager),
      ),
    );
    await tester.pump();

    Finder key(String value) => find.byKey(ValueKey(value));
    // The screen is a long lazy list: each control is built when it is
    // scrolled to, so each is checked there.
    final targets = <String, Finder>{
      'themes': key('lfl-more-themes'),
      'font': key('lfl-font-system'),
      'chat wallpaper': key('settings-chat-wallpaper'),
      'floating dock': find.text('Use floating dock'),
      'dock settings': key('settings-dock'),
      'pets': key('lfl-pets'),
      'characters': key('settings-characters'),
      'haptics': find.text('Haptic feedback'),
      'language': find.text('Language'),
      'header name': find.text('Header name'),
      'open bots on launch': find.text('Open Bots on launch'),
    };
    for (final MapEntry(key: name, value: target) in targets.entries) {
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await expectA11yLayoutUsable(tester, {name: target});
    }
  });

  testWidgets('profiles remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    await pumpA11yProfiles(tester);

    await expectA11yLayoutUsable(tester, {
      // The main profile wears its visible name, not the server's.
      'default profile': find.text('Hermes'),
      'release profile': find.text('release'),
      'default actions': find.byKey(const ValueKey('profile-more-default')),
      'release actions': find.byKey(const ValueKey('profile-more-release')),
      'new profile': find.byTooltip('New profile'),
      'reload': find.byTooltip('Reload'),
      ..._bottomNavigation,
    }, fixedSizeText: _fixedSizeDockLabels);
  });

  testWidgets('onboarding remains usable at 200 percent on a compact phone', (
    tester,
  ) async {
    useA11yPhoneView(tester);
    final manager = await createA11yManager(onboarded: false);

    await tester.pumpWidget(
      a11yHost(OnboardingScreen(connManager: manager, onDone: () {})),
    );
    // The opening plays: let it end.
    await tester.pump(const Duration(seconds: 3));

    await expectA11yLayoutUsable(
      tester,
      {
        'welcome': find.text('Connect an agent'),
        // The three ways in, as cards.
        'nous': find.text('Nous Portal account'),
        'server': find.text('Manual dashboard'),
        'scan': find.text('Scan a code or find my server'),
        'pairing': find.text('Pair with a setup command'),
        // The headline follows the system size up to 1.35x: at 2x it would break
        // words on a 320 dp phone.
      },
      fixedSizeText: {'welcome'},
    );
    expect(find.byKey(const ValueKey('onboarding-way-ssh')), findsNothing);
    // SSH keeps the same large-text accessibility checks in its new home.
    final manual = find.byKey(const ValueKey('onboarding-manual'));
    await tester.ensureVisible(manual);
    await tester.pumpAndSettle();
    await tester.tap(manual);
    await tester.pumpAndSettle();
    await expectA11yLayoutUsable(tester, {
      'direct route': find.text('Direct'),
      'ssh route': find.text('SSH'),
    });
    await tester.tap(find.byKey(const ValueKey('cnx-tab-ssh')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cnx-ssh-host')), findsOneWidget);
  });
}
