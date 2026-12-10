// Every visible text of the Console Agents screens, in one place: all of
// them are [Strings] keys (the F6 reserve plus the ones added at
// integration), so every locale reads its own catalog.
library;

import 'package:flutter/widgets.dart';

import '../../../l10n/app_localizations.dart';
import '../agent_timeline.dart';
import '../console_agents_bridge.dart';
import '../console_agents_bridge_contract.dart';
import '../console_agents_errors.dart';
import '../console_agents_models.dart';

final class AgentsTexts {
  AgentsTexts._(this.s);

  /// With [s] in hand (no context).
  factory AgentsTexts.forStrings(Strings s) => AgentsTexts._(s);

  factory AgentsTexts.of(BuildContext context) =>
      AgentsTexts._(Strings.of(context));

  final Strings s;

  // ---- reserved in F6
  String get serverAgents => s.acpServerAgents;
  String get newSession => s.acpNewSession;
  String get pickAgent => s.acpPickAgent;
  String get pickFolder => s.acpPickFolder;
  String get notInstalled => s.acpNotInstalled;
  String get allowOnce => s.acpAllowOnce;
  String get deny => s.acpDeny;
  String get stop => s.acpStop;
  String get send => s.chaSendTooltip;
  String get refresh => s.commonRefresh;
  String get thinking => s.acpThinking;
  String get model => s.acpModel;
  String get commands => s.acpCommands;
  String get sessionEnded => s.acpSessionEnded;
  String get noChatMode => s.acpNoChatMode;
  String get textTooLong => s.acpTextTooLong;
  String get deleteTitle => s.acpDeleteSessionTitle;
  String get deleteBody => s.acpDeleteSessionBody;
  String get renameSession => s.acpRenameSession;
  String get closeSession => s.acpCloseSession;
  String signedOut(String command) => s.acpSignedOut(command);

  /// What to do about an agent that cannot start a thread; null when there
  /// is nothing the person can do from here (ready, or switched off on a
  /// shared server).
  String? nextStep(ConsoleAgent agent, {required bool personal}) {
    final signIn = personal ? s.agtNextSignIn : s.agtNextSignInShared;
    if (!agent.detected) return s.agtNextInstall;
    return switch (agent.reason) {
      AgentUnavailableReason.notInstalled => s.agtNextInstall,
      AgentUnavailableReason.unsupportedVersion =>
        agent.minVersion == null
            ? s.agtNextUpgrade
            : s.agtNextUpgradeMin(agent.minVersion!),
      // Only a server of one's own has a switch for it.
      _ when !agent.enabled => personal ? s.agtNextEnable : null,
      AgentUnavailableReason.missingDependency => s.agtNextDependency,
      AgentUnavailableReason.signedOut => signIn,
      AgentUnavailableReason.disabled => personal ? s.agtNextEnable : null,
      AgentUnavailableReason.other => s.agtNextUnavailable,
      null when agent.signedIn == false => signIn,
      null when !agent.available => s.agtNextUnavailable,
      null => null,
    };
  }

  /// One agent's state in a few words.
  String agentState(ConsoleAgent agent) {
    if (!agent.detected) return notInstalled;
    if (!agent.enabled) return s.agtOff;
    return switch (agent.reason) {
      AgentUnavailableReason.notInstalled => notInstalled,
      AgentUnavailableReason.missingDependency => s.agtMissingDependency,
      AgentUnavailableReason.unsupportedVersion => s.agtUnsupportedVersion,
      AgentUnavailableReason.signedOut => s.agtSignedOut,
      AgentUnavailableReason.disabled => s.agtOff,
      AgentUnavailableReason.other => s.agtUnavailable,
      null when !agent.available => s.agtUnavailable,
      null => agent.signedIn == false ? s.agtSignedOut : s.agtReady,
    };
  }

  String get signedOutOpenSteps => s.acpSignedOutOpenSteps;
  String get cancel => s.commonCancel;
  String get save => s.commonSave;
  String get delete => s.commonDelete;
  String get retry => s.commonRetry;

  // ---- added at integration (1.5.0 part 1)
  String get asksUnchecked => s.acpAsksUnchecked;

  /// What is said under an agent that may act without asking.
  String askWarning(ConsoleAgent agent) =>
      agent.onlyFullPermissions ? s.agtPermFullOnly : asksUnchecked;
  String installOnServer(String command) => s.acpInstallOnServer(command);
  String get reconnecting => s.acpReconnecting;
  String get noSessions => s.acpNoSessions;
  String get noAgents => s.acpNoAgents;
  String get loadMore => s.acpLoadMore;
  String get useThisFolder => s.acpUseThisFolder;
  String get parentFolder => s.acpParentFolder;
  String get composerHint => s.acpComposerHint;
  String get approvalFallbackTitle => s.acpApprovalFallbackTitle;
  String get sending => s.acpSending;
  String get uncertain => s.acpUncertain;
  String get notSent => s.acpNotSent;
  String get interrupted => s.acpInterrupted;
  String turnError(String error) =>
      error.isEmpty ? s.acpTurnFailed : s.acpTurnFailedWith(error);
  String get approvalExpired => s.acpApprovalExpired;
  String get partialAnswer => s.acpPartialAnswer;
  String get otherDevice => s.acpOtherDevice;

