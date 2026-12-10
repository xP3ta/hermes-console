// Drift check between the names Console speaks on the gateway socket and the
// names Hermes' published wire contract defines
// (test/fixtures/contract/gateway-contract.openrpc.json).
//
// Every RPC method Console calls and every event type its gateway consumers
// branch on must either exist in the contract or be listed below with the
// reason it is allowed to differ. The list is exact in both directions: a new
// undeclared name fails, and so does a listed name Console no longer uses, so
// the report stays truthful when the contract is refreshed.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/contract/gateway_contract.dart';

/// RPC methods Console still calls although the contract does not define
/// them. Each is a guarded fallback for older or newer gateways.
const _knownMethodDrift = <String, String>{
  'session.info':
      'Desktop\'s Bot Chat pointer probe (canonical-chat.ts '
      'findExistingCanonicalChat); Hermes registers it as a canonical method '
      '(tui_gateway/contracts/canonical.py) newer than this contract copy',
  'clarify.respond':
      'legacy (pre-v7) answer RPC; only used after request.answer/clarify.lock '
      'answer -32601',
  'sudo.respond': 'legacy answer RPC for gateways without server requests',
  'secret.respond': 'legacy answer RPC for gateways without server requests',
  'terminal.read.respond':
      'legacy answer RPC for gateways without server requests',
  'gateway.ping':
      'WebSocket-level heartbeat answered by tui_gateway/ws.py before '
      'JSON-RPC dispatch, so it never appears in the method registry',
  'turn.status':
      'idempotent turn probe of the exclusive-submit extension; Console '
      'treats a missing method as "unknown" and falls back',
  // Canonical-only methods: the fixture defines them under
  // `x-canonical-methods`, not `methods`, and Console sends them only once
  // the session authority is canonical.
  'prompt.resolve_unknown':
      'canonical-only (x-canonical-methods): acknowledges a turn lost in an '
      'owner restart (M1); sent only on the canonical wire',
  'session.mutate':
      'canonical-only (x-canonical-methods): operation=workspace replaces '
      'session.cwd.set / session.workspace.move on the canonical wire',
};

/// `session.control` action values whose args Console shapes in a `case`
/// (TuiGatewayClient._subgoalArgs): the event scanner reads them as events.
const _sessionControlCaseActions = ['subgoal.add', 'subgoal.remove'];

/// Event types Console branches on that the contract does not publish.
final _knownEventDrift = <String, String>{
  'approval.request':
      'transport-adapted: the `approval` server request is re-emitted under '
      'its legacy event name (tui_gateway_client._serverRequestLegacyEvents)',
  'clarify.request': 'transport-adapted `clarify` server request',
  'approval.settled':
      'canonical session authority frame (capability-negotiated adapter); '
      'drops or dispatches the prompt it settles (session_authority.dart)',
  'clarify.settled': 'canonical session authority frame, as approval.settled',
  'sudo.request': 'transport-adapted `sudo` server request',
  'secret.request': 'transport-adapted `secret` server request',
  'terminal.read.request': 'transport-adapted `terminal.read` server request',
  'approval.responded':
      'transport-adapted `request.cancel` for an approval '
      '(_translateRequestCancel)',
  'clarify.expire': 'transport-adapted `request.cancel`',
  'sudo.expire': 'transport-adapted `request.cancel`',
  'secret.expire': 'transport-adapted `request.cancel`',
  'terminal.read.expire': 'transport-adapted `request.cancel`',
  for (final kind in const [
    'vault.unlock',
    'vault.save_login',
    'vault.code',
  ]) ...{
    '$kind.request': 'transport-adapted vault server request',
    '$kind.expire': 'transport-adapted `request.cancel`',
    '$kind.expired': 'legacy expiry spelling of pre-v7 gateways',
  },
  'mcp.setup':
      'blocking-prompt family of older gateways '
      '(global_activity_aggregate._blockingPromptFamily); no longer sent',
  'message.user':
      'hosted-room log event kind (groups.log), not a socket event type',
  'gateway.ping': 'WebSocket heartbeat frame, filtered before dispatch',
  'gateway.pong': 'WebSocket heartbeat frame, filtered before dispatch',
  'session.closed': 'legacy terminal event of pre-0.19 gateways',
  // Not events: values of the `action` param of the `session.control`
  // method (DesktopGatewayCapability.sessionControl). The scanner reads them
  // in the `case`s of TuiGatewayClient._subgoalArgs, which shapes their
  // args. Hermes accepts them in tui_gateway/methods_session_control.py
  // (_MANAGER_ACTIONS); the contract names them in SessionControlArgs.
  for (final action in _sessionControlCaseActions)
    action:
        '`session.control` action value, not an event (args switch in '
        'TuiGatewayClient._subgoalArgs; contract SessionControlArgs)',
  'subagent.text': 'legacy child text event of pre-0.19 gateways',
};

