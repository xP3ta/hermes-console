import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/agent_profile.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/screens/profiles_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_api_client.dart';

final a11yConnection = SavedConnection(
  id: 'a11y-main-screens',
  label: 'Accessibility fixture',
  host: 'hermes.example.test',
  port: 443,
  apiKey: 'fixture-token',
  useHttps: true,
);

Session a11ySession() => Session(
  id: 'a11y-session',
  title: 'Accessible conversation',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 4,
  isActive: true,
  preview: 'Review the release',
  startedAt: 1,
);

List<Map<String, dynamic>> a11yTranscript() => const [
  {
    'id': 'user-row',
    'message_id': 'user-row',
    'role': 'user',
    'content': 'Review the release',
  },
  {
    'id': 'tool-call-row',
    'message_id': 'tool-call-row',
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 'tool-call',
        'type': 'function',
        'function': {'name': 'terminal', 'arguments': '{}'},
      },
    ],
  },
  {
    'id': 'tool-result-row',
    'message_id': 'tool-result-row',
    'role': 'tool',
    'tool_call_id': 'tool-call',
    'content': 'Checks completed',
  },
  {
    'id': 'assistant-row',
    'message_id': 'assistant-row',
    'role': 'assistant',
    'content': 'The release is ready.',
  },
];

void installA11yPlatformMocks() {
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => call.method == 'readAll' ? <String, String>{} : null,
  );
  for (final name in const [
    'dexterous.com/flutter/local_notifications',
    'flutter_foreground_task/methods',
    'flutter_foreground_task/background',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }
}

void clearA11yPlatformMocks() {
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  for (final name in const [
    'plugins.it_nomads.com/flutter_secure_storage',
    'dexterous.com/flutter/local_notifications',
    'flutter_foreground_task/methods',
    'flutter_foreground_task/background',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), null);
  }
}

Future<ConnectionManager> createA11yManager({bool onboarded = true}) async {
  SharedPreferences.setMockInitialValues({
    if (onboarded) 'onboarding_done': true,
    'dock_use_dock': false,
  });
  return ConnectionManager.create(await SharedPreferences.getInstance());
}

Widget a11yHost(Widget child, {double textScale = 2}) => MaterialApp(
  locale: const Locale('en'),
  theme: AppTheme.fromId('dark'),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: child,
);

const a11yPhoneSize = Size(360, 690);