  // ---- Dashboard bridge detection and remote access setup (1.5.0)
  String get pluginMissing => s.acpPluginMissing;
  String get viaDashboard => s.acpViaDashboard;
  String get setupTitle => s.acpSetupTitle;
  String get setupWhat => s.acpSetupWhat;
  String get setupRisksTitle => s.acpSetupRisksTitle;
  String get setupRiskCode => s.acpSetupRiskCode;
  String get setupRiskIdentity => s.acpSetupRiskIdentity;
  String get setupRiskSudo => s.acpSetupRiskSudo;
  String get setupRiskNoAuto => s.acpSetupRiskNoAuto;
  String get setupRiskOutsideUnit => s.acpSetupRiskOutsideUnit;
  String get setupStepPtrace => s.acpSetupStepPtrace;
  String get setupStepPtraceNote => s.acpSetupStepPtraceNote;
  String get setupStepService => s.acpSetupStepService;
  String get setupStepServiceNote => s.acpSetupStepServiceNote;
  String get setupStepServiceConfig => s.acpSetupStepServiceConfig;
  String get setupStepServiceConfigNote => s.acpSetupStepServiceConfigNote;
  String get setupStepLogin => s.acpSetupStepLogin;
  String get setupStepLoginNote => s.acpSetupStepLoginNote;
  String get setupStepUnit => s.acpSetupStepUnit;
  String get setupStepUnitNote => s.acpSetupStepUnitNote;
  String get setupStepPlugin => s.acpSetupStepPlugin;
  String get setupStepPluginNote => s.acpSetupStepPluginNote;
  String get setupStepCheck => s.acpSetupStepCheck;
  String get setupStepCheckNote => s.acpSetupStepCheckNote;
  String get setupStepUpdate => s.acpSetupStepUpdate;
  String get setupStepUpdateNote => s.acpSetupStepUpdateNote;
  String get setupStepUpdatePlugin => s.acpSetupStepUpdatePlugin;
  String get setupStepUpdateAfter => s.acpSetupStepUpdateAfter;
  String get setupStepProjects => s.acpSetupStepProjects;
  String get setupStepProjectsNote => s.acpSetupStepProjectsNote;
  String get setupRemove => s.acpSetupRemove;
  String get setupNoInstall => s.acpSetupNoInstall;
  String get setupCheckAgain => s.acpSetupCheckAgain;
  String get setupSignedOutState => s.acpSetupSignedOutState;
  String get copied => s.acpSetupCopied;
  String get copy => s.commonCopy;

  /// Why the bridge's service is not usable, by `service` and `websocket`
  /// (the plugin's English `detail` is never shown).
  String bridgeService(ConsoleAgentsBridgeStatus status) {
    if (!status.websocket) return s.acpBridgeNoWebSocket;
    return switch (status.service) {
      ConsoleAgentsBridgeService.notInstalled => s.acpBridgeNotInstalled,
      ConsoleAgentsBridgeService.notRunning => s.acpBridgeNotRunning,
      ConsoleAgentsBridgeService.untrusted => s.acpBridgeUntrusted,
      ConsoleAgentsBridgeService.unhealthy => s.acpBridgeUnhealthy,
      ConsoleAgentsBridgeService.timeout => s.acpBridgeTimeout,
      ConsoleAgentsBridgeService.unsupported => s.acpBridgeUnsupportedPlatform,
      ConsoleAgentsBridgeService.ready ||
      ConsoleAgentsBridgeService.unknown ||
      null => s.acpBridgeServiceUnknown,
    };
  }

  String stateLabel(AgentSessionState state) => switch (state) {
    AgentSessionState.starting => s.acpStateStarting,
    AgentSessionState.idle => s.acpStateIdle,
    AgentSessionState.running => s.acpStateRunning,
    AgentSessionState.stopped => s.acpStateStopped,
    AgentSessionState.unknown => '',
  };

