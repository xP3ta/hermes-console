import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capabilities_screen.dart';
import 'package:hermes_android/core/models/attachment_draft.dart';
import 'package:hermes_android/core/models/command_descriptor.dart';
import 'package:hermes_android/core/models/composer_reference.dart';
import 'package:hermes_android/core/models/desktop_context_breakdown.dart';
import 'package:hermes_android/core/models/desktop_model_catalog.dart';
import 'package:hermes_android/core/models/desktop_session_config.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/navigation/unsaved_work_guard.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/services/app_lock.dart';
import 'package:hermes_android/core/services/approval_policy.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/compression_restore_store.dart';
import 'package:hermes_android/core/services/font_size_service.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/sftp_transfer_service.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';
import 'package:hermes_android/core/services/ssh_session_service.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/voice/stt_engine.dart';
import 'package:hermes_android/core/utils/slash_commands.dart';
import 'package:hermes_android/core/widgets/chat/console_composer.dart'
    show ConsoleSendFace;
import 'package:hermes_android/core/widgets/hermes_notice.dart';
import 'package:hermes_android/core/widgets/hermes_premium_ui.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/memory_sealed_files.dart';
import 'support/test_api_client.dart';
import 'package:hermes_android/core/design/hicons.dart';

import 'support/remove_test_dir.dart';

class _SlashGateway
    implements
        HermesDesktopGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopCommandGateway,
        HermesDesktopContextUsageGateway,
        HermesDesktopSessionConfigGateway,
        HermesDesktopModelCatalogGateway {
  final StreamController<TuiGatewayEvent> _events =
      StreamController<TuiGatewayEvent>.broadcast();

  void emit(String type, [Map<String, dynamic>? payload]) {
    _events.add(
      TuiGatewayEvent(
        type: type,
        sessionId: 'runtime-slash-test',
        payload: payload ?? const {},
      ),
    );
  }

  final List<String> submissions = [];
  final List<String> slashCalls = [];
  Completer<SlashCompletionBatch>? slashCompletion;
  SlashCompletionBatch Function(String text)? slashResponder;
  // Per-query gates: answers can be released in any order (stale replies).
  final Map<String, Completer<SlashCompletionBatch>> slashGates = {};
  final List<Map<String, String>> dispatchCalls = [];
  // Like Hermes: command.dispatch refuses anything that is not a quick,
  // plugin, bundle or skill command.
  DesktopCommandRpcResult? dispatchResult;
  Completer<DesktopCommandRpcResult>? slashGate;
  int slashCompletionCalls = 0;
  Object? slashError;
  Object? dispatchError;
  Object? resumeExistingError;
  Object? modelError;
  Object? submitError;
  final List<DesktopModelSelection> modelSelections = [];
  DesktopCommandRpcResult slashResult = _acceptedResult;

  final DesktopModelCatalog modelCatalog = DesktopModelCatalog.fromJson(const {
    'model': 'old-model',
    'provider': 'provider-a',
    'providers': [
      {
        'slug': 'provider-a',
        'name': 'Provider A',
        'is_current': true,
        'authenticated': true,
        'models': ['old-model', 'bad-model'],
      },
    ],
  });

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
    runtimeSessionId: 'runtime-slash-test',
    storedSessionId: storedSessionId,
    created: false,
  );

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async {
    if (resumeExistingError case final error?) throw error;
    return DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-slash-test',
      storedSessionId: storedSessionId,
      created: false,
      messagesProvided: true,
      messageCount: 0,
    );
  }

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async => const DesktopSessionSnapshot(
    runtimeSessionId: 'runtime-slash-test',
    storedSessionId: 'session-slash-test',
    created: true,
  );

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    submissions.add(text);
    if (submitError case final error?) throw error;
  }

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

  Map<String, Object?> catalogJson = const {
    'pairs': [
      ['/goal', 'Run a goal'],
    ],
  };

  @override
  Future<DesktopCommandCatalog> commandsCatalog() async =>
      DesktopCommandCatalog.fromJson(catalogJson);

  /// Every text `complete.slash` was asked to complete.
  final List<String> slashTexts = [];

  @override
  Future<SlashCompletionBatch> completeSlash(String text) async {
    slashCompletionCalls++;
    slashTexts.add(text);
    if (slashGates[text] case final gate?) return gate.future;
    if (slashResponder case final respond?) return respond(text);
    return slashCompletion?.future ??
        SlashCompletionBatch.fromJson(const {'items': <Object>[]}, input: text);
  }

  @override
  Future<DesktopCommandRpcResult> slashExec(
    String runtimeSessionId,
    String command,
  ) async {
    slashCalls.add(command);
    if (slashError case final error?) throw error;
    return slashGate?.future ?? slashResult;
  }

  @override
  Future<DesktopCommandRpcResult> commandDispatch(
    String runtimeSessionId, {
    required String name,
    String arg = '',
  }) async {
    dispatchCalls.add({'name': name, 'arg': arg});
    if (dispatchError case final error?) throw error;
    if (dispatchResult case final result?) return result;
    throw TuiGatewayRpcError(
      'command.dispatch',
      'not a quick/plugin/bundle/skill command: $name',
      code: 4018,
    );
  }

  @override
  Future<DesktopModelCatalog> modelOptions(
    String runtimeSessionId, {
    bool refresh = false,
    bool connectedOnly = false,
  }) async => modelCatalog;

  @override
  Future<DesktopConfigSetResult> setSessionModel(
    String runtimeSessionId,
    DesktopModelSelection selection, {
    bool confirmExpensiveModel = false,
  }) async {
    modelSelections.add(selection);
    if (modelError case final error?) throw error;
    return DesktopConfigSetResult(
      key: DesktopSessionConfigKey.model,
      value: selection.sessionWireValue,
    );
  }

  @override
  Future<DesktopConfigSetResult> setSessionReasoning(
    String runtimeSessionId,
    DesktopReasoningEffort effort,
  ) async => DesktopConfigSetResult(
    key: DesktopSessionConfigKey.reasoning,
    value: effort.wire,
  );

  @override
  Future<DesktopConfigSetResult> setSessionFastMode(
    String runtimeSessionId,
    DesktopFastMode mode,
  ) async => DesktopConfigSetResult(
    key: DesktopSessionConfigKey.fast,
    value: mode.wire,
  );

  @override
  Future<DesktopContextBreakdown> contextBreakdown(
    String runtimeSessionId,
  ) async => const DesktopContextBreakdown();

  @override
  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

class _ReferenceGateway extends _SlashGateway
    implements HermesDesktopComposerCompletionGateway {
  final List<Map<String, String>> pathCalls = [];
  final Map<String, Completer<PathCompletionBatch>> pathGates = {};
  // Per-runtime trees: each runtime answers with its own cwd.
  PathCompletionBatch Function(String word, String runtime)? pathResponder;
  // Scope each complete.slash carried: runtime or new-chat profile.
  final List<Map<String, String?>> slashScopes = [];

  @override
  Future<SlashCompletionBatch> completeSlashInSession(
    String text, {
    String? runtimeSessionId,
    String? profile,
  }) {
    slashScopes.add({
      'text': text,
      'session_id': runtimeSessionId,
      'profile': profile,
    });
    return completeSlash(text);
  }

  @override
  Future<PathCompletionBatch> completePath(
    String word, {
    required String runtimeSessionId,
  }) async {
    pathCalls.add({'word': word, 'session_id': runtimeSessionId});
    if (pathGates[word] case final gate?) return gate.future;
    if (pathResponder case final respond?) {
      return respond(word, runtimeSessionId);
    }
    if (word == '@') {
      return PathCompletionBatch.fromJson({
        'items': [
          {'text': '@diff', 'meta': 'git diff'},
          {'text': '@file:', 'meta': 'attach file'},
          {'text': '@folder:', 'meta': 'attach folder'},
          {'text': '@url:', 'meta': 'fetch url'},
          {'text': '@alice', 'meta': 'agent profile'},
        ],
      });
    }
    return PathCompletionBatch.fromJson({
      'items': [
        {'text': '@folder:lib/core/', 'display': 'core/', 'meta': 'dir'},
        {'text': '@file:lib/main.dart', 'display': 'main.dart', 'meta': 'lib'},
      ],
    });
  }
}

class _GatedCompressionStorage implements CompressionRestoreStorage {
  String? value;
  Completer<void>? readEntered;
  Completer<void>? releaseRead;

  void gateNextRead() {
    readEntered = Completer<void>();
    releaseRead = Completer<void>();
  }

  @override
  Future<String?> read() async {
    final entered = readEntered;
    final release = releaseRead;
    if (entered != null && release != null) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
      if (identical(releaseRead, release)) {
        readEntered = null;
        releaseRead = null;
      }
    }
    return value;
  }

  @override
  Future<void> write(String next) async {
    value = next;
  }
}

class _OpenSttEngine implements SttEngine {
  final StreamController<SttResult> _results =
      StreamController<SttResult>.broadcast();
  int stopCalls = 0;