void useA11yPhoneView(WidgetTester tester) {
  tester.view.physicalSize = a11yPhoneSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Proves that the named [targets] stay usable on the compact phone view at
/// [textScale]: every match is rendered at least at the requested text scale,
/// scrolled fully inside the viewport, hit-testable (nothing overlays or clips
/// it) and does not overlap any other target that is on screen at the same
/// time.
///
/// Matching one control is not enough: a layout that clamps or overlays the
/// rest of the screen would still leave that control visible. AppBar titles
/// are exempt from the scale check because Flutter clamps them at 1.34x.
///
/// The scale check reads the scaler every rendered paragraph of a target
/// lays out with, not the ambient MediaQuery. Targets whose text production
/// pins on purpose must be named in [fixedSizeText]; they keep every other
/// check.
Future<void> expectA11yLayoutUsable(
  WidgetTester tester,
  Map<String, Finder> targets, {
  double textScale = 2,
  Set<String> fixedSizeText = const {},
}) async {
  expect(tester.takeException(), isNull);
  final viewport =
      Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);

  for (final name in fixedSizeText) {
    expect(targets, contains(name), reason: '$name is not a target');
  }

  final resolved = <String, Finder>{};
  final fixedSize = <String>{};
  for (final entry in targets.entries) {
    final elements = entry.value.evaluate().toList();
    expect(elements, isNotEmpty, reason: '${entry.key} is not on screen');
    for (var index = 0; index < elements.length; index++) {
      final element = elements[index];
      final name = '${entry.key}[$index]';
      if (fixedSizeText.contains(entry.key)) fixedSize.add(name);
      resolved[name] = find.byElementPredicate(
        (candidate) => identical(candidate, element),
        description: entry.key,
      );
    }
  }

  Rect? rectOf(Finder finder) =>
      finder.evaluate().isEmpty ? null : tester.getRect(finder);

  // The part of the screen in which [finder] can currently be seen: the
  // viewport narrowed by its nearest scroll view.
  Rect clipOf(Finder finder) {
    final scrollables = find.ancestor(
      of: finder,
      matching: find.byType(Scrollable),
    );
    if (scrollables.evaluate().isEmpty) return viewport;
    return viewport.intersect(tester.getRect(scrollables.first));
  }

  bool within(Rect rect, Rect bounds) =>
      rect.left >= bounds.left - 0.5 &&
      rect.top >= bounds.top - 0.5 &&
      rect.right <= bounds.right + 0.5 &&
      rect.bottom <= bounds.bottom + 0.5;

  for (final entry in resolved.entries) {
    final name = entry.key;
    final target = entry.value;
    await tester.ensureVisible(target);
    await tester.pump();
    // fh1215: the transcript scrolls under the floating header, so a row
    // brought to the viewport's top edge lands under it. Like a reader,
    // bring transcript targets to the middle of the screen instead.
    final headers = find.byType(FloatingChatHeader);
    if (headers.evaluate().isNotEmpty &&
        find.ancestor(of: target, matching: headers).evaluate().isEmpty &&
        Scrollable.maybeOf(tester.element(target)) != null) {
      await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: name);

    // fh1215: the floating chat header clamps its text like an app bar
    // title (1.34x); tramo 11: its title, which took the pill's place.
    // [expectA11yChatHeaderUsable] checks that clamp is the header's own.
    final inAppBar =
        find
            .ancestor(of: target, matching: find.byType(AppBar))
            .evaluate()
            .isNotEmpty ||
        find
            .ancestor(of: target, matching: find.byType(FloatingChatHeader))
            .evaluate()
            .isNotEmpty;
    if (!inAppBar) {
      expect(
        MediaQuery.textScalerOf(tester.element(target)).scale(10),
        greaterThanOrEqualTo(10 * textScale - 0.01),
        reason: '$name is not laid out at ${textScale}x text',
      );
      // The ambient MediaQuery says nothing about what is painted: a Text
      // can pass its own scaler. Check the scaler each rendered paragraph
      // actually lays out with.
      final paragraphs = fixedSize.contains(name)
          ? const <RenderParagraph>[]
          : _renderedTextOf(tester.element(target));
      for (final paragraph in paragraphs) {
        expect(
          paragraph.textScaler.scale(14) / 14,
          greaterThanOrEqualTo(textScale - 0.01),
          reason:
              '$name renders "${paragraph.text.toPlainText()}" with '
              '${paragraph.textScaler}, not at ${textScale}x text',
        );
      }
    }

    final rect = rectOf(target)!;
    expect(rect.width, greaterThan(0), reason: '$name has no width');
    expect(rect.height, greaterThan(0), reason: '$name has no height');
    final clip = clipOf(target);
    expect(
      within(rect, clip),
      isTrue,
      reason: '$name $rect is not fully inside the visible area $clip',
    );
    expect(
      target.hitTestable(),
      findsOneWidget,
      reason: '$name is covered or clipped',
    );

    for (final other in resolved.entries) {
      if (other.key == name) continue;
      final otherRect = rectOf(other.value);
      // A target scrolled partly out of view is checked on its own turn.
      if (otherRect == null || !within(otherRect, clipOf(other.value))) {
        continue;
      }
      // fh1215: a transcript row scrolled under the floating header is
      // covered by design (it is hit-tested on its own turn, once brought
      // into view).
      if (find.byType(FloatingChatHeader).evaluate().isNotEmpty &&
          other.value.hitTestable().evaluate().isEmpty) {
        continue;
      }
      // The transcript scrolls UNDER the floating header: one of its rows
      // and a control of the header may share pixels, by design. Each is
      // still checked on its own turn (visible, tappable).
      bool inHeader(Finder finder) => find
          .ancestor(of: finder, matching: find.byType(FloatingChatHeader))
          .evaluate()
          .isNotEmpty;
      bool scrolls(Finder finder) =>
          Scrollable.maybeOf(tester.element(finder)) != null;
      if (inHeader(target) != inHeader(other.value) &&
          (scrolls(target) || scrolls(other.value))) {
        continue;
      }
      final overlap = rect.intersect(otherRect);
      expect(
        overlap.width <= 1 || overlap.height <= 1,
        isTrue,
        reason: '$name $rect overlaps ${other.key} $otherRect',
      );
    }
  }
}