  /// Connection-level failure.
  String failure(ConsoleAgentsFailureKind kind) => switch (kind) {
    ConsoleAgentsFailureKind.authUnsupported => s.acpAuthUnsupported,
    ConsoleAgentsFailureKind.unsupportedVersion => s.acpUnsupportedVersion,
    ConsoleAgentsFailureKind.unreachable ||
    ConsoleAgentsFailureKind.identityUnavailable => s.acpServiceUnreachable,
    ConsoleAgentsFailureKind.serviceUnavailable => s.acpServiceUnavailable,
    ConsoleAgentsFailureKind.pluginDisabled => s.agtPluginDisabled,
    ConsoleAgentsFailureKind.authRejected => s.acpAuthRejected,
    ConsoleAgentsFailureKind.badEndpoint => s.acpBadEndpoint,
    ConsoleAgentsFailureKind.insecurePath => s.acpInsecurePath,
    ConsoleAgentsFailureKind.originRefused => s.acpOriginRefused,
    ConsoleAgentsFailureKind.rateLimited => s.acpRateLimited,
    ConsoleAgentsFailureKind.tooManyConnections => s.acpTooManyConnections,
  };

  /// Why the connection editor refuses a typed URL
  /// (`AgentsUrlField.problem`): one the Bearer could never travel to says
  /// so, rather than the runtime «not available on this network».
  String urlProblem(ConsoleAgentsFailureKind kind) =>
      kind == ConsoleAgentsFailureKind.insecurePath
      ? s.acpUrlNoSignIn
      : failure(kind);

  /// Any error the controllers surface.
  String error(Object error) => switch (error) {
    ConsoleAgentsException(:final kind) => failure(kind),
    ConsoleAgentsReadOnly() => s.readOnlyNotice,
    ConsoleAgentsTextTooLarge() => textTooLong,
    ConsoleAgentsDisconnected() => s.acpDisconnected,
    ConsoleAgentsRpcException(:final reason, :final message) =>
      switch (reason) {
        ConsoleAgentsRpcReason.notFound => s.acpSessionNotFound,
        ConsoleAgentsRpcReason.forbiddenCwd => s.acpForbiddenCwd,
        ConsoleAgentsRpcReason.unknownAgent => s.acpUnknownAgent,
        ConsoleAgentsRpcReason.notInstalled => notInstalled,
        ConsoleAgentsRpcReason.limit => s.acpLimit,
        ConsoleAgentsRpcReason.busy => s.acpBusy,
        ConsoleAgentsRpcReason.notRunning => s.acpNotRunning,
        ConsoleAgentsRpcReason.tooLarge => textTooLong,
        ConsoleAgentsRpcReason.rateLimited => failure(
          ConsoleAgentsFailureKind.rateLimited,
        ),
        // The adapter explains it (PROTOCOL §2: «OpenCode is still
        // answering; Stop first»).
        ConsoleAgentsRpcReason.refused
            when _sentence(message) == _pluginDisabled =>
          s.agtPluginDisabled,
        // `work.create` / `work.add_agent` with an agent that cannot start
        // here: «Codex is not available here (not_installed)» (plugin
        // methods.py `_available`), said in the app's words.
        ConsoleAgentsRpcReason.refused
            when _notAvailableHere(message) != null =>
          _notAvailableHere(message)!,
        ConsoleAgentsRpcReason.refused when message.isNotEmpty => message,
        // PROTOCOL §10.16.
        ConsoleAgentsRpcReason.confirmRequired => s.hilErrConfirm,
        ConsoleAgentsRpcReason.notProposed => s.hilErrNotProposed,
        ConsoleAgentsRpcReason.noWorktree => s.hilErrNoWorktree,
        ConsoleAgentsRpcReason.notARepo => s.hilErrNotRepo,
        ConsoleAgentsRpcReason.hostUntrusted => s.hilErrHostUntrusted,
        ConsoleAgentsRpcReason.hostUnreachable => s.hilErrHostUnreachable,
        ConsoleAgentsRpcReason.fingerprintMismatch => s.hilErrFingerprint,
        ConsoleAgentsRpcReason.forgeMissing => s.hilErrForgeMissing,
        ConsoleAgentsRpcReason.forgeSignedOut => s.hilErrForgeSignedOut,
        ConsoleAgentsRpcReason.unsupportedOnHost => s.hilErrUnsupportedHost,
        ConsoleAgentsRpcReason.taskRequired => s.hilErrTaskRequired,
        ConsoleAgentsRpcReason.aboveParent => s.hilErrAboveParent,
        ConsoleAgentsRpcReason.outsideFolder => s.hilErrOutsideFolder,
        ConsoleAgentsRpcReason.unsupportedChild => s.hilErrUnsupportedChild,
        ConsoleAgentsRpcReason.helperDepth => s.hilErrHelperDepth,
        ConsoleAgentsRpcReason.unavailable when message.isNotEmpty =>
          s.hilErrRefused(message),
        _ => s.acpActionFailed,
      },
    _ => s.acpServiceUnreachable,
  };