  @override
  Future<bool> available() async => true;

  @override
  bool get supportsPartials => true;

  @override
  Stream<SttResult> listen({
    String localeId = 'es_ES',
    void Function()? onSpeechEnd,
    void Function()? onCaptureReady,
    bool continuous = false,
  }) {
    onCaptureReady?.call();
    return _results.stream;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    if (!_results.isClosed) await _results.close();
  }
}

SavedConnection _connection() => SavedConnection(
  id: 'slash-widget',
  label: 'Slash QA',
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'test-only',
);

const _session = Session(
  id: 'session-slash-test',
  title: 'Slash test',
  model: 'hermes-agent',
  source: 'mobile',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 0,
);

const _acceptedResult = DesktopCommandRpcResult(
  kind: DesktopCommandDispatchKind.none,
  accepted: DesktopCommandAcceptance.accepted,
);
const _rejectedResult = DesktopCommandRpcResult(
  kind: DesktopCommandDispatchKind.none,
  accepted: DesktopCommandAcceptance.rejected,
);
const _directedResult = DesktopCommandRpcResult(
  kind: DesktopCommandDispatchKind.send,
  accepted: DesktopCommandAcceptance.accepted,
  message: 'directed turn',
);
const _syntheticRpcError = TuiGatewayRpcError(
  'slash.exec',
  'synthetic failure',
  code: 5005,
);

ApiClient _safeApi() => testApiClient(
  baseUrl: 'http://127.0.0.1:8642',
  httpClient: MockClient((_) async => http.Response('not found', 404)),
);

/// The user is typing, so the IME is up; a sheet opened from the composer
/// then hands focus back to it on close.
void _showKeyboard(WidgetTester tester) {
  tester.view.viewInsets = const FakeViewPadding(bottom: 600);
  addTearDown(tester.view.resetViewInsets);
}