/// Tramo 11 (the owner): the chat's header is a title centred between two
/// capsules (the menu; [Vistas] [Ajustes]); no pill, no face, no island at
/// rest. What `'header pill'` proved in [expectA11yLayoutUsable] (the
/// header says who you talk to, on screen, at the header's text size)
/// this proves of the title, and that the capsule buttons are there to be
/// touched:
///
/// * the title is drawn, not only said to a screen reader (the header
///   drops it, keeping its semantics, where it would not fit);
/// * the chat's own title ([a11ySession]), on one line. Carril J
///   (ae85a029, b57e9bab: «a long title at 360 dp: the same title, cut on
///   one line»): the title is the chat's, of any length, no longer the
///   profile's short name, so one too long for the room between the
///   capsules is cut by its ellipsis, never wrapped or clipped; a screen
///   reader still hears it whole, as a header;
/// * at the reader's text size up to the header's clamp
///   ([FloatingChatHeader.maxTextScale]), never below it;
/// * its touch target is 48 dp high (tramo 15);
/// * the menu (alone in its capsule) is touched on 48×48 (tramo 16); the
///   panel and Ajustes (which opens «Buscar»), side by side in theirs, are
///   touched 48 high on their 44 width (ronda 150, one pattern for both).
///
/// Visibility, hit testing and overlaps are [expectA11yLayoutUsable]'s:
/// name the title and the buttons among its targets.
Future<void> expectA11yChatHeaderUsable(
  WidgetTester tester, {
  double textScale = 2,
}) async {
  expect(
    find.byKey(const ValueKey('chat-header-title-hidden')),
    findsNothing,
    reason: 'the header title is only said to a screen reader, not drawn',
  );
  final title = find.byKey(const ValueKey('chat-header-title'));
  expect(title, findsOneWidget, reason: 'header title is not on screen');
  final paragraph = tester.renderObject<RenderParagraph>(title);
  final text = paragraph.text.toPlainText();
  final whole = a11ySession().title;
  expect(text, whole, reason: 'header title is not the chat\'s title');
  expect(paragraph.maxLines, 1, reason: 'header title "$text" wraps');
  if (paragraph.didExceedMaxLines) {
    expect(
      paragraph.overflow,
      TextOverflow.ellipsis,
      reason: 'header title "$text" is cut without its ellipsis',
    );
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      expect(
        tester.getSemantics(title),
        isSemantics(label: whole, isHeader: true),
        reason: 'a screen reader does not hear the whole cut title',
      );
    } finally {
      semantics.dispose();
    }
  }
  final scale = math.min(textScale, FloatingChatHeader.maxTextScale);
  expect(
    paragraph.textScaler.scale(14) / 14,
    greaterThanOrEqualTo(scale - 0.01),
    reason:
        'header title "$text" renders with ${paragraph.textScaler}, '
        'not at ${scale}x text',
  );
  expect(
    tester
        .getSize(find.byKey(const ValueKey('chat-header-title-target')))
        .height,
    greaterThanOrEqualTo(48),
    reason: 'header title touch target',
  );
  for (final (key, width, height) in const [
    ('chat-menu-button', 48.0, 48.0),
    ('chat-views-button', 44.0, 48.0),
    ('chat-settings-button', 44.0, 48.0),
  ]) {
    final button = find.byKey(ValueKey(key));
    expect(button, findsOneWidget, reason: '$key is not on screen');
    expect(button.hitTestable(), findsOneWidget, reason: '$key is covered');
    final size = tester.getSize(button);
    expect(size.width, greaterThanOrEqualTo(width), reason: '$key width');
    expect(size.height, greaterThanOrEqualTo(height), reason: '$key height');
  }
}

/// Every text paragraph rendered at or below [root]. Icon glyphs are skipped
/// because Flutter never scales them with the text scaler.
List<RenderParagraph> _renderedTextOf(Element root) {
  final paragraphs = <RenderParagraph>[];
  void visit(Element element) {
    if (element.widget is Icon) return;
    final renderObject = element.renderObject;
    if (element is RenderObjectElement && renderObject is RenderParagraph) {
      paragraphs.add(renderObject);
    }
    element.visitChildren(visit);
  }

  visit(root);
  return paragraphs;
}