  // The plugin's own sentences about itself (PROTOCOL §9.6, §9.7) come in
  // English; these are said in the app's language, also when a thread's history
  // brings them back. Any other text is shown as it came.
  static const String _pluginDisabled =
      'the plugin was disabled in the dashboard';
  static final RegExp _stoppedByServer = RegExp(
    r'^[^:;\n]{1,60} was stopped\.$',
  );

  static final RegExp _notAvailable = RegExp(
    r'^(.{1,60}) is not available here \(([a-z_]+)\)\.?$',
  );

  String? _notAvailableHere(String message) {
    final m = _notAvailable.firstMatch(message.trim());
    if (m == null) return null;
    final name = m[1]!;
    return switch (AgentUnavailableReason.of(m[2])) {
      AgentUnavailableReason.notInstalled => s.hilCliMissing(name),
      AgentUnavailableReason.missingDependency =>
        '$name: ${s.agtMissingDependency}',
      AgentUnavailableReason.unsupportedVersion =>
        '$name: ${s.agtUnsupportedVersion}',
      AgentUnavailableReason.signedOut => '$name: ${s.agtSignedOut}',
      AgentUnavailableReason.disabled => '$name: ${s.agtOff}',
      _ => '$name: ${s.agtUnavailable}',
    };
  }

  static String _sentence(String text) =>
      text.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');

  String _pluginStatus(String text) => switch (_sentence(text)) {
    _pluginDisabled => s.agtPluginWasDisabled,
    'this agent was stopped to make room for another one; your next message '
        'starts it again' =>
      s.agtStoppedForRoom,
    _ => text,
  };

  String _withCode(String text, int? code) =>
      code == null ? text : '$text ${s.agtErrorCode('$code')}';

  /// A `session.error` the plugin names by `kind` (§10.24), in the app's
  /// words with [agent]; null for a kind this app does not know (its
  /// English `message` is then the fallback).
  String? sessionError(AgentNoticeItem item, String agent) {
    final who = agent.trim().isEmpty ? s.agtTheAgent : agent.trim();
    return switch (item.error) {
      'new_conversation' => s.agtErrNewConversation(who),
      'agent_error' =>
        item.code == null
            ? s.agtErrAgentError(who)
            : s.agtErrAgentErrorCode(who, '${item.code}'),
      // 1.2.0-c40: the cause, when the owner can do something about it.
      'start_failed' => switch (item.reason) {
        'account_missing' when item.account.trim().isNotEmpty =>
          s.agtErrAccountMissing(item.account.trim(), who),
        'rules_unconfirmed' => s.agtErrRulesUnconfirmed(who),
        _ => s.agtErrStartFailed(who),
      },
      'not_named' => s.agtErrNotNamed(who),
      'model_failed' => s.agtErrModelFailed(who),
      'not_delivered' => s.agtErrNotDelivered(who),
      _ => null,
    };
  }

  /// An `exit` that is no failure: the agent finished (code 0) or the
  /// server stopped it (no code, nothing more to say than that, §10.24).
  static bool normalEnd(AgentTimelineItem item) =>
      item is AgentNoticeItem &&
      item.kind == AgentNoticeKind.exit &&
      (item.code == null || item.code == 0) &&
      (item.text.isEmpty || _stoppedByServer.hasMatch(item.text));

  String notice(AgentNoticeItem item, {String agent = ''}) =>
      switch (item.kind) {
        AgentNoticeKind.signedOut => signedOut(item.login),
        AgentNoticeKind.noChatMode => noChatMode,
        AgentNoticeKind.resumeFailed => _withCode(s.agtResumeFailed, item.code),
        AgentNoticeKind.modeUnsupported => _withCode(
          s.agtModeUnsupported,
          item.code,
        ),
        AgentNoticeKind.startRefused => _withCode(s.agtStartRefused, item.code),
        AgentNoticeKind.tooLong => s.agtAnswerTooLong,
        // A numbered error is said in the app's language; the rest is the
        // plugin's own sentence.
        AgentNoticeKind.sessionError =>
          sessionError(item, agent) ??
              (item.code == null ? item.text : s.agtAgentError('${item.code}')),
        AgentNoticeKind.turnError => turnError(item.text),
        AgentNoticeKind.interrupted => interrupted,
        AgentNoticeKind.status => _pluginStatus(item.text),
        // «<agent> was stopped.» adds nothing to the translated line.
        AgentNoticeKind.exit =>
          item.text.isEmpty || _stoppedByServer.hasMatch(item.text)
              ? sessionEnded
              : '$sessionEnded: ${item.text}',
        AgentNoticeKind.approvalExpired => approvalExpired,
      };
}