/// Files whose event switches read the gateway event stream.
const _eventConsumerFiles = <String>[
  'lib/core/services/tui_gateway_client.dart',
  'lib/core/services/active_chat_service.dart',
  'lib/core/services/global_activity_aggregate.dart',
  'lib/core/services/profile_pet_service.dart',
  'lib/core/models/subagent_activity.dart',
  'lib/core/screens/session_list_screen.dart',
  'lib/core/screens/mission_control_screen.dart',
  'lib/core/screens/cron_screen.dart',
  'lib/core/screens/cron_detail_page.dart',
  'lib/core/services/projects_all_profiles.dart',
];

const _name = r"'([a-z_]+(?:\.[a-z_]+)+)'";

/// Calls that put a method name on the gateway socket.
final _rpcCall = RegExp(
  r'\b(?:_request|_requestConnected|_requestOptionalCapability|'
  r'_requestExclusiveSessionMutation|_controlRequest|_requestGroupOnLease|'
  r'_requestSessionRosterLease|_rpc|rpc|request|roomLinkRequest|_logRead|'
  r'_logWrite)\(\s*(?:[\w.]+,\s*)?'
  '$_name',
);
final _methodConst = RegExp(
  r'\bconst\s+(?:String\s+)?(?:method|\w+Method)\s*=\s*' + _name,
);
final _methodNamedArg = RegExp(r'\bmethod:\s*' + _name);
final _eventBranch = RegExp(
  r'\btype\s*[!=]=\s*' + _name + r'|\bcase\s+' + _name,
);
// Switch-expression arms: `'message.delta' || 'message.interim' => …`.
final _eventArm = RegExp(_name + r'\s*(?:=>|\|\|)');
final _eventSetBranch = RegExp(
  r'const\s*\{([^{}]*)\}\s*\.contains\(\s*(?:event\.)?type\)',
);
final _literal = RegExp(_name);

Map<String, Set<String>> _scan(Iterable<File> files, List<RegExp> patterns) {
  final found = <String, Set<String>>{};
  for (final file in files) {
    final source = file.readAsStringSync();
    for (final pattern in patterns) {
      for (final match in pattern.allMatches(source)) {
        final groups = [
          for (var i = 1; i <= match.groupCount; i++) match.group(i),
        ].whereType<String>();
        for (final group in groups) {
          final names = group.startsWith("'") || group.contains(',')
              ? _literal.allMatches(group).map((m) => m.group(1)!)
              : [group];
          for (final name in names) {
            (found[name] ??= <String>{}).add(file.path);
          }
        }
      }
    }
  }
  return found;
}

String _report(String title, Map<String, Set<String>> names, Set<String> ok) {
  final lines = [
    for (final name in names.keys.toList()..sort())
      if (!ok.contains(name)) '  $name  (${names[name]!.join(', ')})',
  ];
  return '$title:\n${lines.join('\n')}';
}