final class A11yApiClient extends ApiClient {
  A11yApiClient({this.sessions = const []})
    : super(
        baseUrl: 'https://hermes.example.test',
        apiKey: 'fixture-token',
        connectionId: a11yConnection.id,
        httpClient: MockClient((_) async => http.Response('{}', 404)),
        profileDashboard: testDashboardClient(
          baseUrl: 'https://hermes.example.test',
          httpClient: MockClient((_) async => http.Response('{}', 404)),
        ),
      );

  final List<Session> sessions;

  @override
  Future<bool> healthCheck() async => true;

  @override
  Future<bool> healthReachable() async => true;

  @override
  Future<List<Session>> getSessions({
    bool includeChildren = false,
    String? profile,
    int pageSize = 200,
    bool Function(List<Session> sessions)? enough,
    int? maxPages,
  }) async => List.of(sessions);

  @override
  void close() {}
}

Future<void> pumpA11yProfiles(
  WidgetTester tester, {
  ConnectionManager? manager,
  double textScale = 2,
}) async {
  final resolvedManager = manager ?? await createA11yManager();
  await tester.pumpWidget(
    a11yHost(
      ProfilesScreen(
        connection: a11yConnection,
        connManager: resolvedManager,
        clientOverride: DashboardClient(
          host: 'hermes.example.test',
          manualToken: 'fixture-token',
          httpClientOverride: MockClient((_) async => http.Response('{}', 404)),
        ),
        gatewayProfilesOverride: () async => const [
          AgentProfile(
            name: 'default',
            isDefault: true,
            description: 'Primary accessibility profile',
            skillCount: 2,
          ),
          AgentProfile(
            name: 'release',
            description: 'Release verification profile',
            skillCount: 4,
          ),
        ],
      ),
      textScale: textScale,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

final class A11yDesktopGateway
    implements HermesDesktopGateway, HermesDesktopSessionLifecycleGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => true;

  @override
  Future<void> connect() async {}

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => DesktopSessionBinding(
    runtimeSessionId: 'runtime-a11y',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async => DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-a11y',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-a11y',
    storedSessionId: 'a11y-session',
    created: true,
  );

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {}

  @override
  Future<void> steer(String runtimeSessionId, String text) async {}

  @override
  Future<void> interrupt(String runtimeSessionId) async {}

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

Future<void> pumpA11yChat(
  WidgetTester tester, {
  double textScale = 2,
  // The reader's own size (Ajustes → Aspecto), over the app density.
  double? textSizeFactor,
}) async {
  tester.platformDispatcher.localesTestValue = const [Locale('en')];
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  final manager = await createA11yManager();
  final prefs = manager.prefs;
  if (textSizeFactor != null) {
    await prefs.setDouble(FontSizeService.prefsKey, textSizeFactor);
  }
  final secureStorage = SecureStorage();
  final activeChats = ActiveChatService();
  addTearDown(activeChats.dispose);
  final gateway = A11yDesktopGateway();
  final chat = activeChats.attach(
    connection: a11yConnection,
    sessionId: a11ySession().id,
    sessionTitle: a11ySession().title,
    api: A11yApiClient(),
    desktopGateway: gateway,
    disableForegroundKeepAlive: true,
  );
  chat
    ..internalMessagesForTesting = a11yTranscript()
    ..messagesLoaded = true;

  await tester.pumpWidget(
    HermesApp(
      connManager: manager,
      appLock: AppLockService(prefs),
      approvalPolicy: ApprovalPolicyService(prefs),
      fontSize: FontSizeService(prefs),

      sshManager: SshManager(secureStorage, manager),
      sftpTransfers: SftpTransferService(
        SshManager(secureStorage, manager),
        NotificationService(prefs),
      ),
      sshSessions: SshSessionService(SshManager(secureStorage, manager)),
      notifications: NotificationService(prefs),
      activeChats: activeChats,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 1500));

  Navigator.of(tester.element(find.byType(Navigator).first)).push(
    MaterialPageRoute(
      builder: (_) =>
          ChatScreen(connection: a11yConnection, session: a11ySession()),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