Future<ActiveChat> _pumpSlashChat(
  WidgetTester tester,
  _SlashGateway gateway, {
  _OpenSttEngine? stt,
  bool readOnly = false,
  bool bindInitialStoredSession = true,
  CompressionRestoreStore? compressionRestoreStore,
  String? sessionProfile,
  bool? attachDesktopRuntimeOnLoad,
}) async {
  final session = sessionProfile == null
      ? _session
      : _session.copyWith(profile: sessionProfile);
  tester.platformDispatcher.localesTestValue = [const Locale('es')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  final prefs = await SharedPreferences.getInstance();
  final manager = await ConnectionManager.create(prefs);
  final secure = SecureStorage();
  final activeChats = ActiveChatService(
    compressionRestoreStore: compressionRestoreStore,
  );
  final connection = _connection().copyWith(readOnly: readOnly);
  final chat = activeChats.attach(
    connection: connection,
    sessionId: _session.id,
    sessionTitle: _session.title,
    sessionProfile: sessionProfile,
    initialStoredSessionId: bindInitialStoredSession ? _session.id : null,
    api: _safeApi(),
    desktopGateway: gateway,
    attachDesktopRuntimeOnLoad: attachDesktopRuntimeOnLoad,
    disableForegroundKeepAlive: true,
  );
  chat
    ..messagesLoaded = false
    ..state = ChatPipelineState.idle;

  await tester.pumpWidget(
    HermesApp(
      connManager: manager,
      appLock: AppLockService(prefs),
      approvalPolicy: ApprovalPolicyService(prefs),
      fontSize: FontSizeService(prefs),

      sshManager: SshManager(secure, manager),
      sftpTransfers: SftpTransferService(
        SshManager(secure, manager),
        NotificationService(prefs),
      ),
      sshSessions: SshSessionService(SshManager(secure, manager)),
      notifications: NotificationService(prefs),
      activeChats: activeChats,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 500));

  if (stt != null) {
    tester
        .state<HermesAppState>(find.byType(HermesApp))
        .voice
        .debugSttFactory = () =>
        stt;
  }

  final navigatorContext = tester.element(find.byType(Navigator).first);
  Navigator.of(navigatorContext).push(
    MaterialPageRoute<void>(
      builder: (_) => ChatScreen(connection: connection, session: session),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  return chat;
}

ConsoleSendFace _sendAction(WidgetTester tester) =>
    tester.widget<ConsoleSendFace>(
      find.descendant(
        of: find.byKey(const ValueKey('send')),
        matching: find.byType(ConsoleSendFace),
      ),
    );

/// The flat send's press as the old gel exposed it: null while disabled.
extension on ConsoleSendFace {
  VoidCallback? get press => enabled ? onPressed : null;
}

Future<void> _submitSlash(WidgetTester tester) async {
  _sendAction(tester).press!();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Strings s;
  final secureStore = <String, String>{};
  // Drafts and the outbox are sealed files; their values by key.
  final sealed = SealedValues(secureStore);
  var foregroundServiceRunning = false;

  setUpAll(() async {
    s = await Strings.delegate.load(const Locale('es'));
  });

  setUp(() {
    secureStore.clear();
    foregroundServiceRunning = false;
    SharedPreferences.setMockInitialValues({'onboarding_done': true});
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args =
                (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
            switch (call.method) {
              case 'write':
                secureStore[args['key'] as String] = args['value'] as String;
              case 'read':
                return secureStore[args['key'] as String];
              case 'delete':
                secureStore.remove(args['key'] as String);
              case 'readAll':
                return Map<String, String>.from(secureStore);
              case 'containsKey':
                return secureStore.containsKey(args['key'] as String);
            }
            return null;
          },
        );
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (_) async => null,
        );
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_foreground_task/methods'),
          (call) async {
            switch (call.method) {
              case 'isRunningService':
                return foregroundServiceRunning;
              case 'startService':
              case 'restartService':
                foregroundServiceRunning = true;
              case 'stopService':
                foregroundServiceRunning = false;
              case 'attachedActivity':
                return true;
            }
            return null;
          },
        );
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_foreground_task/background'),
          (_) async => null,
        );
  });

  tearDown(() {
    for (final channel in const [
      'plugins.it_nomads.com/flutter_secure_storage',
      'dexterous.com/flutter/local_notifications',
      'flutter_foreground_task/methods',
      'flutter_foreground_task/background',
    ]) {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });

  group('isSlashCommandText (Desktop SLASH_COMMAND_RE)', () {
    test('a pasted path is a message, never a command', () {
      expect(isSlashCommandText('/home/x/y.png'), isFalse);
      expect(isSlashCommandText('/home/x/y.png\n/home/x/z.png'), isFalse);
      expect(isSlashCommandText('/a/b c'), isFalse);
      expect(isSlashCommandText('/usr/local'), isFalse);
      // Console: a name ending in a file extension is a file, not a command.
      expect(isSlashCommandText('/L3-visor.png'), isFalse);
      expect(isSlashCommandText('/notes.md más texto'), isFalse);
      expect(isSlashCommandText('hola /new'), isFalse);
    });

    test('commands stay commands, arguments and lines included', () {
      expect(isSlashCommandText('/compress'), isTrue);
      expect(isSlashCommandText('/model gpt'), isTrue);
      expect(isSlashCommandText('  /new'), isTrue);
      expect(isSlashCommandText('/goal primera\nsegunda línea'), isTrue);
      // A bare name is a command (Desktop): unknown ones are refused later.
      expect(isSlashCommandText('/tmp'), isTrue);
      expect(isSlashCommandText('/unknown'), isTrue);
      expect(isSlashCommandText('/zzz'), isTrue);
      expect(isSlashCommandText('/'), isTrue);
    });

    test('the busy queue and the palette follow the same rule', () {
      expect(
        shouldRouteSlashBeforeBusyAttachmentQueue('/home/x/y.png'),
        isFalse,
      );
      expect(shouldRouteSlashBeforeBusyAttachmentQueue('/compress'), isTrue);
      expect(slashPaletteApplies('/home/ana'), isFalse);
      expect(slashPaletteApplies('/mo'), isTrue);
      expect(slashPaletteApplies('/'), isTrue);
      expect(slashPaletteApplies('/model gpt'), isFalse);
      expect(slashSuggestionsFor('/home/ana/artifacts', s), isEmpty);
      expect(slashSuggestionsFor('/h', s), isNotEmpty);
    });
  });

  group('slashSuggestionsFor', () {
    test('vacío si no empieza por /', () {
      expect(slashSuggestionsFor('hola', s), isEmpty);
    });

    test('/steer is offered and parsed with its prompt; /s is its alias '
        '(hermes_cli/commands.py)', () {
      expect(slashSuggestionsFor('/ste', s).map((c) => c.name), ['steer']);
      final parsed = parseSlashCommand('/steer mira  esto\notra línea')!;
      expect(parsed.command.action, SlashAction.steer);
      expect(parsed.arg, 'mira  esto\notra línea');
      expect(parseSlashCommand('/steer')!.arg, isEmpty);
      expect(parseSlashCommand('/s por aquí')!.command.action,
          SlashAction.steer);
    });

    test('todos los comandos con solo /', () {
      expect(slashSuggestionsFor('/', s).length, slashCommands(s).length);
    });

    test('filtra por prefijo', () {
      final r = slashSuggestionsFor('/mo', s);
      expect(r.map((c) => c.name), containsAll(['model', 'models']));
      expect(r.every((c) => c.name.startsWith('mo')), isTrue);
    });

    test('ofrece la compresión manual con tema opcional', () {
      final r = slashSuggestionsFor('/comp', s);
      expect(r.map((c) => c.name), ['compress']);
      expect(r.single.takesArg, isTrue);
      expect(r.map((c) => c.name), isNot(contains('compact')));
    });

    test('sin sugerencias cuando ya hay espacio (escribiendo args)', () {
      expect(slashSuggestionsFor('/model gpt', s), isEmpty);
    });
  });

  group('slash argument stage (Desktop argument_mode)', () {
    final catalog = DesktopCommandCatalog.fromJson(const {
      'commands': {
        '/personality': {'argument_mode': 'options', 'desktop': null},
        '/goal': {'argument_mode': 'mixed', 'desktop': null},
        '/title': {'argument_mode': 'text', 'desktop': null},
        '/usage': {'argument_mode': null, 'desktop': null},
      },
      'canon': {'/persona': '/personality'},
    });

    test('reads argument_mode, aliases included', () {
      expect(catalog.argumentModeOf('personality'), 'options');
      expect(catalog.argumentModeOf('persona'), 'options');
      expect(catalog.argumentModeOf('goal'), 'mixed');
      expect(catalog.argumentModeOf('title'), 'text');
      expect(catalog.argumentModeOf('usage'), isNull);
    });

    test('only options and mixed keep the palette past the name', () {
      expect(slashArgumentPaletteApplies('/personality al', catalog), isTrue);
      expect(slashArgumentPaletteApplies('/goal ', catalog), isTrue);
      expect(slashArgumentPaletteApplies('/title Roma', catalog), isFalse);
      expect(slashArgumentPaletteApplies('/usage x', catalog), isFalse);
      expect(slashArgumentPaletteApplies('/personality', catalog), isFalse);
      expect(
        slashArgumentPaletteApplies('/personality a\nb', catalog),
        isFalse,
      );
      expect(slashArgumentPaletteApplies('/personality al', null), isFalse);
      // Console runs its own commands: the server never completes them.
      final model = DesktopCommandCatalog.fromJson(const {
        'commands': {
          '/model': {'argument_mode': 'options'},
        },
      });
      expect(slashArgumentPaletteApplies('/model gpt', model), isFalse);
    });

    test('an argument answer inserts the typed command and the argument', () {
      const input = '/personality alic';
      final rows = slashArgumentSuggestions(
        input: input,
        completion: SlashCompletionBatch.fromJson(const {
          'replace_from': 13,
          'items': [
            {'text': 'alice', 'display': 'alice', 'meta': 'Alice persona'},
            {'text': 'alice', 'display': 'alice', 'meta': 'Alice persona'},
          ],
        }, input: input),
      );
      expect(rows.map((row) => row.insertText), ['/personality alice']);
      expect(rows.single.optionLabel, 'alice');
      expect(rows.single.description, 'Alice persona');
      expect(rows.single.takesArg, isFalse);
      // A command-stage answer (replace_from 1) is not an argument.
      final commands = slashArgumentSuggestions(
        input: input,
        completion: SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/personality'},
          ],
        }, input: input),
      );
      expect(commands, isEmpty);
    });
  });

  group('parseSlashCommand', () {
    test('comando conocido sin argumento', () {
      final p = parseSlashCommand('/new');
      expect(p, isNotNull);
      expect(p!.command.action, SlashAction.newChat);
      expect(p.arg, '');
    });

    test('comando conocido con argumento', () {
      final p = parseSlashCommand('/model gpt-5.5');
      expect(p!.command.name, 'model');
      expect(p.arg, 'gpt-5.5');
    });

    test('comando desconocido queda sin acción local', () {
      expect(parseSlashCommand('/goal terminar el release'), isNull);
      final invocation = parseSlashInvocation('/goal terminar el release');
      expect(invocation?.name, 'goal');
      expect(invocation?.arg, 'terminar el release');
    });

    test('texto normal devuelve null', () {
      expect(parseSlashCommand('hola que tal'), isNull);
    });

    test('case-insensitive en el nombre', () {
      expect(parseSlashCommand('/HELP')!.command.action, SlashAction.help);
    });

    test('/compress ejecuta adapter y /compact termina unavailable local', () {
      final compress = parseSlashCommand('/compress decisiones de release');
      final compact = parseSlashCommand('/compact decisiones de release');

      expect(compress?.command.action, SlashAction.compress);
      expect(compact?.command.action, SlashAction.unavailable);
      expect(compress?.arg, 'decisiones de release');
      expect(compact?.arg, 'decisiones de release');
      expect(isUnavailableSlashName('/compact'), isTrue);
    });

    test(
      '/ compress is invalid while /compress is routed before busy files',
      () {
        expect(parseSlashCommand('/ compress'), isNull);
        expect(
          shouldRouteSlashBeforeBusyAttachmentQueue(
            '/compress keep this draft',
          ),
          isTrue,
        );
        expect(
          shouldRouteSlashBeforeBusyAttachmentQueue(
            '/ compress keep this draft',
          ),
          isTrue,
        );
      },
    );
  });

  group('Chat @ references', () {
    testWidgets('@ lists Desktop starters and inserts the Desktop wire form', (
      tester,
    ) async {
      final gateway = _ReferenceGateway();
      final chat = await _pumpSlashChat(tester, gateway);
      expect(chat.desktopRuntimeSessionId, isNotNull);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(composer, 'mira @');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.pathCalls.single, {
        'word': '@',
        'session_id': chat.desktopRuntimeSessionId!,
      });
      expect(
        find.byKey(const ValueKey('chat-reference-palette')),
        findsOneWidget,
      );
      // Profiles belong to the mention palette; @diff is not offered.
      expect(find.byKey(const ValueKey('chat-reference-@diff:')), findsNothing);
      expect(find.text('@alice'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('chat-reference-@file:')));
      await tester.pump();
      final field = tester.widget<TextField>(composer);
      expect(field.controller!.text, 'mira @file:');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.pathCalls.last['word'], '@file:');

      await tester.tap(
        find.byKey(const ValueKey('chat-reference-@file:lib/main.dart')),
      );
      await tester.pump();
      expect(field.controller!.text, 'mira @file:`lib/main.dart` ');
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('chat-reference-palette')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a folder opens in place and a fast burst sends one lookup', (
      tester,
    ) async {
      final gateway = _ReferenceGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      const typed = '@lib/mainx';
      for (var index = 1; index <= typed.length; index++) {
        await tester.enterText(composer, typed.substring(0, index));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.pathCalls, hasLength(1));
      expect(gateway.pathCalls.single['word'], typed);

      await tester.tap(
        find.byKey(const ValueKey('chat-reference-open-@folder:lib/core/')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<TextField>(composer).controller!.text, '@lib/core/');
      expect(gateway.pathCalls.last['word'], '@lib/core/');

      // Closing the palette (blur) cancels the pending lookup.
      final calls = gateway.pathCalls.length;
      await tester.enterText(composer, '@lib/core/x');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 400));
      expect(gateway.pathCalls, hasLength(calls));
      expect(
        find.byKey(const ValueKey('chat-reference-palette')),
        findsNothing,
      );
    });

    testWidgets('a late @ answer never overwrites a newer query', (
      tester,
    ) async {
      final gateway = _ReferenceGateway();
      final older = gateway.pathGates['@lib/a'] =
          Completer<PathCompletionBatch>();
      final newer = gateway.pathGates['@lib/ab'] =
          Completer<PathCompletionBatch>();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(composer, '@lib/a');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(composer, '@lib/ab');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.pathCalls.map((call) => call['word']), [
        '@lib/a',
        '@lib/ab',
      ]);

      newer.complete(
        PathCompletionBatch.fromJson(const {
          'items': [
            {'text': '@file:lib/ab.dart', 'display': 'ab.dart'},
          ],
        }),
      );
      await tester.pump();
      older.complete(
        PathCompletionBatch.fromJson(const {
          'items': [
            {'text': '@file:lib/a_stale.dart', 'display': 'a_stale.dart'},
          ],
        }),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('chat-reference-@file:lib/ab.dart')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-reference-@file:lib/a_stale.dart')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    PathCompletionBatch treeOf(String word, String runtime) =>
        PathCompletionBatch.fromJson({
          'items': [
            {
              'text': '@file:lib/$runtime.dart',
              'display': '$runtime.dart',
              'meta': 'lib',
            },
          ],
        });

    testWidgets('a rotation before the debounce never caches B under A', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()..pathResponder = treeOf;
      final chat = await _pumpSlashChat(tester, gateway);
      final runtimeA = chat.desktopRuntimeSessionId!;
      final runtimeB = '$runtimeA-b';
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(composer, '@lib/');
      await tester.pump(const Duration(milliseconds: 50));
      chat.adoptDesktopRuntimeForTesting(runtimeB);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(ValueKey('chat-reference-@file:lib/$runtimeA.dart')),
        findsNothing,
      );
      // The retired key asks nobody; B is asked once, under its own key.
      expect(gateway.pathCalls, [
        {'word': '@lib/', 'session_id': runtimeB},
      ]);

      // Back on A, the same query asks A again instead of serving B's tree.
      chat.adoptDesktopRuntimeForTesting(runtimeA);
      await tester.enterText(composer, '@lib/x');
      await tester.pump();
      await tester.enterText(composer, '@lib/');
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(ValueKey('chat-reference-@file:lib/$runtimeB.dart')),
        findsNothing,
      );
      expect(gateway.pathCalls.last, {'word': '@lib/', 'session_id': runtimeA});
      expect(
        find.byKey(ValueKey('chat-reference-@file:lib/$runtimeA.dart')),
        findsOneWidget,
      );
    });

    testWidgets('an in-flight @ answer from a retired runtime is dropped', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()..pathResponder = treeOf;
      final late = gateway.pathGates['@lib/'] =
          Completer<PathCompletionBatch>();
      final chat = await _pumpSlashChat(tester, gateway);
      final runtimeA = chat.desktopRuntimeSessionId!;
      final runtimeB = '$runtimeA-b';
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '@lib/');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.pathCalls.single['session_id'], runtimeA);

      gateway.pathGates.remove('@lib/');
      chat.adoptDesktopRuntimeForTesting(runtimeB);
      late.complete(treeOf('@lib/', runtimeA));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(ValueKey('chat-reference-@file:lib/$runtimeA.dart')),
        findsNothing,
      );
      expect(gateway.pathCalls.last, {'word': '@lib/', 'session_id': runtimeB});
      expect(
        find.byKey(ValueKey('chat-reference-@file:lib/$runtimeB.dart')),
        findsOneWidget,
      );
    });

    testWidgets('complete.path answered after a rotation is not returned', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()..pathResponder = treeOf;
      final late = gateway.pathGates['@lib/'] =
          Completer<PathCompletionBatch>();
      final chat = await _pumpSlashChat(tester, gateway);
      final runtimeA = chat.desktopRuntimeSessionId!;

      final answer = chat.completeDesktopPath(
        '@lib/',
        runtimeSessionId: runtimeA,
      );
      chat.adoptDesktopRuntimeForTesting('$runtimeA-b');
      late.complete(treeOf('@lib/', runtimeA));
      expect(await answer, isNull);
      // Nor is a runtime that is no longer this chat's ever asked.
      expect(
        await chat.completeDesktopPath('@lib/', runtimeSessionId: runtimeA),
        isNull,
      );
      expect(gateway.pathCalls, hasLength(1));
    });

    testWidgets('a cached @ listing expires like Desktop (15 s)', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()..pathResponder = treeOf;
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      Future<void> retype() async {
        await tester.enterText(composer, '@lib/x');
        await tester.pump();
        await tester.enterText(composer, '@lib/');
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tester.enterText(composer, '@lib/');
      await tester.pump(const Duration(milliseconds: 300));
      final first = gateway.pathCalls.where((c) => c['word'] == '@lib/');
      expect(first, hasLength(1));
      await retype();
      expect(
        gateway.pathCalls.where((c) => c['word'] == '@lib/'),
        hasLength(1),
      );

      // The tree may have changed since: past the TTL it is listed again.
      await tester.pump(const Duration(seconds: 16));
      await retype();
      expect(
        gateway.pathCalls.where((c) => c['word'] == '@lib/'),
        hasLength(2),
      );
    });

    testWidgets('a gateway without complete.path shows no @ palette', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '@lib/');
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey('chat-reference-palette')),
        findsNothing,
      );
    });
  });

  group('Chat slash palette', () {
    testWidgets(
      '/compress floats above the composer and selection preserves draft focus',
      (tester) async {
        final gateway = _SlashGateway();
        await _pumpSlashChat(tester, gateway);
        final composer = find.byType(TextField).last;
        final host = find.byKey(const ValueKey('chat-composer-host'));

        await tester.tap(composer);
        // Focus stacks the controls under the text: build that frame, then
        // let the animation finish before measuring.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.widget<TextField>(composer).focusNode?.hasFocus, isTrue);
        final heightBeforePalette = tester.getSize(host).height;
        await tester.enterText(composer, '/comp');
        await tester.pump(const Duration(milliseconds: 250));

        final palette = find.byKey(const ValueKey('chat-slash-palette'));
        final command = find.byKey(
          const ValueKey('chat-slash-command-compress'),
        );
        expect(palette, findsOneWidget);
        expect(command, findsOneWidget);
        expect(tester.getSize(host).height, closeTo(heightBeforePalette, 1));
        expect(tester.widget<TextField>(composer).focusNode?.hasFocus, isTrue);
        expect(
          find.ancestor(
            of: palette,
            matching: find.byType(HermesComposerSurface),
          ),
          findsNothing,
        );
        expect(
          tester.getBottomLeft(palette).dy,
          lessThan(tester.getTopLeft(composer).dy),
        );
        final margin = tester.widget<Container>(palette).margin;
        expect(margin, isA<EdgeInsets>());
        expect((margin! as EdgeInsets).bottom, greaterThanOrEqualTo(8));

        await tester.tap(command);
        await tester.pump();

        final field = tester.widget<TextField>(composer);
        expect(field.controller?.text, '/compress ');
        expect(field.focusNode?.hasFocus, isTrue);
        expect(palette, findsNothing);
        expect(gateway.submissions, isEmpty);
        expect(gateway.slashCalls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('server skills appear grouped with their descriptions', (
      tester,
    ) async {
      final gateway = _SlashGateway()
        ..slashResponder = (text) => SlashCompletionBatch.fromJson({
          'replace_from': 1,
          'items': [
            {'text': '/goal', 'meta': 'Run a goal', 'kind': 'command'},
            {'text': '/review-pr', 'meta': 'Review a PR', 'kind': 'skill'},
          ],
        }, input: text);
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;

      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/');
      await tester.pump(const Duration(milliseconds: 250));

      expect(gateway.slashCompletionCalls, 1);
      final skill = find.byKey(const ValueKey('chat-slash-command-review-pr'));
      await tester.scrollUntilVisible(
        skill,
        80,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('chat-slash-palette')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(skill, findsOneWidget);
      expect(find.text('Review a PR'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-slash-skills-header')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-slash-command-goal')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('an options command completes its argument and a text one '
        'asks for nothing (Desktop argument_mode)', (tester) async {
      final gateway = _SlashGateway()
        ..catalogJson = const {
          'pairs': [
            ['/personality', 'Set a predefined personality'],
            ['/title', 'Set a title for the current session'],
          ],
          'commands': {
            '/personality': {'argument_mode': 'options', 'desktop': null},
            '/title': {'argument_mode': 'text', 'desktop': null},
          },
        }
        ..slashResponder = (text) => SlashCompletionBatch.fromJson(
          text.startsWith('/personality ')
              // tui_gateway/command_discovery.py slash_completions: an
              // argument stage answers the argument alone.
              ? const {
                  'replace_from': 13,
                  'items': [
                    {
                      'text': 'alice',
                      'display': 'alice',
                      'meta': 'Alice persona',
                    },
                    {'text': 'alfred', 'display': 'alfred', 'meta': 'Butler'},
                  ],
                }
              : const {'replace_from': 1, 'items': <Object>[]},
          input: text,
        );
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/');
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(composer, '/personality al');
      await tester.pump(const Duration(milliseconds: 250));

      expect(gateway.slashTexts, contains('/personality al'));
      final alice = find.byKey(
        const ValueKey('chat-slash-option-/personality alice'),
      );
      expect(alice, findsOneWidget);
      expect(find.text('Alice persona'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-slash-option-/personality alfred')),
        findsOneWidget,
      );

      await tester.tap(alice);
      await tester.pump();
      final field = tester.widget<TextField>(composer);
      expect(field.controller?.text, '/personality alice ');
      expect(field.focusNode?.hasFocus, isTrue);
      expect(gateway.slashCalls, isEmpty);
      expect(gateway.submissions, isEmpty);
      await tester.pump(const Duration(milliseconds: 400));

      // Free text: nothing is asked for and nothing is offered.
      final asked = gateway.slashTexts.length;
      await tester.enterText(composer, '/title Viaje a Roma');
      await tester.pump(const Duration(milliseconds: 400));
      expect(gateway.slashTexts, hasLength(asked));
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a fast keystroke burst sends one completion; blur cancels', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      final before = gateway.slashCompletionCalls;

      const typed = '/abcdefghi';
      for (var index = 1; index <= typed.length; index++) {
        await tester.enterText(composer, typed.substring(0, index));
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(gateway.slashCompletionCalls - before, 1);

      final afterBurst = gateway.slashCompletionCalls;
      await tester.enterText(composer, '/zz');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 400));
      expect(gateway.slashCompletionCalls, afterBurst);
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
    });

    testWidgets('a new chat scopes / to its profile, not the default one', (
      tester,
    ) async {
      final gateway = _ReferenceGateway();
      final chat = await _pumpSlashChat(
        tester,
        gateway,
        bindInitialStoredSession: false,
        attachDesktopRuntimeOnLoad: false,
        sessionProfile: 'work',
      );
      expect(chat.desktopRuntimeSessionId, isNull);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));

      expect(gateway.slashScopes, [
        {'text': '/rev', 'session_id': null, 'profile': 'work'},
      ]);
    });

    testWidgets('a cached slash answer never crosses a runtime rotation', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()
        ..slashResponder = (text) => SlashCompletionBatch.fromJson({
          'replace_from': 1,
          'items': [
            {'text': '/review-a', 'meta': 'Runtime A only', 'kind': 'skill'},
          ],
        }, input: text);
      final chat = await _pumpSlashChat(tester, gateway);
      final runtimeA = chat.desktopRuntimeSessionId!;
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('chat-slash-command-review-a')),
        findsOneWidget,
      );

      // The runtime rotates while the same query is typed again: B is asked
      // and A's memoised answer is never repainted.
      final runtimeB = '$runtimeA-rotated';
      gateway.slashResponder = (text) => SlashCompletionBatch.fromJson({
        'replace_from': 1,
        'items': [
          {'text': '/review-b', 'meta': 'Runtime B', 'kind': 'skill'},
        ],
      }, input: text);
      chat.adoptDesktopRuntimeForTesting(runtimeB);
      await tester.enterText(composer, '/re');
      await tester.pump();
      await tester.enterText(composer, '/rev');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('chat-slash-command-review-a')),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.slashScopes.last, {
        'text': '/rev',
        'session_id': runtimeB,
        'profile': null,
      });
      expect(
        find.byKey(const ValueKey('chat-slash-command-review-b')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-slash-command-review-a')),
        findsNothing,
      );
    });

    testWidgets('an in-flight slash answer from a retired runtime is dropped', (
      tester,
    ) async {
      final gateway = _ReferenceGateway();
      final late = gateway.slashGates['/rev'] =
          Completer<SlashCompletionBatch>();
      final chat = await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.slashScopes, hasLength(1));

      chat.adoptDesktopRuntimeForTesting(
        '${chat.desktopRuntimeSessionId}-rotated',
      );
      late.complete(
        SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/stale-a', 'meta': 'Runtime A', 'kind': 'skill'},
          ],
        }, input: '/rev'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byKey(const ValueKey('chat-slash-command-stale-a')),
        findsNothing,
      );
    });

    testWidgets('a late slash answer never overwrites a newer query', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      final older = gateway.slashGates['/re'] =
          Completer<SlashCompletionBatch>();
      final newer = gateway.slashGates['/rev'] =
          Completer<SlashCompletionBatch>();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(composer, '/re');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.slashCompletionCalls, 2);

      newer.complete(
        SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/review-pr', 'meta': 'Review a PR', 'kind': 'skill'},
          ],
        }, input: '/rev'),
      );
      await tester.pump();
      older.complete(
        SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/reset-stale', 'meta': 'stale', 'kind': 'command'},
          ],
        }, input: '/re'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('chat-slash-command-review-pr')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-slash-command-reset-stale')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a skill falls back to command.dispatch and sends its body', (
      tester,
    ) async {
      final gateway = _SlashGateway()
        ..slashResponder = ((text) => SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/review-pr', 'meta': 'Review a PR', 'kind': 'skill'},
          ],
        }, input: text))
        ..slashError = const TuiGatewayRpcError(
          'slash.exec',
          'skill command: use command.dispatch for /review-pr',
          code: 4018,
        )
        ..dispatchResult = DesktopCommandRpcResult.fromJson(const {
          'type': 'skill',
          'name': 'review-pr',
          'message': 'Skill body for PR 12',
        });
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(composer, '/review-pr 12');
      await tester.pump(const Duration(milliseconds: 300));
      await _submitSlash(tester);

      // Desktop slash.ts: slash.exec first, command.dispatch {name, arg}
      // on its error, then the skill body goes out as the next turn.
      expect(gateway.slashCalls, ['review-pr 12']);
      expect(gateway.dispatchCalls, [
        {'name': 'review-pr', 'arg': '12'},
      ]);
      expect(gateway.submissions, ['Skill body for PR 12']);
      expect(tester.widget<TextField>(composer).controller?.text, isEmpty);
      gateway.emit('message.complete', {'text': 'ok'});
      await tester.pump(const Duration(milliseconds: 350));
    });

    testWidgets('a skill refused for a missing dispatcher keeps its error', (
      tester,
    ) async {
      final gateway = _SlashGateway()
        ..slashError = const TuiGatewayRpcError(
          'slash.exec',
          'skill command: use command.dispatch for /goal',
          code: 4018,
        );
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.enterText(composer, '/goal algo');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);

      expect(gateway.dispatchCalls, [
        {'name': 'goal', 'arg': 'algo'},
      ]);
      expect(gateway.submissions, isEmpty);
      expect(tester.widget<TextField>(composer).controller?.text, '/goal algo');
    });

    // slash.exec may have run the command before this error: a worker
    // failure, a lost reply or a failed bundle. Retrying through
    // command.dispatch could run it twice, so only the gateway's own
    // "use command.dispatch" refusal reroutes.
    for (final error in const [
      TuiGatewayRpcError('slash.exec', 'worker timeout', code: 5030),
      // A worker exception's text is not the gateway's refusal.
      TuiGatewayRpcError(
        'slash.exec',
        'worker died: use command.dispatch for /goal',
        code: 5031,
      ),
      TuiGatewayRpcError(
        'slash.exec',
        'bundle dispatch failed: boom',
        code: 4018,
      ),
      TuiGatewayRpcError(
        'slash.exec',
        'Hermes did not answer in time',
        failureKind: TuiGatewayRpcFailureKind.timeout,
      ),
      TuiGatewayRpcError(
        'slash.exec',
        'Connection lost',
        failureKind: TuiGatewayRpcFailureKind.connectionLost,
      ),
    ]) {
      testWidgets('an ambiguous slash.exec failure is not retried: '
          '${error.code ?? error.failureKind?.name}', (tester) async {
        final gateway = _SlashGateway()..slashError = error;
        await _pumpSlashChat(tester, gateway);
        final composer = find.byType(TextField).last;
        await tester.tap(composer);
        await tester.enterText(composer, '/goal algo');
        await tester.pump(const Duration(milliseconds: 250));
        await _submitSlash(tester);

        expect(gateway.slashCalls, ['goal algo']);
        expect(gateway.dispatchCalls, isEmpty);
        expect(gateway.submissions, isEmpty);
        expect(
          tester.widget<TextField>(composer).controller?.text,
          '/goal algo',
        );
      });
    }

    testWidgets('a skill named by one runtime is not run on the next', (
      tester,
    ) async {
      final gateway = _ReferenceGateway()
        ..slashResponder = ((text) => SlashCompletionBatch.fromJson(const {
          'replace_from': 1,
          'items': [
            {'text': '/review-a', 'meta': 'Runtime A', 'kind': 'skill'},
          ],
        }, input: text));
      final chat = await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/rev');
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('chat-slash-command-review-a')),
        findsOneWidget,
      );

      gateway.slashResponder = (text) => SlashCompletionBatch.fromJson(const {
        'items': <Object>[],
      }, input: text);
      chat.adoptDesktopRuntimeForTesting('${chat.desktopRuntimeSessionId}-b');
      await tester.enterText(composer, '/review-a 12');
      await tester.pump(const Duration(milliseconds: 300));
      await _submitSlash(tester);

      // Runtime B never named it: it is not a command there.
      expect(find.text(s.chaCommandUnknown('review-a')), findsOneWidget);
      expect(gateway.slashCalls, isEmpty);
      expect(gateway.dispatchCalls, isEmpty);
      expect(gateway.submissions, isEmpty);
      expect(
        tester.widget<TextField>(composer).controller?.text,
        '/review-a 12',
      );
    });

    testWidgets('a pasted path is sent as a message (Desktop rule)', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      const path = '/home/ana/artifacts/hermes-132/maquetas/L3-visor.png';
      await tester.enterText(composer, path);
      await tester.pump(const Duration(milliseconds: 300));
      // No command palette and no completion lookup for a path.
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
      expect(gateway.slashCompletionCalls, 0);
      await _submitSlash(tester);
      expect(find.text(s.chaCommandUnknown(path.substring(1))), findsNothing);
      expect(gateway.submissions, [path]);
      expect(gateway.dispatchCalls, isEmpty);
      // Close the turn it started, as the other send tests here do.
      gateway.emit('message.complete', {'text': 'ok'});
      await tester.pump(const Duration(milliseconds: 350));
    });

    testWidgets('several pasted paths, one per line, are one message', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      const two = '/home/x/y.png\n/home/x/z.png';
      await tester.enterText(composer, two);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
      await _submitSlash(tester);
      expect(find.text(s.chaCommandUnknown('home/x/y.png')), findsNothing);
      expect(gateway.submissions, [two]);
      gateway.emit('message.complete', {'text': 'ok'});
      await tester.pump(const Duration(milliseconds: 350));
    });

    testWidgets('an unknown command is still refused with its notice', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(composer, '/zzz');
      await tester.pump(const Duration(milliseconds: 300));
      await _submitSlash(tester);
      expect(find.text(s.chaCommandUnknown('zzz')), findsOneWidget);
      expect(gateway.submissions, isEmpty);
      expect(tester.widget<TextField>(composer).controller?.text, '/zzz');
    });

    testWidgets('a no-argument slash executes immediately exactly once', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      final completion = Completer<SlashCompletionBatch>();
      gateway.slashCompletion = completion;
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;

      await tester.enterText(composer, '/he');
      _showKeyboard(tester);
      await tester.pump(const Duration(milliseconds: 250));
      expect(gateway.slashCompletionCalls, 1);
      final help = find.byKey(const ValueKey('chat-slash-command-help'));
      expect(help, findsOneWidget);

      await tester.tap(help);
      completion.complete(
        SlashCompletionBatch.fromJson(const {
          'items': <Object>[
            {'replacement': '/remote-late', 'meta': 'late'},
          ],
        }, input: '/he'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      expect(
        find.byKey(const ValueKey('chat-slash-help-dialog')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
      expect(gateway.submissions, isEmpty);
      expect(gateway.slashCalls, isEmpty);

      Navigator.of(
        tester.element(find.byKey(const ValueKey('chat-slash-help-dialog'))),
      ).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      final field = tester.widget<TextField>(composer);
      expect(field.controller?.text, isEmpty);
      expect(field.focusNode?.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('navigation slash opens route once', (tester) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      final controller = tester.widget<TextField>(composer).controller!;
      await tester.enterText(composer, '/ski');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byKey(const ValueKey('chat-slash-command-skills')));
      await tester.pumpAndSettle();
      expect(find.byType(CapabilitiesHub), findsOneWidget);
      expect(controller.text, isEmpty);
      expect(gateway.submissions, isEmpty);
      expect(gateway.slashCalls, isEmpty);
    });

    // A new chat replaces this chat's route: text not saved in its Files
    // panel went with it. It is asked about first, and staying keeps this
    // very chat.
    testWidgets('/new asks before replacing a chat with unsaved text', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final before = tester.state(find.byType(ChatScreen));
      final hold = UnsavedWorkGuard.hold(
        Navigator.of(tester.element(find.byType(ChatScreen))),
        onDiscarded: () {},
      );
      addTearDown(hold.release);
      final composer = find.byType(TextField).last;

      await tester.enterText(composer, '/new');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(s.pw1215DiscardTitle), findsOneWidget);
      await tester.tap(find.byKey(UnsavedWorkGuard.keepKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text(s.pw1215DiscardTitle), findsNothing);
      expect(
        identical(tester.state(find.byType(ChatScreen)), before),
        isTrue,
        reason: 'the user stayed: the same chat, not a new one',
      );

      await tester.enterText(find.byType(TextField).last, '/new');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(UnsavedWorkGuard.discardKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(
        identical(tester.state(find.byType(ChatScreen)), before),
        isFalse,
        reason: 'discarded: the new chat took the route',
      );
      expect(gateway.submissions, isEmpty);
    });

    testWidgets('typed /skills opens the capabilities hub without sending', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      final controller = tester.widget<TextField>(composer).controller!;
      await tester.enterText(composer, '/Skills  ');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      await tester.pumpAndSettle();

      expect(find.byType(CapabilitiesHub), findsOneWidget);
      final hub = tester.widget<CapabilitiesHub>(find.byType(CapabilitiesHub));
      expect(hub.connection.id, _connection().id);
      // The Skills tab of the one Extensions screen.
      expect(hub.initialTab, isNull);
      expect(hub.initialSegment, CapabilitiesSegment.installed);
      expect(controller.text, isEmpty);
      expect(gateway.submissions, isEmpty);
      expect(gateway.slashCalls, isEmpty);

      // Exactly one route was pushed: closing the hub returns to the chat.
      Navigator.of(tester.element(find.byType(CapabilitiesHub))).pop();
      await tester.pumpAndSettle();
      final chatRoute = ModalRoute.of(tester.element(find.byType(ChatScreen)));
      expect(chatRoute?.isCurrent, isTrue);
    });

    testWidgets('the /skills hub menu offers no bridge-only skills screen', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.enterText(composer, '/skills');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      await tester.pumpAndSettle();

      final more = find.descendant(
        of: find.byType(CapabilitiesHub),
        matching: find.byIcon(HIcons.more_vert_rounded),
      );
      expect(more, findsOneWidget);
      await tester.tap(more);
      await tester.pumpAndSettle();
      // Install, uninstall, toggle and hub search (skills.sh included) live
      // in the screen itself; the ⋯ keeps what is about the whole server.
      expect(find.byKey(const ValueKey('exu-more-tools')), findsOneWidget);
      expect(find.byKey(const ValueKey('exu-more-server')), findsOneWidget);
      expect(find.byKey(const ValueKey('cph-menu-classic')), findsNothing);
    });
    testWidgets(
      '/model clears composer and restores focus after selector closes',
      (tester) async {
        final gateway = _SlashGateway();
        await _pumpSlashChat(tester, gateway);
        final composer = find.byType(TextField).last;

        await tester.tap(composer);
        await tester.enterText(composer, '/model ');
        _showKeyboard(tester);
        await tester.pump(const Duration(milliseconds: 250));
        final fieldBeforeSubmit = tester.widget<TextField>(composer);
        expect(fieldBeforeSubmit.controller?.text, '/model ');
        final sendAction = find.descendant(
          of: find.byKey(const ValueKey('send')),
          matching: find.byType(ConsoleSendFace),
        );
        final onPressed = tester
            .widget<ConsoleSendFace>(sendAction)
            .press;
        expect(onPressed, isNotNull);
        onPressed!();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(fieldBeforeSubmit.controller?.text, isEmpty);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('chat-model-dialog')), findsOneWidget);
        expect(fieldBeforeSubmit.controller?.text, isEmpty);
        expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
        expect(gateway.submissions, isEmpty);
        expect(gateway.slashCalls, isEmpty);
        Navigator.of(
          tester.element(find.byKey(const ValueKey('chat-model-dialog'))),
        ).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));

        expect(fieldBeforeSubmit.controller?.text, isEmpty);
        expect(fieldBeforeSubmit.focusNode?.hasFocus, isTrue);
        expect(gateway.submissions, isEmpty);
        expect(gateway.slashCalls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '/model with an unmatched argument restores focus after lookup',
      (tester) async {
        final gateway = _SlashGateway();
        await _pumpSlashChat(tester, gateway);
        final composer = find.byType(TextField).last;

        await tester.tap(composer);
        await tester.enterText(composer, '/model definitely-not-a-model');
        _showKeyboard(tester);
        await tester.pump(const Duration(milliseconds: 250));
        final field = tester.widget<TextField>(composer);
        final sendAction = find.descendant(
          of: find.byKey(const ValueKey('send')),
          matching: find.byType(ConsoleSendFace),
        );
        final onPressed = tester
            .widget<ConsoleSendFace>(sendAction)
            .press;
        expect(onPressed, isNotNull);

        onPressed!();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));

        expect(field.controller?.text, isEmpty);
        expect(find.byKey(const ValueKey('chat-model-dialog')), findsOneWidget);
        expect(gateway.submissions, isEmpty);
        expect(gateway.slashCalls, isEmpty);

        Navigator.of(
          tester.element(find.byKey(const ValueKey('chat-model-dialog'))),
        ).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));

        expect(field.focusNode?.hasFocus, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('busy ejecuta slash remoto sin encolar ni redirigir', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      final chat = await _pumpSlashChat(tester, gateway);

      expect(
        await chat.send(
          fullText: 'turno vivo',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.enterText(composer, '/goal corregir ahora');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);

      expect(gateway.slashCalls, ['goal corregir ahora']);
      expect(gateway.submissions, ['turno vivo']);
      expect(chat.queuedMessages, isEmpty);
      expect(tester.widget<TextField>(composer).controller?.text, isEmpty);
      expect(tester.takeException(), isNull);

      gateway.emit('message.complete', {'text': 'listo'});
      await tester.pump(const Duration(milliseconds: 350));
    });

    testWidgets(
      'busy /compress with attachment preserves exact editable batch and does zero RPC',
      (tester) async {
        final gateway = _SlashGateway();
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('compress-file-draft-'),
        ))!;
        addTearDown(() async {
          await removeTestDir(temp);
        });
        final file = (await tester.runAsync(() async {
          final value = File('${temp.path}/evidence.txt');
          await value.writeAsString('safe');
          return value;
        }))!;
        final attachment = AttachmentDraft(
          localId: 'compress-file',
          type: AttachmentType.document,
          name: 'evidence.txt',
          mimeType: 'text/plain',
          sizeBytes: file.lengthSync(),
          localPath: file.path,
        );
        String scope(String value) =>
            base64Url.encode(utf8.encode(value)).replaceAll('=', '');
        secureStore['chat_draft_v3.${scope('slash-widget')}.${scope('default')}.${scope(_session.id)}'] =
            jsonEncode({
              'savedAt': DateTime.now().millisecondsSinceEpoch,
              'text': '/compress keep exact',
              'attachments': [attachment.toJson()],
            });

        final chat = await _pumpSlashChat(tester, gateway);
        expect(
          await chat.send(
            fullText: 'turno vivo',
            model: 'hermes-agent',
            history: const [],
          ),
          isTrue,
        );
        await tester.pump(const Duration(milliseconds: 400));
        final composer = find.byType(TextField).last;
        final field = tester.widget<TextField>(composer);
        expect(field.controller?.text, '/compress keep exact');

        await _submitSlash(tester);

        expect(field.controller?.text, '/compress keep exact');
        expect(find.textContaining('evidence.txt'), findsWidgets);
        expect(chat.queuedMessages, isEmpty);
        expect(gateway.slashCalls, isEmpty);
        expect(gateway.submissions, ['turno vivo']);
        expect(tester.takeException(), isNull);
        gateway.emit('message.complete', {'text': 'listo'});
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets('/model with an argument gives feedback without a runtime', (
      tester,
    ) async {
      final gateway = _SlashGateway()..resumeExistingError = _syntheticRpcError;
      final chat = await _pumpSlashChat(tester, gateway);
      // The stored session is gone, so no runtime can be acquired:
      // ensureDesktopRuntime answers false instead of throwing.
      chat.markStoredSessionGone();
      expect(
        await chat.ensureDesktopRuntime(acquireForExplicitAction: true),
        isFalse,
      );
      final composer = find.byType(TextField).last;

      await tester.tap(composer);
      await tester.enterText(composer, '/model bad-model');
      await tester.pump(const Duration(milliseconds: 250));
      final field = tester.widget<TextField>(composer);

      await _submitSlash(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 240));

      final sheetOpened = find
          .byKey(const ValueKey('chat-model-dialog'))
          .evaluate()
          .isNotEmpty;
      final noticeShown = find.byType(SnackBar).evaluate().isNotEmpty;
      expect(
        sheetOpened || noticeShown,
        isTrue,
        reason: 'the command must not be silently dropped',
      );
      expect(gateway.submissions, isEmpty);
      expect(field.controller?.text, isNot('/model bad-model'));
    });

    testWidgets('/model preserves rejection and accepted retry clears once', (
      tester,
    ) async {
      final gateway = _SlashGateway()
        ..modelError = const TuiGatewayRpcError(
          'config.set',
          'rejected',
          code: 5001,
        );
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;

      await tester.tap(composer);
      await tester.enterText(composer, '/model bad-model');
      await tester.pump(const Duration(milliseconds: 250));
      final field = tester.widget<TextField>(composer);
      var composerChanges = 0;
      field.controller!.addListener(() => composerChanges++);
      final sendAction = find.descendant(
        of: find.byKey(const ValueKey('send')),
        matching: find.byType(ConsoleSendFace),
      );

      tester.widget<ConsoleSendFace>(sendAction).press!();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));

      expect(gateway.modelSelections.single.modelId, 'bad-model');
      expect(field.controller?.text, '/model bad-model');
      expect(field.focusNode?.hasFocus, isTrue);
      expect(composerChanges, 0);
      expect(gateway.submissions, isEmpty);

      gateway.modelError = null;
      tester.widget<ConsoleSendFace>(sendAction).press!();
      await tester.pump(const Duration(milliseconds: 500));

      expect(gateway.modelSelections, hasLength(2));
      expect(field.controller?.text, isEmpty);
      expect(composerChanges, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'an unavailable slash preserves invocation and composer focus',
      (tester) async {
        final gateway = _SlashGateway();
        await _pumpSlashChat(tester, gateway);
        final composer = find.byType(TextField).last;

        await tester.tap(composer);
        await tester.enterText(composer, '/compact');
        await tester.pump(const Duration(milliseconds: 250));
        final field = tester.widget<TextField>(composer);
        final sendAction = find.descendant(
          of: find.byKey(const ValueKey('send')),
          matching: find.byType(ConsoleSendFace),
        );
        final onPressed = tester
            .widget<ConsoleSendFace>(sendAction)
            .press;
        expect(onPressed, isNotNull);

        onPressed!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));

        expect(field.controller?.text, '/compact');
        expect(field.focusNode?.hasFocus, isTrue);
        expect(gateway.submissions, isEmpty);
        expect(gateway.slashCalls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'REGRESSION_COMP2A /compress invalidation is not dispatched or replayed',
      (tester) async {
        final gateway = _SlashGateway();
        final storage = _GatedCompressionStorage();
        final chat = await _pumpSlashChat(
          tester,
          gateway,
          compressionRestoreStore: CompressionRestoreStore(
            storage: storage,
            mutationNamespaceForTesting: 'comp2a-authority-widget',
          ),
        );
        final composer = find.byType(TextField).last;
        await tester.tap(composer);
        await tester.enterText(composer, '/compress authority target');
        await tester.pump(const Duration(milliseconds: 250));
        final field = tester.widget<TextField>(composer);

        storage.gateNextRead();
        _sendAction(tester).press!();
        await tester.pump();
        await storage.readEntered!.future;
        chat.invalidatePassiveRead();
        storage.releaseRead!.complete();
        await tester.pump(const Duration(milliseconds: 500));

        expect(gateway.slashCalls, isEmpty);
        expect(gateway.submissions, isEmpty);
        expect(field.controller?.text, '/compress authority target');

        // Only a second explicit gesture creates fresh authority.
        await tester.tap(composer);
        await tester.pump();
        await _submitSlash(tester);
        expect(gateway.slashCalls, ['compress authority target']);
        expect(gateway.submissions, isEmpty);
        expect(field.controller?.text, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('/compress preserves rejected invocation', (tester) async {
      final gateway = _SlashGateway()
        ..slashResult = DesktopCommandRpcResult.fromJson({
          'type': 'error',
          'accepted': false,
          'status': 'rejected',
        });
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.tap(composer);
      await tester.enterText(composer, '/compress release decisions');
      await tester.pump(const Duration(milliseconds: 250));
      final field = tester.widget<TextField>(composer);
      await _submitSlash(tester);
      expect(gateway.slashCalls, ['compress release decisions']);
      expect(field.controller?.text, '/compress release decisions');
      expect(field.focusNode?.hasFocus, isTrue);
      gateway.slashResult = _acceptedResult;
      await _submitSlash(tester);
      expect(gateway.slashCalls, hasLength(2));
      expect(field.controller?.text, isEmpty);
      gateway._events.add(
        const TuiGatewayEvent(
          type: 'status.update',
          sessionId: 'runtime-slash-test',
          payload: {
            'kind': 'compacted',
            'info': {
              '_lineage_root_id': 'session-slash-test',
              'stored_session_id': 'session-slash-test-compressed',
            },
          },
        ),
      );
      await tester.pump();
      await tester.pump();
      gateway
        ..slashError = _syntheticRpcError
        ..dispatchError = _syntheticRpcError;
      await tester.enterText(composer, '/compress retry me');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      // A legacy transport failure that still lets a durable fence arm
      // (`desktopCompressionAwaitingReconciliation` is true here, same as
      // the structured "pending" case in REGRESSION_COMP_FIX3) is genuinely
      // uncertain, not a rejection — the composer clears like the rest of a
      // sent command and the floating dock/late `compacted` event below is
      // the signal, not stale text sitting in the field.
      expect(field.controller?.text, isEmpty);
      gateway._events.add(
        const TuiGatewayEvent(
          type: 'status.update',
          sessionId: 'runtime-slash-test',
          payload: {
            'kind': 'compacted',
            'info': {
              '_lineage_root_id': 'session-slash-test',
              'stored_session_id': 'session-slash-test-compressed-again',
            },
          },
        ),
      );
      await tester.pump();
      await tester.pump();
      gateway.resumeExistingError = _syntheticRpcError;
      await tester.enterText(composer, '/compress no runtime');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      // The still-set slashError/dispatchError from the previous attempt
      // (never reset) means this also resolves ambiguous rather than a
      // clean rejection — same as the case just above, the composer stays
      // cleared rather than restoring stale text.
      expect(field.controller?.text, isEmpty);
    });
    testWidgets('/compress preserves a late draft', (tester) async {
      final gate = Completer<DesktopCommandRpcResult>();
      final gateway = _SlashGateway()..slashGate = gate;
      await _pumpSlashChat(tester, gateway);
      final composer = find.byType(TextField).last;
      await tester.enterText(composer, '/compress first');
      await tester.pump(const Duration(milliseconds: 250));
      _sendAction(tester).press!();
      await tester.pump();
      tester.widget<TextField>(composer).controller!.text = 'new draft';
      gate.complete(_acceptedResult);
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.widget<TextField>(composer).controller?.text, 'new draft');
    });
    testWidgets('read-only has no slash submission surface', (tester) async {
      await _pumpSlashChat(tester, _SlashGateway(), readOnly: true);
      expect(find.byType(TextField), findsNothing);
    });
    testWidgets('remote slash preserves late composer state', (tester) async {
      final gateway = _SlashGateway()..slashResult = _rejectedResult;
      final stt = _OpenSttEngine();
      final chat = await _pumpSlashChat(tester, gateway, stt: stt);
      final composer = find.byType(TextField).last;
      final field = tester.widget<TextField>(composer);
      await tester.enterText(composer, '/goal rejected');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      expect(field.controller?.text, '/goal rejected');
      gateway.slashError = _syntheticRpcError;
      await tester.enterText(composer, '/goal errors');
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      expect(field.controller?.text, '/goal errors');
      final idleGate = Completer<DesktopCommandRpcResult>();
      gateway
        ..slashError = null
        ..slashGate = idleGate
        ..submitError = StateError('prompt rejected before acceptance');
      chat.state = ChatPipelineState.idle;
      await tester.enterText(composer, '/goal idle');
      final sendAction = _sendAction(tester);
      sendAction.press!();
      sendAction.press!();
      await tester.pump();
      await tester.enterText(composer, 'directed turn');
      await tester.pump(const Duration(milliseconds: 400));
      tester
          .widget<HermesTactileAction>(find.byKey(const ValueKey('mic')))
          .onPressed!();
      await tester.pump();
      stt._results.add(const SttResult('dictado tardío', false));
      await tester.pump(const Duration(milliseconds: 400));
      idleGate.complete(_directedResult);
      await tester.pump(const Duration(milliseconds: 800));
      expect(gateway.slashCalls, hasLength(3));
      expect(find.byKey(const ValueKey('recording')), findsOneWidget);
      expect(stt.stopCalls, 0);
      expect(field.controller?.text, 'directed turn');
      HermesNotice.of(
        tester.element(find.byType(ChatScreen).last),
      ).clearSnackBars();
      await _pumpSlashChat(tester, gateway, stt: stt);
      final restored = tester.widget<TextField>(find.byType(TextField).last);
      expect(restored.controller?.text, 'directed turn');
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.submissions, ['directed turn']);
      final recovered = jsonDecode(sealed['chat_turn_outbox_v1']!) as Map;
      final recoveredId = (recovered.values.single as Map)['client_turn_id'];

      // Un turno dirigido recuperado conserva la propiedad de su outbox hasta
      // que el usuario lo descarte explícitamente; enviar otro lote no puede
      // reemplazarlo ni crear una segunda entrega potencialmente duplicada.
      gateway.submitError = null;

      await tester.enterText(
        find.byType(TextField).last,
        '/goal second directed turn',
      );
      await tester.pump(const Duration(milliseconds: 250));
      await _submitSlash(tester);
      expect(gateway.submissions, ['directed turn']);
      final afterBlockedSlash =
          jsonDecode(sealed['chat_turn_outbox_v1']!) as Map;
      expect(afterBlockedSlash, hasLength(1));
      expect(
        (afterBlockedSlash.values.single as Map)['client_turn_id'],
        recoveredId,
      );

      await tester.enterText(find.byType(TextField).last, 'directed turn');
      await tester.pump(const Duration(milliseconds: 250));
      _sendAction(tester).press!();
      await tester.pump(const Duration(milliseconds: 800));
      expect(gateway.submissions, ['directed turn']);
      final stillRecovered =
          jsonDecode(sealed['chat_turn_outbox_v1']!) as Map;
      expect(stillRecovered, hasLength(1));
      expect(
        (stillRecovered.values.single as Map)['client_turn_id'],
        recoveredId,
      );

      // The recovered turn is said by the chat's island («Mensaje sin
      // confirmar»); «Descartar» is its second action, behind a tap.
      await tester.tap(find.byKey(const ValueKey('island-event-line')).last);
      await tester.pump(const Duration(milliseconds: 400));
      final discard = find.byKey(const ValueKey('recovered-turn-discard'));
      await tester.tap(discard.last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(restored.controller?.text, 'directed turn');
      expect(sealed.containsKey('chat_turn_outbox_v1'), isFalse);
      await _pumpSlashChat(tester, gateway, stt: stt);
      final resubmitted = tester.widget<TextField>(find.byType(TextField).last);
      expect(resubmitted.controller?.text, 'directed turn');
      gateway.submitError = null;
      _sendAction(tester).press!();
      await tester.pump(const Duration(milliseconds: 800));
      expect(gateway.submissions, ['directed turn', 'directed turn']);
      final submitted = jsonDecode(sealed['chat_turn_outbox_v1']!) as Map;
      final submittedId = (submitted.values.single as Map)['client_turn_id'];
      expect(submittedId, isNot(recoveredId));
      gateway._events.add(
        const TuiGatewayEvent(
          type: 'message.complete',
          sessionId: 'runtime-slash-test',
          payload: {'text': 'done'},
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    });
    testWidgets('recording and transcribing hide slash suggestions', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      final stt = _OpenSttEngine();
      await _pumpSlashChat(tester, gateway, stt: stt);
      final composer = find.byType(TextField).last;

      await tester.enterText(composer, '/comp');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mic')));
      await tester.pump();
      expect(find.byKey(const ValueKey('recording')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('recording')));
      await tester.pump();
      expect(stt.stopCalls, 1);
      expect(find.byKey(const ValueKey('chat-slash-palette')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('slash palette fits 320dp at text scale 2 without overflow', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(320, 760)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);

      await tester.enterText(find.byType(TextField).last, '/');
      await tester.pump(const Duration(milliseconds: 250));

      final palette = find.byKey(const ValueKey('chat-slash-palette'));
      expect(palette, findsOneWidget);
      expect(tester.getSize(palette).width, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });
  });

  group('what the agent says outside the turn', () {
    testWidgets('a notice keeps its key: the same key replaces it, and a '
        'sticky one stays until Hermes clears that key', (tester) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);

      // agent/credits_tracker.py, as notification.show sends it.
      gateway.emit('notification.show', const {
        'text': 'Access paused until you top up',
        'level': 'error',
        'kind': 'sticky',
        'ttl_ms': null,
        'key': 'credits.depleted',
        'id': 'credits.depleted',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final paused = find.text('Access paused until you top up');
      expect(paused, findsOneWidget);

      // Sticky: still there long after a timed notice would have gone.
      await tester.pump(const Duration(seconds: 12));
      expect(paused, findsOneWidget);

      // Another key's clear leaves it.
      gateway.emit('notification.clear', const {'key': 'credits.usage'});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(paused, findsOneWidget);

      // The same key again: one notice, with the new words.
      gateway.emit('notification.show', const {
        'text': 'Access still paused',
        'level': 'error',
        'kind': 'sticky',
        'ttl_ms': null,
        'key': 'credits.depleted',
        'id': 'credits.depleted',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final still = find.text('Access still paused');
      expect(still, findsOneWidget);
      expect(paused, findsNothing);

      // Its own clear retires it.
      gateway.emit('notification.clear', const {'key': 'credits.depleted'});
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(still, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a review.summary is a row of the chat, without its glyph', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);

      gateway.emit('review.summary', const {
        'text': '💾 Self-improvement review: Memory updated',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('Self-improvement review: Memory updated'),
        findsOneWidget,
      );
      expect(find.textContaining('💾'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a review.summary is a quiet one-line receipt, said once', (
      tester,
    ) async {
      final gateway = _SlashGateway();
      await _pumpSlashChat(tester, gateway);

      gateway.emit('review.summary', const {
        'text':
            "💾 Self-improvement review: Skill 'html-mockup-iteration' "
            "patched · Skill 'html-mockup-iteration' patched "
            '(references/mobile-prototype-verification.md)',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final pill = find.byKey(const ValueKey('review-notice-pill'));
      expect(pill, findsOneWidget);
      final label = tester.widget<Text>(
        find.descendant(of: pill, matching: find.byType(Text)),
      );
      expect(label.maxLines, 1);
      expect(
        label.data,
        "Self-improvement review: Skill 'html-mockup-iteration' patched "
        '(references/mobile-prototype-verification.md)',
      );
      expect(tester.getSize(pill).height, 28);
      expect(tester.takeException(), isNull);
    });
  });
}