void main() {
  final contract = GatewayContract.load();
  final libFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.dart'));

  test('every RPC method Console calls is defined or a declared fallback', () {
    // Console Agents is a separate service with its own protocol
    // (`session.send`, `session.stop`…): its calls never reach the gateway
    // socket. Its folder takes nothing from the gateway client but a backoff.
    // The one other import that names the gateway is a text-only page shown in
    // Gateway SSH mode; the page itself is held to the same rule below.
    const unavailablePage =
        'lib/core/widgets/ssh_gateway_unavailable_page.dart';
    final gatewayDirective = RegExp(
      r'''(?:import|export|part)\s+['"][^'"]*(?:gateway|tui_)''',
    );
    expect(
      gatewayDirective.hasMatch(File(unavailablePage).readAsStringSync()),
      isFalse,
      reason: '$unavailablePage must stay a page without a gateway client',
    );
    const agentsDir = 'lib/core/console_agents/';
    bool agents(File file) =>
        file.path.replaceAll(r'\', '/').startsWith(agentsDir);
    for (final file in libFiles.where(agents)) {
      // Either quote: `prefer_single_quotes` is not enforced.
      for (final import in RegExp(
        r'''import\s+['"][^'"]*(?:gateway|tui_)[^'"]*['"][^;]*;''',
      ).allMatches(file.readAsStringSync())) {
        expect(
          import.group(0)!.replaceAll(RegExp(r'\s+'), ' ').replaceAll('"', "'"),
          anyOf(
            "import '../services/tui_gateway_client.dart' "
                'show GatewayReconnectBackoff;',
            "import '../../widgets/ssh_gateway_unavailable_page.dart';",
          ),
          reason: '${file.path} must not reach the gateway',
        );
      }
    }
    final called = _scan(libFiles.where((file) => !agents(file)), [
      _rpcCall,
      _methodConst,
      _methodNamedArg,
    ]);
    final drift = {
      for (final name in called.keys)
        if (!contract.methodNames.contains(name)) name,
    };
    // ignore: avoid_print
    print(
      'contract drift report — methods: ${called.length} called, '
      '${called.length - drift.length} in contract, ${drift.length} drift\n'
      '${_report('undeclared by contract', called, contract.methodNames)}',
    );
    expect(called.length, greaterThan(50), reason: 'scanner lost the calls');
    expect(
      drift.difference(_knownMethodDrift.keys.toSet()),
      isEmpty,
      reason: 'called but neither defined nor declared',
    );
    expect(
      _knownMethodDrift.keys.toSet().difference(drift),
      isEmpty,
      reason: 'declared drift no longer called: drop it from the list',
    );
  });

  test('every event Console branches on is published or declared', () {
    final consumed = _scan(_eventConsumerFiles.map(File.new), [
      _eventBranch,
      _eventArm,
      _eventSetBranch,
    ]);
    final known = {...contract.eventNames, ...contract.serverRequestNames};
    final drift = {
      for (final name in consumed.keys)
        if (!known.contains(name)) name,
    };
    // ignore: avoid_print
    print(
      'contract drift report — events: ${consumed.length} consumed, '
      '${consumed.length - drift.length} in contract, ${drift.length} drift\n'
      '${_report('undeclared by contract', consumed, known)}',
    );
    expect(consumed.length, greaterThan(30), reason: 'scanner lost events');
    expect(
      drift.difference(_knownEventDrift.keys.toSet()),
      isEmpty,
      reason: 'consumed but neither published nor declared',
    );
    expect(
      _knownEventDrift.keys.toSet().difference(drift),
      isEmpty,
      reason: 'declared drift no longer consumed: drop it from the list',
    );
  });

  test('the session.control actions declared above are the contract\'s', () {
    // Declared as event drift only because the scanner reads a `case`: the
    // contract must still name each as a `session.control` action, or the
    // declaration is stale.
    final args = contract.schemas['SessionControlArgs'] as Map?;
    final description = (args?['description'] as String?) ?? '';
    final params = contract.schemas['SessionControlParams'] as Map?;
    expect(params, isNotNull, reason: 'session.control params left');
    for (final action in _sessionControlCaseActions) {
      expect(description, contains(action), reason: action);
    }
  });

  test('the vendored contract records its upstream source', () {
    final source = File('test/fixtures/contract/SOURCE').readAsStringSync();
    String field(String key) =>
        RegExp(
          '^$key: (.+)\$',
          multiLine: true,
        ).firstMatch(source)?.group(1)?.trim() ??
        (throw StateError('SOURCE has no $key'));
    final commit = RegExp(r'^[0-9a-f]{40}$');
    expect(field('checkout_commit'), matches(commit));
    expect(field('contract_last_changed_commit'), matches(commit));
    // The recorded digest must name the bytes actually vendored: a hand-edited
    // or partially refreshed copy fails here.
    final vendored = File(
      'test/fixtures/contract/gateway-contract.openrpc.json',
    ).readAsBytesSync();
    expect(field('sha256'), sha256.convert(vendored).toString());
    expect(
      File('tool/contract/update_contract.sh').existsSync(),
      isTrue,
      reason: 'the refresh script must stay next to the vendored copy',
    );
  });
}
