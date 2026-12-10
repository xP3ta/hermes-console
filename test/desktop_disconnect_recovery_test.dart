import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Transitive via flutter_test; not added to pubspec to keep the lockfile.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:hermes_android/core/models/bot_mention.dart';
import 'package:hermes_android/core/models/desktop_active_session.dart';
import 'package:hermes_android/core/models/activity_snapshot.dart';
import 'package:hermes_android/core/models/agent_task_list.dart';
import 'package:hermes_android/core/models/desktop_compression_outcome.dart';
import 'package:hermes_android/core/models/desktop_session_snapshot.dart';
import 'package:hermes_android/core/services/desktop_gateway_capabilities.dart';
import 'package:hermes_android/core/services/compression_restore_store.dart';
import 'package:hermes_android/core/services/active_chat_service.dart';
import 'package:hermes_android/core/models/prepared_turn.dart';
import 'package:hermes_android/core/models/subagent_activity.dart';

import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/notifications/bot_face_bitmap.dart';
import 'package:hermes_android/core/services/notifications/notification_service.dart';
import 'package:hermes_android/core/services/notifications/rich_notifications.dart';
import 'package:hermes_android/core/services/connection_status.dart';
import 'package:hermes_android/core/services/recovery_proof.dart';
import 'package:hermes_android/core/services/replay_coordinator.dart';
import 'package:hermes_android/core/services/session_reconciler.dart';
import 'package:hermes_android/core/services/session_turn_registry.dart';
import 'package:hermes_android/core/services/tui_gateway_client.dart';
import 'package:hermes_android/core/services/turn_keepalive_hold.dart';
import 'package:hermes_android/core/services/turn_outbox_store.dart';
import 'package:hermes_android/core/utils/chat_turn.dart';

import 'support/remove_test_dir.dart';

import 'support/in_memory_compression_restore_storage.dart';
import 'support/test_api_client.dart';
import 'support/qrc_fake_gateway_socket.dart';

class _DroppingDesktopGateway implements HermesDesktopGateway {
  _DroppingDesktopGateway({this.canonicalStoredId});

  final _events = StreamController<TuiGatewayEvent>.broadcast();
  final String? canonicalStoredId;
  bool _connected = false;
  int connectCalls = 0;
  int resumeCalls = 0;
  int submitCalls = 0;
  int interruptCalls = 0;
  int hangingInterruptsRemaining = 0;
  int interruptErrorsRemaining = 0;
  Object? interruptError;
  Object? resumeSessionError;
  final List<String> interruptedRuntimeIds = [];
  final List<String> submittedRuntimeIds = [];
  final List<String> resumedStoredIds = [];

  @override
  Stream<TuiGatewayEvent> get events => _events.stream;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect() async {
    connectCalls++;
    _connected = true;
  }

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    if (resumeSessionError case final error?) throw error;
    resumeCalls++;
    resumedStoredIds.add(storedSessionId);
    return DesktopSessionBinding(
      runtimeSessionId: 'runtime-$resumeCalls',
      storedSessionId: canonicalStoredId ?? storedSessionId,
      created: false,
    );
  }

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) async {
    submitCalls++;
    submittedRuntimeIds.add(runtimeSessionId);
  }

  void drop() {
    _connected = false;
    _events.addError(StateError('socket dropped'));
  }

  void failWith(Object error) {
    _connected = false;
    _events.addError(error);
  }

  /// The event stream reports a loss while the socket itself stays open
  /// (e.g. the silent-fanout watchdog): `connect()` is then a no-op.
  void loseStreamKeepingSocket() {
    _events.addError(
      const TuiGatewayRpcError(
        'gateway.transport',
        'Hermes Desktop connection lost',
        failureKind: TuiGatewayRpcFailureKind.connectionLost,
      ),
    );
  }

  void emit(
    String type, {
    String? sessionId,
    Map<String, dynamic> payload = const {},
  }) {
    _events.add(
      TuiGatewayEvent(
        type: type,
        sessionId: sessionId ?? 'runtime-$resumeCalls',
        payload: payload,
      ),
    );
  }

  @override
  Future<void> close() async {
    _connected = false;
    await _events.close();
  }

  @override
  Future<void> interrupt(String runtimeSessionId) async {
    interruptCalls++;
    interruptedRuntimeIds.add(runtimeSessionId);
    if (hangingInterruptsRemaining > 0) {
      hangingInterruptsRemaining--;
      await Completer<void>().future;
    }
    if (interruptErrorsRemaining > 0) {
      interruptErrorsRemaining--;
      throw interruptError ?? StateError('interrupt failed');
    }
  }

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) async {}

  @override
  Future<void> steer(String runtimeSessionId, String text) async {}
}

class _BackgroundRecoveryGateway extends _LifecycleRecoverableGateway
    implements HermesDesktopLifecycleGateway {
  int parks = 0;

  @override
  Future<void> disconnectIdle() async {
    parks++;
    _connected = false;
  }
}

class _NativeHistoryRecoveryGateway extends _LifecycleRecoverableGateway
    implements HermesDesktopSessionHistoryGateway {
  final historyRequests = <({String sessionId, String? profile})>[];

  @override
  Future<SessionMessagesPage> sessionHistory({
    required String sessionId,
    String? profile,
  }) async {
    historyRequests.add((sessionId: sessionId, profile: profile));
    return SessionMessagesPage.fromRaw(
      rawMessages: const [],
      pagination: null,
      paginationProvided: false,
    );
  }
}

class _QueueAuthorizedDroppingGateway extends _DroppingDesktopGateway
    implements HermesDesktopSessionActivityGateway {
  int listActiveCalls = 0;

  @override
  DesktopGatewayCapabilityState capabilityState(
    DesktopGatewayCapability capability,
  ) => DesktopGatewayCapabilityState.supported;

  @override
  Future<DesktopSessionSnapshot> activateSession(
    String runtimeSessionId, {
    required String storedSessionId,
  }) async => throw StateError('legacy queue recovery must resume its runtime');

  @override
  Future<DesktopActiveSessionList> listActiveSessions({
    String currentRuntimeSessionId = '',
  }) async {
    listActiveCalls += 1;
    return const DesktopActiveSessionList();
  }
}

class _RecoverableDesktopGateway extends _DroppingDesktopGateway
    implements
        HermesDesktopIdempotentGateway,
        HermesDesktopTypedRecoveryGateway {
  final ReplayCoordinator _recovery = ReplayCoordinator();
  final Object _recoveryChannel = Object();
  bool invalidateRecoveryAfterValidation = false;
  Completer<void>? recoveryConnectGate;
  Completer<void>? recoveryResumeGate;
  Completer<void>? recoveryStatusGate;
  final recoveryResumeStarted = Completer<void>();
  DesktopTurnState recoveredState = DesktopTurnState.running;
  bool recoveredKnown = true;
  String? recoveredClientTurnId;
  int recoveryConnectFailuresRemaining = 0;
  Object? recoveryConnectError;
  int statusCalls = 0;
  final idempotentSubmissions = <({String clientTurnId, String text})>[];

  void invalidateRecoveryAuthority() => _recovery.rotateEpoch();

  @override
  RecoveryProof recoveryProofForSnapshot(
    DesktopSessionSnapshot snapshot, {
    required String connectionId,
    required String profile,
    required int bindGeneration,
    required int sessionGeneration,
    required int turnGeneration,
    required Set<RecoveryDomain> coverage,
    int? postSnapshotSequence,
  }) {
    _recovery.quarantine(snapshot.runtimeSessionId);
    return _recovery.mintRecoveryProof(
      connectionId: connectionId,
      durableSessionId: snapshot.storedSessionId,
      runtimeSessionId: snapshot.runtimeSessionId,
      profile: profile,
      socketGeneration: 1,
      channel: _recoveryChannel,
      bindGeneration: bindGeneration,
      sessionGeneration: sessionGeneration,
      turnGeneration: turnGeneration,
      replayEpoch: null,
      created: snapshot.created,
      durableIdentityExplicit: snapshot.storedSessionIdentityExplicit,
      identityAliasesConsistent: snapshot.identityAliasesConsistent,
      coverage: RecoveryDomain.values.toSet(),
      postSnapshotSequence: 1,
    );
  }

  @override
  bool validateRecovery(RecoveryProof proof) {
    final valid = _recovery.canCommitRecovery(
      proof,
      socketGeneration: 1,
      channel: _recoveryChannel,
      replayEpoch: null,
    );
    if (valid && invalidateRecoveryAfterValidation) _recovery.rotateEpoch();
    return valid;
  }

  @override
  bool commitRecovery(RecoveryProof proof) => _recovery.commitRecovery(
    proof,
    socketGeneration: 1,
    channel: _recoveryChannel,
    replayEpoch: null,
  );

  @override
  bool recoveryAuthorityStillCurrent(RecoveryProof proof) =>
      _recovery.isRecoveryAuthorityCurrent(
        proof,
        socketGeneration: 1,
        channel: _recoveryChannel,
        replayEpoch: null,
      );

  @override
  Future<void> connect() async {
    await super.connect();
    if (connectCalls > 1) {
      await recoveryConnectGate?.future;
      if (recoveryConnectError case final error?) throw error;
      if (recoveryConnectFailuresRemaining > 0) {
        recoveryConnectFailuresRemaining--;
        _connected = false;
        throw StateError('coverage unavailable');
      }
    }
  }

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    if (resumeCalls > 0) {
      if (!recoveryResumeStarted.isCompleted) {
        recoveryResumeStarted.complete();
      }
      await recoveryResumeGate?.future;
    }
    return super.resumeSession(
      storedSessionId,
      profile: profile,
      seedMessages: seedMessages,
      model: model,
    );
  }

  @override
  Future<DesktopTurnAck> submitPromptIdempotent(
    String runtimeSessionId,
    String text,
    String clientTurnId,
  ) async {
    submitCalls++;
    idempotentSubmissions.add((clientTurnId: clientTurnId, text: text));
    submittedRuntimeIds.add(runtimeSessionId);
    return DesktopTurnAck(
      accepted: true,
      clientTurnId: clientTurnId,
      serverTurnId: 'server-turn',
      state: DesktopTurnState.running,
      duplicate: false,
    );
  }

  @override
  Future<DesktopTurnStatus> getTurnStatus(
    String sessionId,
    String clientTurnId,
  ) async {
    statusCalls++;
    await recoveryStatusGate?.future;
    return DesktopTurnStatus(
      known: recoveredKnown,
      clientTurnId: recoveredClientTurnId ?? clientTurnId,
      serverTurnId: 'server-turn',
      state: recoveredKnown ? recoveredState : null,
    );
  }
}

/// Solo el resume DE RECUPERACIÓN falla (una vez) con el preflight local;
/// las llamadas del flujo normal del turno usan el comportamiento base.
class _PreflightDenialRecoveryGateway extends _LifecycleRecoverableGateway {
  int recoveryResumeCalls = 0;

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) {
    recoveryResumeCalls++;
    if (recoveryResumeCalls == 1) {
      return Future.error(
        const TuiGatewayRpcError(
          'session.resume',
          'Hermes Agent cannot safely accept this message',
          origin: CompressionFailureOrigin.localPreflight,
        ),
      );
    }
    return super.resumeExistingForRecovery(storedSessionId, profile: profile);
  }
}

class _PermanentCapabilityDenialRecoveryGateway
    extends _LifecycleRecoverableGateway {
  int recoveryResumeCalls = 0;

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) {
    recoveryResumeCalls++;
    return Future.error(
      const TuiGatewayRpcError(
        'session.resume',
        'Hermes Agent cannot safely accept this message',
        data: {'reason': 'EXCLUSIVE_SUBMIT_CAPABILITY_DENIED'},
        origin: CompressionFailureOrigin.localPreflight,
      ),
    );
  }
}

class _TypedTransientRecoveryGateway extends _LifecycleRecoverableGateway {
  int recoveryResumeCalls = 0;

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) {
    recoveryResumeCalls++;
    if (recoveryResumeCalls == 1) {
      return Future.error(
        const TuiGatewayRpcError(
          'gateway.capabilities',
          'Hermes Desktop request timed out',
          origin: CompressionFailureOrigin.remoteRpc,
          failureKind: TuiGatewayRpcFailureKind.timeout,
        ),
      );
    }
    return super.resumeExistingForRecovery(storedSessionId, profile: profile);
  }
}

class _LifecycleRecoverableGateway extends _RecoverableDesktopGateway
    implements
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopRecoverySessionLifecycleGateway,
        HermesDesktopRosterBoundRecoveryGateway,
        HermesDesktopTypedRecoveryGateway {
  int resumeExistingCalls = 0;
  int createForFirstSubmitCalls = 0;
  final List<String> resumeExistingStoredIds = [];
  final List<String> committedRecoveryRuntimeIds = [];
  int turnRecoveryCommits = 0;
  int viewerAttachmentCommits = 0;
  bool recoveryCommitSucceeds = true;
  Object? createForFirstSubmitError;
  Completer<DesktopSessionSnapshot>? recoveryExistingGate;
  Object? resumeExistingError;
  int? resumeExistingFailuresRemaining;
  final List<Future<DesktopSessionSnapshot>> scriptedResumeExisting = [];
  final List<Object> scriptedRecoveryResults = [];
  DesktopSessionSnapshot? initialSnapshot;
  DesktopSessionSnapshot? recoverySnapshot;
  final List<({String runtimeId, String text})> steers = [];

  /// A resume that fails with `connectionLost` means the socket went down
  /// (REVISION-4 A: the chat reads the socket, not the error, to say
  /// «reconnecting»); the fake mirrors that.
  void _dropOnConnectionLost(Object error) {
    if (error is TuiGatewayRpcError &&
        error.failureKind == TuiGatewayRpcFailureKind.connectionLost) {
      _connected = false;
    }
  }

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) async {
    resumeExistingCalls++;
    resumeExistingStoredIds.add(storedSessionId);
    if (scriptedResumeExisting.isNotEmpty) {
      return scriptedResumeExisting.removeAt(0);
    }
    if (resumeExistingError case final error?) {
      final remaining = resumeExistingFailuresRemaining;
      if (remaining != null) {
        resumeExistingFailuresRemaining = remaining - 1;
        if (remaining <= 1) resumeExistingError = null;
      }
      _dropOnConnectionLost(error);
      throw error;
    }
    return initialSnapshot ??
        DesktopSessionBinding(
          runtimeSessionId: 'runtime-existing-$resumeExistingCalls',
          storedSessionId: storedSessionId,
          created: false,
        );
  }

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    createForFirstSubmitCalls++;
    if (createForFirstSubmitError case final error?) throw error;
    return const DesktopSessionBinding(
      runtimeSessionId: 'runtime-created-unexpectedly',
      storedSessionId: 'stored-created-unexpectedly',
      created: true,
    );
  }

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) {
    resumeExistingCalls++;
    resumeExistingStoredIds.add(storedSessionId);
    if (scriptedRecoveryResults.isNotEmpty) {
      final result = scriptedRecoveryResults.removeAt(0);
      return result is DesktopSessionSnapshot
          ? Future.value(result)
          : Future.error(result);
    }
    if (scriptedResumeExisting.isNotEmpty) {
      return scriptedResumeExisting.removeAt(0);
    }
    if (resumeExistingError case final error?) {
      final remaining = resumeExistingFailuresRemaining;
      if (remaining != null) {
        resumeExistingFailuresRemaining = remaining - 1;
        if (remaining <= 1) resumeExistingError = null;
      }
      _dropOnConnectionLost(error);
      return Future.error(error);
    }
    return recoveryExistingGate?.future ??
        Future.value(
          recoverySnapshot ??
              DesktopSessionBinding(
                runtimeSessionId: 'runtime-recovery-$resumeExistingCalls',
                storedSessionId: storedSessionId,
                created: false,
              ),
        );
  }

  @override
  Future<DesktopRosterBoundRecovery> resumeAdvertisedExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) async {
    await connect();
    DesktopActiveSession? advertised;
    if (this is HermesDesktopSessionActivityGateway) {
      final activity = this as HermesDesktopSessionActivityGateway;
      final roster = await activity.listActiveSessions();
      final matches = roster.sessions
          .where((row) => row.storedSessionId == storedSessionId)
          .toList(growable: false);
      if (roster.hasMalformedRows || matches.length != 1) {
        throw const TuiGatewayRpcError(
          'session.active_list',
          'test roster did not prove one owner',
        );
      }
      advertised = matches.single;
    }
    final snapshot = await resumeExistingForRecovery(
      storedSessionId,
      profile: profile,
    );
    if (advertised != null &&
        advertised.runtimeSessionId != snapshot.runtimeSessionId) {
      throw const TuiGatewayRpcError(
        'session.resume',
        'test resume escaped the roster proof',
      );
    }
    return DesktopRosterBoundRecovery.forTesting(snapshot, this);
  }

  bool _consumeRosterBoundRecovery(DesktopRosterBoundRecovery recovery) {
    if (!recoveryCommitSucceeds) return false;
    committedRecoveryRuntimeIds.add(recovery.snapshot.runtimeSessionId);
    return true;
  }

  @override
  bool consumeRosterBoundRecovery(DesktopRosterBoundRecovery recovery) {
    turnRecoveryCommits += 1;
    return _consumeRosterBoundRecovery(recovery);
  }

  @override
  bool consumeRosterBoundViewerAttachment(DesktopRosterBoundRecovery recovery) {
    viewerAttachmentCommits += 1;
    return _consumeRosterBoundRecovery(recovery);
  }

  @override
  void commitRecoveryRuntime(String runtimeSessionId) {}

  @override
  bool validateRecovery(RecoveryProof proof) {
    final valid = super.validateRecovery(proof);
    if (valid && !recoveryCommitSucceeds) {
      _recovery.rotateEpoch();
    }
    return valid;
  }

  @override
  bool commitRecovery(RecoveryProof proof) {
    final committed = super.commitRecovery(proof);
    if (committed) committedRecoveryRuntimeIds.add(proof.runtimeSessionId);
    return committed;
  }

  @override
  Future<void> steer(String runtimeSessionId, String text) async {
    steers.add((runtimeId: runtimeSessionId, text: text));
  }
}

class _NonIdempotentLifecycleGateway extends _DroppingDesktopGateway
    implements
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopRecoverySessionLifecycleGateway,
        HermesDesktopRosterBoundRecoveryGateway,
        HermesDesktopTypedRecoveryGateway {
  _NonIdempotentLifecycleGateway(String storedSessionId)
    : super(canonicalStoredId: storedSessionId);

  final ReplayCoordinator _recovery = ReplayCoordinator();
  final Object _recoveryChannel = Object();
  int createForFirstSubmitCalls = 0;
  int resumeExistingCalls = 0;
  int rosterResumeCalls = 0;
  int recoveryCommits = 0;
  int restoredFailuresRemaining = 0;
  bool networkAvailable = true;
  DesktopSessionSnapshot? recoverySnapshot;
  final List<String> resumeExistingStoredIds = [];

  @override
  Future<void> connect() async {
    await super.connect();
    if (connectCalls <= 1) return;
    if (!networkAvailable || restoredFailuresRemaining > 0) {
      if (networkAvailable) restoredFailuresRemaining -= 1;
      _connected = false;
      throw const DashboardWebSocketAuthException(
        DashboardWebSocketAuthFailureCode.unavailable,
        cause: DashboardWebSocketAuthFailureCause.transport,
      );
    }
  }

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) async {
    createForFirstSubmitCalls += 1;
    return DesktopSessionBinding(
      runtimeSessionId: 'runtime-initial-$canonicalStoredId',
      storedSessionId: canonicalStoredId!,
      created: true,
    );
  }

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) => resumeExistingForRecovery(storedSessionId, profile: profile);

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) async {
    resumeExistingCalls += 1;
    resumeExistingStoredIds.add(storedSessionId);
    return recoverySnapshot ??
        DesktopSessionBinding(
          runtimeSessionId: 'runtime-recovered-$resumeExistingCalls',
          storedSessionId: canonicalStoredId!,
          created: false,
        );
  }

  @override
  Future<DesktopRosterBoundRecovery> resumeAdvertisedExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) async {
    rosterResumeCalls += 1;
    final snapshot = recoverySnapshot;
    if (snapshot == null || !snapshot.running) {
      throw const TuiGatewayRpcError(
        'session.active_list',
        'test roster has no active owner',
      );
    }
    resumeExistingCalls += 1;
    resumeExistingStoredIds.add(storedSessionId);
    return DesktopRosterBoundRecovery.forTesting(snapshot, this);
  }

  @override
  bool consumeRosterBoundRecovery(DesktopRosterBoundRecovery recovery) {
    recoveryCommits += 1;
    return true;
  }

  @override
  bool consumeRosterBoundViewerAttachment(
    DesktopRosterBoundRecovery recovery,
  ) => false;

  @override
  RecoveryProof recoveryProofForSnapshot(
    DesktopSessionSnapshot snapshot, {
    required String connectionId,
    required String profile,
    required int bindGeneration,
    required int sessionGeneration,
    required int turnGeneration,
    required Set<RecoveryDomain> coverage,
    int? postSnapshotSequence,
  }) {
    _recovery.quarantine(snapshot.runtimeSessionId);
    return _recovery.mintRecoveryProof(
      connectionId: connectionId,
      durableSessionId: snapshot.storedSessionId,
      runtimeSessionId: snapshot.runtimeSessionId,
      profile: profile,
      socketGeneration: 1,
      channel: _recoveryChannel,
      bindGeneration: bindGeneration,
      sessionGeneration: sessionGeneration,
      turnGeneration: turnGeneration,
      replayEpoch: null,
      created: snapshot.created,
      durableIdentityExplicit: snapshot.storedSessionIdentityExplicit,
      identityAliasesConsistent: snapshot.identityAliasesConsistent,
      coverage: coverage,
      postSnapshotSequence: 1,
    );
  }

  @override
  bool validateRecovery(RecoveryProof proof) => _recovery.canCommitRecovery(
    proof,
    socketGeneration: 1,
    channel: _recoveryChannel,
    replayEpoch: null,
  );

  @override
  bool commitRecovery(RecoveryProof proof) {
    final committed = _recovery.commitRecovery(
      proof,
      socketGeneration: 1,
      channel: _recoveryChannel,
      replayEpoch: null,
    );
    if (committed) recoveryCommits += 1;
    return committed;
  }

  @override
  bool recoveryAuthorityStillCurrent(RecoveryProof proof) =>
      _recovery.isRecoveryAuthorityCurrent(
        proof,
        socketGeneration: 1,
        channel: _recoveryChannel,
        replayEpoch: null,
      );

  @override
  void commitRecoveryRuntime(String runtimeSessionId) {}
}

class _ActivityLifecycleRecoverableGateway extends _LifecycleRecoverableGateway
    implements HermesDesktopSessionActivityGateway {
  int activateCalls = 0;
  int listActiveSessionsCalls = 0;
  String? initialAdvertisedStoredSessionId;
  String? initialAdvertisedRuntimeSessionId;
  String? recoveryAdvertisedStoredSessionId;
  String? recoveryAdvertisedRuntimeSessionId;
  DesktopActiveSessionList? activeListOverride;
  Object? activeListError;

  @override
  DesktopGatewayCapabilityState capabilityState(
    DesktopGatewayCapability capability,
  ) => DesktopGatewayCapabilityState.supported;

  @override
  Future<DesktopSessionSnapshot> activateSession(
    String runtimeSessionId, {
    required String storedSessionId,
  }) async {
    activateCalls += 1;
    final snapshot = initialSnapshot;
    if (snapshot == null ||
        snapshot.runtimeSessionId != runtimeSessionId ||
        snapshot.storedSessionId != storedSessionId) {
      throw StateError(
        'activation must match the initially advertised runtime',
      );
    }
    return snapshot;
  }

  @override
  Future<DesktopRosterBoundRecovery> resumeAdvertisedExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) async {
    await connect();
    listActiveSessionsCalls += 1;
    final advertisedStoredId = recoveryAdvertisedStoredSessionId;
    final advertisedRuntimeId = recoveryAdvertisedRuntimeSessionId;
    if (advertisedStoredId != storedSessionId || advertisedRuntimeId == null) {
      throw const TuiGatewayRpcError(
        'session.active_list',
        'test recovery roster did not prove one owner',
      );
    }
    final snapshot = await resumeExistingForRecovery(
      storedSessionId,
      profile: profile,
    );
    if (snapshot.runtimeSessionId != advertisedRuntimeId) {
      throw const TuiGatewayRpcError(
        'session.resume',
        'test resume escaped the recovery roster proof',
      );
    }
    return DesktopRosterBoundRecovery.forTesting(snapshot, this);
  }

  @override
  Future<DesktopActiveSessionList> listActiveSessions({
    String currentRuntimeSessionId = '',
  }) async {
    listActiveSessionsCalls += 1;
    final error = activeListError;
    if (error != null) throw error;
    final override = activeListOverride;
    if (override != null) return override;
    final storedId = initialAdvertisedStoredSessionId;
    if (storedId == null) return const DesktopActiveSessionList();
    final runtimeId = initialAdvertisedRuntimeSessionId;
    if (runtimeId == null) return const DesktopActiveSessionList();
    return DesktopActiveSessionList(
      sessions: [
        DesktopActiveSession(
          runtimeSessionId: runtimeId,
          storedSessionId: storedId,
        ),
      ],
    );
  }
}

/// REVISION-4 E: `prompt.submit` was sent and never acknowledged.
class _UnackedSubmitGateway extends _ActivityLifecycleRecoverableGateway {
  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) {
    submitCalls++;
    submittedRuntimeIds.add(runtimeSessionId);
    return Completer<void>().future;
  }
}

class _TicketSocketOutageFixture {
  late final HttpServer server;
  final sockets = <WebSocket>{};
  final issuedTickets = <String>[];
  final upgradeTickets = <String>[];
  int ticketRequests = 0;
  int upgradeRequests = 0;
  int ticketFailuresRemaining = 0;
  int upgradeFailuresRemaining = 0;

  Future<http.Response> dashboardRequest(http.Request request) async {
    ticketRequests += 1;
    if (ticketFailuresRemaining > 0) {
      ticketFailuresRemaining -= 1;
      throw const SocketException('ticket endpoint unavailable');
    }
    final ticket = 'ticket-$ticketRequests';
    issuedTickets.add(ticket);
    return http.Response(jsonEncode({'ticket': ticket}), 200);
  }

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      upgradeRequests += 1;
      upgradeTickets.add(request.uri.queryParameters['ticket'] ?? '');
      if (upgradeFailuresRemaining > 0) {
        upgradeFailuresRemaining -= 1;
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.done.whenComplete(() => sockets.remove(socket));
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'network-recovery-epoch'},
          },
        }),
      );
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        if (socket.readyState != WebSocket.open) break;
        try {
          socket.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': frame['id'],
              'result': frame['method'] == 'gateway.capabilities'
                  ? <String, dynamic>{'per_session_exclusive_submit': true}
                  : <String, dynamic>{},
            }),
          );
        } on StateError {
          break;
        }
      }
    });
  }

  Future<void> dropSockets() async {
    for (final socket in sockets.toList(growable: false)) {
      await socket.close(WebSocketStatus.goingAway, 'network unavailable');
    }
  }

  Future<void> close() async {
    await dropSockets();
    await server.close(force: true);
  }
}

class _MultiClientOutageFixture {
  late final HttpServer server;
  final sockets = <WebSocket>{};
  final issuedTickets = <String>[];
  final acceptedTickets = <String>[];
  final resumeSessionIds = <String>[];
  final rpcMethods = <String>[];
  final firstResume = Completer<void>();
  bool networkAvailable = true;
  bool turnCompleted = false;
  int restoredTicketFailuresRemaining = 0;
  int loginRequests = 0;
  int ticketRequests = 0;
  int promptSubmissions = 0;

  static const storedSessionId = 'durable-network-session';
  static const initialRuntimeSessionId = 'runtime-before-outage';
  static const recoveredRuntimeSessionId = 'runtime-after-outage';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handleRequest);
  }

  Future<http.Response> dashboardRequest(http.Request request) async {
    if (request.url.path == '/auth/password-login') {
      loginRequests += 1;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return http.Response(
        '{}',
        HttpStatus.ok,
        headers: {
          HttpHeaders.setCookieHeader:
              'hermes_session_at=fixture-session; Path=/',
        },
      );
    }
    if (request.url.path == '/api/auth/ws-ticket') {
      ticketRequests += 1;
      if (!networkAvailable || restoredTicketFailuresRemaining > 0) {
        if (networkAvailable) restoredTicketFailuresRemaining -= 1;
        return http.Response('', HttpStatus.serviceUnavailable);
      }
      final ticket = 'ticket-$ticketRequests';
      issuedTickets.add(ticket);
      return http.Response(jsonEncode({'ticket': ticket}), HttpStatus.ok);
    }
    return http.Response('', HttpStatus.notFound);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (request.uri.path == '/api/ws') {
      final ticket = request.uri.queryParameters['ticket'] ?? '';
      if (!issuedTickets.remove(ticket)) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      acceptedTickets.add(ticket);
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.done.whenComplete(() => sockets.remove(socket));
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'multi-client-recovery'},
          },
        }),
      );
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        final method = frame['method']?.toString() ?? '';
        final params = frame['params'] is Map
            ? Map<String, dynamic>.from(frame['params'] as Map)
            : <String, dynamic>{};
        rpcMethods.add(method);
        final result = switch (method) {
          'gateway.capabilities' => <String, dynamic>{
            'per_session_exclusive_submit': true,
          },
          'session.create' => <String, dynamic>{
            'session_id': initialRuntimeSessionId,
            'stored_session_id': storedSessionId,
            'messages': <dynamic>[],
            'running': false,
            'status': 'idle',
          },
          'prompt.submit' => _promptSubmitResult(params),
          'session.resume' => _resumeResult(params),
          'turn.status' => <String, dynamic>{
            'known': true,
            'client_turn_id': params['client_turn_id'],
            'server_turn_id': 'server-turn-network',
            'state': turnCompleted ? 'terminal' : 'running',
          },
          _ => <String, dynamic>{},
        };
        if (socket.readyState != WebSocket.open) break;
        try {
          socket.add(
            jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}),
          );
        } on StateError {
          break;
        }
      }
      return;
    }
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  Map<String, dynamic> _promptSubmitResult(Map<String, dynamic> params) {
    promptSubmissions += 1;
    return {
      'accepted': true,
      'client_turn_id': params['client_turn_id'],
      'server_turn_id': 'server-turn-network',
      'state': 'running',
      'duplicate': false,
    };
  }

  Map<String, dynamic> _resumeResult(Map<String, dynamic> params) {
    resumeSessionIds.add(params['session_id']?.toString() ?? '');
    if (!firstResume.isCompleted) firstResume.complete();
    return {
      'session_id': recoveredRuntimeSessionId,
      'stored_session_id': storedSessionId,
      'messages_omitted': true,
      'running': !turnCompleted,
      'status': turnCompleted ? 'completed' : 'running',
    };
  }

  DashboardClient dashboardClient() => DashboardClient(
    host: '127.0.0.1',
    port: server.port,
    basicUser: 'fixture-user',
    basicPass: 'fixture-password',
    httpClientOverride: MockClient(dashboardRequest),
  );

  Future<void> dropSockets() async {
    for (final socket in sockets.toList(growable: false)) {
      await socket.close(WebSocketStatus.goingAway, 'network unavailable');
    }
  }

  Future<void> close() async {
    await dropSockets();
    await server.close(force: true);
  }
}

class _RealTransportRecoverableGateway extends _RecoverableDesktopGateway {
  _RealTransportRecoverableGateway(this.transport);

  final TuiGatewayClient transport;

  @override
  Stream<TuiGatewayEvent> get events => transport.events;

  @override
  bool get isConnected => transport.isConnected;

  @override
  Future<void> connect() async {
    connectCalls += 1;
    await transport.connect();
    _connected = true;
  }

  @override
  Future<void> close() async {
    await transport.close();
    await super.close();
  }
}

class _StaticTicketDashboardClient extends DashboardClient {
  _StaticTicketDashboardClient()
    : super(host: '127.0.0.1', port: 1, manualToken: 'unused');

  /// Ticket requests that arrived.
  int tickets = 0;

  @override
  Future<DashboardWebSocketAuth> webSocketAuth() async {
    tickets += 1;
    return const DashboardWebSocketAuth(
      queryName: 'ticket',
      credential: 'ticket-qa',
    );
  }
}

class _CountingRealLifecycleGateway
    implements
        HermesDesktopGateway,
        HermesDesktopSessionLifecycleGateway,
        HermesDesktopRecoverySessionLifecycleGateway,
        HermesDesktopRosterBoundRecoveryGateway,
        HermesDesktopTypedRecoveryGateway {
  _CountingRealLifecycleGateway(this.delegate);

  final TuiGatewayClient delegate;
  int connectCalls = 0;
  int resumeExistingCalls = 0;
  int createCalls = 0;
  int legacyResumeCalls = 0;
  int submitCalls = 0;
  int interruptCalls = 0;
  int steerCalls = 0;
  int approvalCalls = 0;
  final List<String> committedRuntimeIds = [];

  @override
  Stream<TuiGatewayEvent> get events => delegate.events;

  @override
  bool get isConnected => delegate.isConnected;

  @override
  Future<void> connect() {
    connectCalls += 1;
    return delegate.connect();
  }

  @override
  Future<DesktopSessionBinding> resumeSession(
    String storedSessionId, {
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) {
    legacyResumeCalls += 1;
    return delegate.resumeSession(
      storedSessionId,
      profile: profile,
      seedMessages: seedMessages,
      model: model,
    );
  }

  @override
  Future<DesktopSessionSnapshot> resumeExisting(
    String storedSessionId, {
    String profile = '',
    bool omitMessages = false,
    bool deferHistory = false,
  }) {
    resumeExistingCalls += 1;
    return delegate.resumeExisting(
      storedSessionId,
      profile: profile,
      omitMessages: omitMessages,
      deferHistory: deferHistory,
    );
  }

  @override
  Future<DesktopSessionSnapshot> resumeExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) {
    resumeExistingCalls += 1;
    return delegate.resumeExistingForRecovery(
      storedSessionId,
      profile: profile,
    );
  }

  @override
  Future<DesktopRosterBoundRecovery> resumeAdvertisedExistingForRecovery(
    String storedSessionId, {
    String profile = '',
  }) async {
    await connect();
    resumeExistingCalls += 1;
    return delegate.resumeAdvertisedExistingForRecovery(
      storedSessionId,
      profile: profile,
    );
  }

  @override
  bool consumeRosterBoundRecovery(DesktopRosterBoundRecovery recovery) =>
      delegate.consumeRosterBoundRecovery(recovery);

  @override
  bool consumeRosterBoundViewerAttachment(
    DesktopRosterBoundRecovery recovery,
  ) => delegate.consumeRosterBoundViewerAttachment(recovery);

  @override
  Future<DesktopSessionSnapshot> createForFirstSubmit({
    String profile = '',
    List<Map<String, dynamic>> seedMessages = const [],
    String model = '',
  }) {
    createCalls += 1;
    return delegate.createForFirstSubmit(
      profile: profile,
      seedMessages: seedMessages,
      model: model,
    );
  }

  @override
  void commitRecoveryRuntime(String runtimeSessionId) {
    delegate.commitRecoveryRuntime(runtimeSessionId);
  }

  @override
  RecoveryProof recoveryProofForSnapshot(
    DesktopSessionSnapshot snapshot, {
    required String connectionId,
    required String profile,
    required int bindGeneration,
    required int sessionGeneration,
    required int turnGeneration,
    required Set<RecoveryDomain> coverage,
    int? postSnapshotSequence,
  }) => delegate.recoveryProofForSnapshot(
    snapshot,
    connectionId: connectionId,
    profile: profile,
    bindGeneration: bindGeneration,
    sessionGeneration: sessionGeneration,
    turnGeneration: turnGeneration,
    coverage: coverage,
    postSnapshotSequence: postSnapshotSequence,
  );

  @override
  bool validateRecovery(RecoveryProof proof) =>
      delegate.validateRecovery(proof);

  @override
  bool commitRecovery(RecoveryProof proof) {
    final committed = delegate.commitRecovery(proof);
    if (committed) committedRuntimeIds.add(proof.runtimeSessionId);
    return committed;
  }

  @override
  bool recoveryAuthorityStillCurrent(RecoveryProof proof) =>
      delegate.recoveryAuthorityStillCurrent(proof);

  @override
  Future<void> submitPrompt(String runtimeSessionId, String text) {
    submitCalls += 1;
    return delegate.submitPrompt(runtimeSessionId, text);
  }

  @override
  Future<void> interrupt(String runtimeSessionId) {
    interruptCalls += 1;
    return delegate.interrupt(runtimeSessionId);
  }

  @override
  Future<void> steer(String runtimeSessionId, String text) {
    steerCalls += 1;
    return delegate.steer(runtimeSessionId, text);
  }

  @override
  Future<void> resolveApproval(
    String runtimeSessionId,
    String choice, {
    bool resolveAll = false,
    String? requestId,
  }) {
    approvalCalls += 1;
    return delegate.resolveApproval(
      runtimeSessionId,
      choice,
      resolveAll: resolveAll,
      requestId: requestId,
    );
  }

  @override
  Future<void> close() => delegate.close();
}

class _TicketTransportOnceGateway extends _ActivityLifecycleRecoverableGateway {
  _TicketTransportOnceGateway(this.dashboard, {this.ticketFailureAttempts = 1});

  final DashboardClient dashboard;
  final int ticketFailureAttempts;
  int ticketConnectAttempts = 0;

  @override
  Future<void> connect() async {
    ticketConnectAttempts += 1;
    if (ticketConnectAttempts <= ticketFailureAttempts) {
      await dashboard.mintWsTicket();
    }
    await super.connect();
  }
}

class _RestFallbackApiClient extends ApiClient {
  _RestFallbackApiClient()
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'test-key',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
        profileDashboard: testDashboardClient(
          baseUrl: 'http://127.0.0.1:8642',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
      );
}

class _ControlledApiClient extends ApiClient {
  _ControlledApiClient()
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'test-key',
        profileDashboard: testDashboardClient(baseUrl: 'http://127.0.0.1:8642'),
      );

  final List<Completer<List<Map<String, dynamic>>>> requests = [];
  bool closed = false;

  @override
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    String? profile,
    int? maxJsonChars,
  }) {
    final request = Completer<List<Map<String, dynamic>>>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<SessionMessagesPage> getMessagesPage(
    String sessionId, {
    String? profile,
    int limit = 120,
    int offset = 0,
  }) async => SessionMessagesPage(
    messages: await getMessages(sessionId, profile: profile),
    pagination: null,
  );

  @override
  void close() {
    closed = true;
  }
}

/// API cuyo `getMessages` siempre devuelve un transcript ya completo, para
/// probar la reconciliación tras un corte cuando el servidor sí tiene la
/// respuesta del turno.
class _CompletedTranscriptApi extends ApiClient {
  _CompletedTranscriptApi(this.transcript)
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'test-key',
        profileDashboard: testDashboardClient(baseUrl: 'http://127.0.0.1:8642'),
      );

  final List<Map<String, dynamic>> transcript;
  int calls = 0;

  @override
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    String? profile,
    int? maxJsonChars,
  }) async {
    calls++;
    return transcript;
  }

  @override
  void close() {}
}

class _SingleAuthorizedTranscriptApi extends ApiClient {
  _SingleAuthorizedTranscriptApi(this.transcript)
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: String.fromCharCodes(const [113, 97]),
        profileDashboard: testDashboardClient(baseUrl: 'http://127.0.0.1:8642'),
      );

  final List<Map<String, dynamic>> transcript;
  final firstRead = Completer<void>();
  final redundantRead = Completer<void>();
  int calls = 0;

  @override
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    String? profile,
    int? maxJsonChars,
  }) async {
    calls += 1;
    if (calls == 1) {
      firstRead.complete();
      return transcript;
    }
    if (!redundantRead.isCompleted) redundantRead.complete();
    throw http.ClientException('redundant transcript read must not occur');
  }

  @override
  void close() {}
}

class _ToolThenFinalTranscriptApi extends ApiClient {
  _ToolThenFinalTranscriptApi()
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'test-key',
        profileDashboard: testDashboardClient(baseUrl: 'http://127.0.0.1:8642'),
      );

  final firstRead = Completer<void>();
  final finalReady = Completer<void>();
  int calls = 0;

  @override
  Future<List<Map<String, dynamic>>> getMessages(
    String sessionId, {
    String? profile,
    int? maxJsonChars,
  }) async {
    calls++;
    if (calls == 1) {
      if (!firstRead.isCompleted) firstRead.complete();
      return const [
        {'message_id': 'tool-user', 'role': 'user', 'content': 'usa tool'},
        {
          'message_id': 'tool-call',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {'id': 'call-1', 'name': 'lookup'},
          ],
        },
        {
          'message_id': 'tool-result',
          'role': 'tool',
          'content': 'resultado intermedio',
        },
      ];
    }
    await finalReady.future;
    return const [
      {'message_id': 'tool-user', 'role': 'user', 'content': 'usa tool'},
      {
        'message_id': 'tool-call',
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {'id': 'call-1', 'name': 'lookup'},
        ],
      },
      {
        'message_id': 'tool-result',
        'role': 'tool',
        'content': 'resultado intermedio',
      },
      {
        'message_id': 'tool-final',
        'role': 'assistant',
        'content': 'respuesta final durable',
      },
    ];
  }

  @override
  void close() {}
}

class _PartialTailApi extends ApiClient {
  _PartialTailApi(this.rows)
    : super(
        baseUrl: 'http://127.0.0.1:8642',
        apiKey: 'test-key',
        profileDashboard: testDashboardClient(baseUrl: 'http://127.0.0.1:8642'),
      );

  final List<Map<String, dynamic>> rows;
  final List<int> requestedOffsets = [];

  @override
  Future<SessionMessagesPage> getMessagesPage(
    String sessionId, {
    String? profile,
    int limit = 120,
    int offset = 0,
  }) async {
    requestedOffsets.add(offset);
    return SessionMessagesPage(
      messages: rows,
      pagination: {'limit': limit, 'offset': offset},
    );
  }

  @override
  void close() {}
}

class _GatedOutbox implements TurnOutboxPersistence {
  final acceptedStarted = Completer<void>();
  final runningStarted = Completer<void>();
  final acceptedGate = Completer<void>();
  final runningGate = Completer<void>();

  @override
  Future<void> delete(PreparedTurn turn) async {}

  @override
  Future<void> save(PreparedTurn turn) async {
    if (turn.state == PreparedTurnState.accepted) {
      if (!acceptedStarted.isCompleted) acceptedStarted.complete();
      await acceptedGate.future;
    } else if (turn.state == PreparedTurnState.running) {
      if (!runningStarted.isCompleted) runningStarted.complete();
      await runningGate.future;
    }
  }
}

class _CountingDelivery extends ActiveTurnDelivery {
  _CountingDelivery({required super.prepared, required super.store});

  int markRunningCalls = 0;

  @override
  Future<void> markRunning() {
    markRunningCalls += 1;
    return super.markRunning();
  }
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was not reached before timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Waits until the turn reaches a final pipeline state and returns it.
///
/// There is no wall-clock budget: a slow host only delays the answer, while a
/// wrong final state still fails at once. The state is polled rather than
/// observed through `changes` because an empty transport terminal flips
/// `state` to completed before its change event, which waits for the
/// canonical transcript.
Future<ChatPipelineState> _settledPipelineState(ActiveChat chat) async {
  const settled = {
    ChatPipelineState.completed,
    ChatPipelineState.failed,
    ChatPipelineState.cancelled,
  };
  while (!settled.contains(chat.state)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return chat.state;
}

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: id,
  host: '127.0.0.1',
  port: 8642,
  apiKey: 'test-key',
  kind: InstanceKind.vps,
);

ActiveTurnDelivery _delivery(
  String connectionId,
  TurnOutboxPersistence store,
) => ActiveTurnDelivery(
  prepared: PreparedTurn(
    connectionId: connectionId,
    sessionId: 'session-$connectionId',
    clientTurnId: 'turn-$connectionId',
    createdAtMs: 1,
    updatedAtMs: 1,
    text: 'mensaje',
    attachments: const [],
    model: 'hermes-agent',
    profile: '',
  ),
  store: store,
);

Future<void> _expectRecoveryErrorClassification(
  String id,
  Object error,
) async {
  final gateway = _RecoverableDesktopGateway()..recoveryConnectError = error;
  final chat = _recoverableChat(
    id,
    gateway,
    desktopRecoveryBackoff: const [Duration.zero],
    // Keep this classification test independent of random retry timing.
    desktopRecoveryRandom: () => 1.0,
  );
  try {
    await chat.send(
      fullText: 'clasificar fallo recovery',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery(id, _NoopOutbox()),
    );
    gateway.drop();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(
      chat.state,
      ChatPipelineState.connecting,
    );
    expect(gateway.connectCalls, 2);
    expect(chat.isStreaming, isTrue);
    expect(chat.noActivityHint, isFalse);
    expect(chat.messages.where((row) => row['role'] == 'assistant_error'), isEmpty);
  } finally {
    chat.dispose();
  }
}

ActiveChat _recoverableChat(
  String id,
  HermesDesktopGateway gateway, {
  ApiClient? api,
  Duration terminalReconcileBudget = const Duration(seconds: 4),
  Duration desktopRecoveryAttemptTimeout = const Duration(seconds: 15),
  List<Duration> desktopRecoveryBackoff = const [
    Duration.zero,
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ],
  double Function()? desktopRecoveryRandom,
  List<CancelledTurnTombstone> initialCancelledTurnTombstones = const [],
  Future<void> Function(CancelledTurnTombstone)? onCancelledTurn,
  void Function(ActiveChatEvent)? onEvent,
  StoredSessionMessageLoader? storedMessageLoader,
  bool turnIdempotencySupported = true,
  bool attachDesktopRuntimeOnLoad = false,
  Duration desktopRecoveryConfirmationInterval = Duration.zero,
  int Function()? wallClockMs,
}) => ActiveChat(
  compressionRestoreStore: testCompressionRestoreStore(),
  connection: _connection(id),
  sessionId: 'session-$id',
  sessionTitle: id,
  notifications: null,
  onTerminal: () {},
  api:
      api ??
      testApiClient(
        baseUrl: 'http://127.0.0.1:1',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      ),
  desktopGateway: gateway,
  allowUnownedDesktopSnapshotForTesting: true,
  attachDesktopRuntimeOnLoad: attachDesktopRuntimeOnLoad,
  turnIdempotencyCapability: () async => turnIdempotencySupported,
  terminalReconcileBudget: terminalReconcileBudget,
  desktopRecoveryAttemptTimeout: desktopRecoveryAttemptTimeout,
  desktopRecoveryBackoff: desktopRecoveryBackoff,
  desktopRecoveryConfirmationInterval: desktopRecoveryConfirmationInterval,
  wallClockMs: wallClockMs,
  desktopRecoveryRandom: desktopRecoveryRandom,
  initialCancelledTurnTombstones: initialCancelledTurnTombstones,
  onCancelledTurn: onCancelledTurn,
  onEvent: onEvent,
  storedMessageLoader: storedMessageLoader,
);

ActiveChat _productionAttachChat(
  String id,
  HermesDesktopGateway gateway, {
  ApiClient? api,
  StoredSessionMessageLoader? storedMessageLoader,
  List<Duration> desktopRecoveryBackoff = const [Duration.zero],
  double Function()? desktopRecoveryRandom,
  CompressionRestoreStore? compressionRestoreStore,
}) {
  if (gateway case final _ActivityLifecycleRecoverableGateway activity) {
    final initial = activity.initialSnapshot;
    if (initial != null) {
      activity.initialAdvertisedStoredSessionId ??= initial.storedSessionId;
      activity.initialAdvertisedRuntimeSessionId ??= initial.runtimeSessionId;
    }
    final recovery = activity.recoverySnapshot ?? initial;
    if (recovery != null) {
      activity.recoveryAdvertisedStoredSessionId ??= recovery.storedSessionId;
      activity.recoveryAdvertisedRuntimeSessionId ??= recovery.runtimeSessionId;
    }
  }
  return ActiveChat(
    compressionRestoreStore:
        compressionRestoreStore ?? testCompressionRestoreStore(),
    connection: _connection(id),
    sessionId: 'session-$id',
    sessionTitle: id,
    notifications: null,
    onTerminal: () {},
    api:
        api ??
        testApiClient(
          baseUrl: 'http://127.0.0.1:1',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
    desktopGateway: gateway,
    attachDesktopRuntimeOnLoad: true,
    storedMessageLoader: storedMessageLoader,
    desktopRecoveryBackoff: desktopRecoveryBackoff,
    desktopRecoveryRandom: desktopRecoveryRandom,
  );
}

void _expectNoViewerAttachmentMutations(
  _ActivityLifecycleRecoverableGateway gateway,
  _RestFallbackApiClient api, {
  int expectedActivateCalls = 0,
}) {
  expect(gateway.createForFirstSubmitCalls, 0);
  expect(gateway.submitCalls, 0);
  expect(gateway.activateCalls, expectedActivateCalls);
  expect(gateway.interruptCalls, 0);
  expect(gateway.resumeCalls, 0);
}

// Mirrors `chatConnectionActiveGrace` (connection row, active turn).
const chatConnectionActiveGraceForTest = Duration(seconds: 3);

/// OFFLINE-LATCH: a viewer gateway whose link edges reach the chat, as the
/// real client's do (only a [ConnectionLinkSource] registers the listener).
class _LinkedViewerGateway extends _ActivityLifecycleRecoverableGateway
    implements ConnectionLinkSource {
  final ConnectionSignal linkSignal = ConnectionSignal();

  @override
  ConnectionSignal get linkListenable => linkSignal;

  @override
  bool get isClosed => false;

  @override
  bool get linkAuthRejected => false;

  @override
  DateTime? get linkReconnectAt => null;

  @override
  int get linkReconnectAttempt => 0;

  @override
  bool get linkParked => false;

  @override
  void drop() {
    super.drop();
    linkSignal.notify();
  }

  /// The socket is back by itself, as the real client's own redial brings it.
  void comeBack() {
    _connected = true;
    linkSignal.notify();
  }
}

void main() {
  // Real-socket reconnect scenarios: keep the owner's backoff shape but on a
  // millisecond scale so waits stay within the suite's 2 s polls.
  setUpAll(
    () => GatewayReconnectBackoff.debugBaseOverride = const Duration(
      milliseconds: 20,
    ),
  );
  tearDownAll(() => GatewayReconnectBackoff.debugBaseOverride = null);
  TestWidgetsFlutterBinding.ensureInitialized();

  test('brief picker keeps its stream; sustained background parks once; dispose cancels', () {
    fakeAsync((time) {
      final gateway = _BackgroundRecoveryGateway();
      final chat = _recoverableChat('background-grace', gateway);
      unawaited(chat.send(fullText: 'continue', model: 'hermes-agent', history: const []));
      time.flushMicrotasks();
      final runtime = chat.desktopRuntimeSessionId;
      chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
      time.elapse(const Duration(seconds: 29));
      expect(gateway.parks, 0);
      chat.didChangeAppLifecycleState(AppLifecycleState.resumed);
      time.elapse(const Duration(seconds: 2));
      expect(gateway.isConnected, isTrue);
      expect(chat.desktopRuntimeSessionId, runtime);
      expect(chat.isStreaming, isTrue);
      expect(gateway.parks, 0);
      chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
      chat.didChangeAppLifecycleState(AppLifecycleState.paused);
      time.elapse(chatTransportBackgroundGrace);
      expect(gateway.parks, 1);
      expect(gateway.isConnected, isFalse);
      time.elapse(const Duration(minutes: 1));
      expect(gateway.parks, 1);
      chat.dispose();
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
      final other = _BackgroundRecoveryGateway();
      final disposed = _recoverableChat('dispose-grace', other);
      disposed.didChangeAppLifecycleState(AppLifecycleState.hidden);
      disposed.dispose();
      time.elapse(chatTransportBackgroundGrace);
      time.flushMicrotasks();
      expect(other.parks, 0);
    });
  });

  test('a turn keep-alive hold keeps the chat socket past the grace; the '
      'next round after it lets go parks it', () {
    fakeAsync((time) {
      addTearDown(TurnKeepAliveHold.resetForTesting);
      final gateway = _BackgroundRecoveryGateway();
      final chat = _recoverableChat('keepalive-grace', gateway);
      unawaited(chat.send(fullText: 'continue', model: 'hermes-agent', history: const []));
      time.flushMicrotasks();
      final runtime = chat.desktopRuntimeSessionId;
      TurnKeepAliveHold.held = true;
      chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
      chat.didChangeAppLifecycleState(AppLifecycleState.paused);
      time.elapse(chatTransportBackgroundGrace * 3);
      expect(gateway.parks, 0);
      expect(gateway.isConnected, isTrue);
      expect(chat.desktopRuntimeSessionId, runtime);
      expect(chat.isStreaming, isTrue);
      TurnKeepAliveHold.held = false;
      time.elapse(chatTransportBackgroundGrace);
      expect(gateway.parks, 1);
      expect(gateway.isConnected, isFalse);
      chat.dispose();
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    });
  });

  test('idle resume permits an immediate submit while durable history is pending', () {
    fakeAsync((time) {
      final channels = <QrcFakeChannel>[];
      final client = TuiGatewayClient(_connection('resume-action'),
        dashboard: QrcTickets(), heartbeatInterval: Duration.zero,
        channelFactory: (_, _) {
          final channel = QrcFakeChannel();
          channels.add(channel);
          return channel;
        },
      );
      final history = Completer<List<Map<String, dynamic>>>();
      var reads = 0;
      final chat = _recoverableChat('resume-action', client,
        storedMessageLoader: (_, _) { reads++; return history.future; },
        turnIdempotencySupported: false);
      chat.messagesLoaded = true;
      unawaited(client.connect());
      time.flushMicrotasks();
      chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
      time.elapse(chatTransportBackgroundGrace);
      time.flushMicrotasks();
      expect(client.isConnected, isFalse);
      chat.didChangeAppLifecycleState(AppLifecycleState.resumed);
      time.flushMicrotasks();
      expect(reads, 1);
      expect(history.isCompleted, isFalse);
      Object? failure;
      var sent = false;
      chat.send(fullText: 'send immediately', model: 'hermes-agent', history: const []).then(
        (accepted) => sent = accepted, onError: (Object error) { failure = error; });
      final answered = <Object?>{};
      for (var step = 0; step < 20 && !sent && failure == null; step++) {
        time.flushMicrotasks();
        for (final channel in channels.toList()) {
          for (final raw in channel.sent.toList()) {
            final frame = jsonDecode(raw) as Map<String, dynamic>;
            final id = frame['id'];
            if (id == null || !answered.add(id)) continue;
            final result = switch (frame['method']) {
              'gateway.capabilities' => {'per_session_exclusive_submit': true},
              'session.resume' => {'session_id': 'runtime-immediate',
                'stored_session_id': chat.serverSessionId, 'status': 'idle',
                'running': false, 'messages': <Object>[]},
              'prompt.submit' => {'status': 'streaming'},
              _ => <String, Object>{},
            };
            channel.push(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
          }
        }
      }
      time.flushMicrotasks();
      expect(failure, isNull);
      expect(sent, isTrue);
      expect(history.isCompleted, isFalse);
      time.elapse(const Duration(seconds: 4));
      chat.probeTransportNow();
      time.flushMicrotasks();
      expect(channels.last.sent.any((raw) => raw.contains('gateway.ping')), isFalse,
        reason: 'passive probes wait for the durable reconciliation');
      history.complete(const []);
      time.flushMicrotasks();
      expect(chat.isStreaming, isTrue);
      expect(chat.messages.any((row) => row['role'] == 'assistant_error'), isFalse);
      chat.dispose();
      time.elapse(const Duration(seconds: 2));
      time.flushMicrotasks();
    });
  });

  test('unconfirmed identity rounds soften to 30 s and keep polling automatically', () {
    fakeAsync((time) {
      final gateway = _LifecycleRecoverableGateway()..recoveredClientTurnId = 'other';
      final chat = _recoverableChat('soft-poll', gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
        desktopRecoveryRandom: () => 1);
      unawaited(chat.send(fullText: 'continue', model: 'hermes-agent', history: const [],
        delivery: _delivery('soft-poll', _NoopOutbox())));
      time.flushMicrotasks();
      gateway.drop();
      time.flushMicrotasks();
      time.elapse(const Duration(milliseconds: 100));
      for (var round = 0; round < 3; round++) {
        time.elapse(const Duration(seconds: 15, milliseconds: 100));
      }
      final calls = gateway.statusCalls;
      expect(calls, greaterThanOrEqualTo(24));
      time.elapse(const Duration(seconds: 29));
      expect(gateway.statusCalls, calls);
      gateway.recoveredClientTurnId = null;
      time.elapse(const Duration(seconds: 2));
      time.flushMicrotasks();
      expect(gateway.statusCalls, greaterThan(calls));
      expect(chat.transportStatus.isConnected, isTrue);
      chat.dispose();
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    });
  });

  test(
    'background transport loss parks recovery until automatic resume',
    () async {
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      final gateway = _BackgroundRecoveryGateway();
      final chat = _recoverableChat(
        'background-transport',
        gateway,
        turnIdempotencySupported: false,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(() {
        chat.dispose();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      await chat.send(
        fullText: 'continue',
        model: 'hermes-agent',
        history: const [],
      );
      final snapshotsBeforeBackground = gateway.resumeExistingCalls;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final connects = gateway.connectCalls;
      final snapshots = gateway.resumeExistingCalls;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(gateway.parks, 0, reason: 'still within background grace');
      expect(gateway.connectCalls, connects, reason: 'no dials while parked');
      expect(
        gateway.resumeExistingCalls,
        snapshots,
        reason: 'no background recovery',
      );
      expect(snapshots, snapshotsBeforeBackground);
      gateway.recoverySnapshot = DesktopSessionSnapshot.fromJson({
        'session_id': 'runtime-resumed',
        'stored_session_id': chat.serverSessionId,
        'running': false,
        'status': 'idle',
        'messages': [
          {'role': 'user', 'content': 'continue'},
          {'role': 'assistant', 'content': 'finished'},
        ],
      },
        requestedStoredSessionId: chat.serverSessionId,
        created: false,
        method: 'session.resume',
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _waitUntil(
        () => chat.transportStatus.isConnected && !chat.isStreaming,
      );
      expect(
        gateway.resumeExistingCalls,
        snapshotsBeforeBackground + 1,
        reason: 'one coalesced resume snapshot',
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.desktopRecoveryUnconfirmed, isFalse);
      expect(chat.dashboardAuthRequired, isFalse);
      expect(
        chat.messages.where((m) => m['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(gateway.submitCalls, 1);
    },
  );

  test('transient foreground ticket failure preserves turn and retries within 1 s', () {
    fakeAsync((time) {
      final gateway = _LifecycleRecoverableGateway()
        ..recoveryConnectError = const DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
          cause: DashboardWebSocketAuthFailureCause.transport,
        );
      final chat = _recoverableChat('transient-ticket', gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 100)],
        desktopRecoveryRandom: () => 1,
      );
      final outbox = _NoopOutbox();
      unawaited(chat.send(fullText: 'continue', model: 'hermes-agent', history: const [],
        delivery: _delivery('transient-ticket', outbox)));
      time.flushMicrotasks();
      gateway.drop();
      time.flushMicrotasks();
      expect(chat.dashboardAuthRequired, isFalse);
      expect(chat.messages.where((m) => m['role'] == 'assistant_error'), isEmpty);
      gateway.recoveryConnectError = null;
      time.elapse(const Duration(seconds: 1));
      time.flushMicrotasks();
      expect(chat.transportStatus.isConnected, isTrue);
      expect(chat.isStreaming, isTrue);
      expect(chat.dashboardAuthRequired, isFalse);
      expect(outbox.deleteCalls, 0);
      expect(chat.messages.where((m) => m['role'] == 'assistant_error'), isEmpty);
      expect(gateway.submitCalls, 1);
      chat.dispose();
      time.flushMicrotasks();
    });
  });

  test('unconfirmed foreground recovery polls again without Retry within 15 s', () {
    fakeAsync((time) {
      final gateway = _LifecycleRecoverableGateway()
        ..recoveredClientTurnId = 'other-client';
      final chat = _recoverableChat('periodic-recovery', gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
        desktopRecoveryRandom: () => 1,
      );
      unawaited(chat.send(fullText: 'continue', model: 'hermes-agent',
        history: const [], delivery: _delivery('periodic-recovery', _NoopOutbox())));
      time.flushMicrotasks();
      gateway.drop();
      time.flushMicrotasks();
      time.elapse(const Duration(milliseconds: 100));
      // conn-registry C8: no «Sin confirmar» (Desktop session-states.ts:
      // 515-544); the recovery keeps polling in silence.
      expect(chat.desktopRecoveryUnconfirmed, isFalse);
      expect(gateway.statusCalls, greaterThanOrEqualTo(6));
      final calls = gateway.statusCalls;
      gateway.recoveredClientTurnId = null;
      time.elapse(const Duration(seconds: 15));
      time.flushMicrotasks();
      expect(gateway.statusCalls, greaterThan(calls));
      expect(chat.transportStatus.isConnected, isTrue);
      expect(chat.desktopRecoveryUnconfirmed, isFalse);
      expect(gateway.submitCalls, 1);
      chat.dispose();
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    });
  });

  // REVISION-4 A: a recovery that cannot name the turn on a socket that is
  // back used to poll forever while publishing «reconnecting»: endless
  // «Trabajando» and, at 5 min, a false «Sigue sin conexión». The socket is
  // up, so the chat is connected; after six rounds Hermes is asked once
  // (session-states.ts:515-544): `ended` settles the turn without an error,
  // `working` keeps it.
  for (final verdict in ['ended', 'working']) {
    test('a recovery that cannot converge on a healthy socket stays '
        'connected and asks Hermes ($verdict)', () {
      fakeAsync((time) {
        final gateway = _ActivityLifecycleRecoverableGateway()
          ..recoveredClientTurnId = 'other-client';
        final chat = _recoverableChat(
          'non-converge-$verdict',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
          desktopRecoveryRandom: () => 1,
        );
        unawaited(
          chat.send(
            fullText: 'continue',
            model: 'hermes-agent',
            history: const [],
            delivery: _delivery('non-converge-$verdict', _NoopOutbox()),
          ),
        );
        time.flushMicrotasks();
        gateway.recoverySnapshot = DesktopSessionBinding(
          runtimeSessionId: 'runtime-held',
          storedSessionId: 'session-non-converge-$verdict',
          created: false,
        );
        gateway.activeListOverride = verdict == 'ended'
            ? const DesktopActiveSessionList()
            : const DesktopActiveSessionList(
                sessions: [
                  DesktopActiveSession(
                    runtimeSessionId: 'runtime-held',
                    status: 'working',
                  ),
                ],
              );
        gateway.drop();
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 20));
        expect(gateway.isConnected, isTrue);
        expect(
          chat.transportStatus.state,
          ChatTransportState.connected,
          reason: 'a healthy socket is never «reconnecting»',
        );
        final asked = gateway.listActiveSessionsCalls;
        time.elapse(const Duration(seconds: 1));
        time.flushMicrotasks();
        expect(gateway.listActiveSessionsCalls, greaterThan(asked));
        if (verdict == 'ended') {
          time.elapse(const Duration(seconds: 16));
          expect(chat.isStreaming, isFalse);
          expect(
            chat.messages.where(
              (m) =>
                  m['role'] == 'assistant_error' &&
                  m['content'] ==
                      'No se pudo recuperar el turno. Inténtalo de nuevo.',
            ),
            isEmpty,
          );
        } else {
          expect(chat.isStreaming, isTrue);
          time.elapse(const Duration(minutes: 5));
          expect(chat.transportStatus.state, ChatTransportState.connected);
        }
        chat.dispose();
        time.flushMicrotasks();
      });
    });
  }

  // REVISION-4 A in Hermes' own path (no turn_idempotency_v1 -> snapshot
  // loop): a resume that keeps failing transiently on a live socket used to
  // poll forever. Every sixth round Hermes is asked for this session (by
  // stored id, the cut retired the runtime): absent -> settled without an
  // error; working -> kept, the chat connected past 5 min.
  for (final verdict in ['ended', 'working']) {
    test('the snapshot loop that cannot resume on a healthy socket asks '
        'Hermes ($verdict)', () {
      fakeAsync((time) {
        final gateway = _ActivityLifecycleRecoverableGateway();
        final chat = _recoverableChat(
          'snapshot-stall-$verdict',
          gateway,
          turnIdempotencySupported: false,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
          desktopRecoveryRandom: () => 1,
        );
        unawaited(
          chat.send(fullText: 'continue', model: 'hermes-agent', history: const []),
        );
        time.flushMicrotasks();
        gateway
          ..resumeExistingError = const TuiGatewayRpcError(
            'session.resume',
            'try again',
            code: 5001,
          )
          ..activeListOverride = verdict == 'ended'
              ? const DesktopActiveSessionList()
              : const DesktopActiveSessionList(
                  sessions: [
                    DesktopActiveSession(
                      runtimeSessionId: 'runtime-other',
                      storedSessionId: 'session-snapshot-stall-working',
                      status: 'working',
                    ),
                  ],
                );
        gateway.drop();
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 2));
        expect(gateway.isConnected, isTrue);
        expect(chat.transportStatus.state, ChatTransportState.connected);
        if (verdict == 'ended') {
          time.elapse(const Duration(seconds: 20));
          expect(chat.isStreaming, isFalse);
          expect(
            chat.messages.where(
              (m) =>
                  m['role'] == 'assistant_error' &&
                  m['content'] ==
                      'No se pudo recuperar el turno. Inténtalo de nuevo.',
            ),
            isEmpty,
          );
        } else {
          time.elapse(const Duration(seconds: 30));
          expect(chat.isStreaming, isTrue);
          expect(chat.transportStatus.state, ChatTransportState.connected);
        }
        chat.dispose();
        time.flushMicrotasks();
      });
    });
  }

  for (final legacyBinding in [false, true]) {
    test(
      'legacy sin prueba ofrece acciones acotadas (binding: $legacyBinding)',
      () async {
        final gateway = legacyBinding
            ? _LifecycleRecoverableGateway()
            : _DroppingDesktopGateway();
        final chat = _recoverableChat(
          'legacy-review-$legacyBinding',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
        );
        addTearDown(chat.dispose);
        await chat.send(
          fullText: 'sigue',
          model: 'hermes-agent',
          history: const [],
        );
        gateway.drop();
        // conn-registry C8: «Sin confirmar» is retired; Desktop keeps a turn the
        // backend reports working without any notice
        // (apps/desktop/src/store/session-states.ts:515-544).
        await _waitUntil(() => gateway.connectCalls >= 8);
        expect(chat.desktopRecoveryUnconfirmed, isFalse);
        expect(chat.isStreaming, isTrue);
        expect(chat.noActivityHint, isFalse);
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
        expect(gateway.submitCalls, 1);
        await chat.cancel();
        expect(chat.desktopRecoveryUnconfirmed, isFalse);
      },
    );
  }

  test('Stop previo y reinicio no reanudan FIFO al probar entrega', () async {
    final store = _NoopOutbox();
    final firstGateway = _LifecycleRecoverableGateway();
    final first = _recoverableChat('old-stop', firstGateway);
    await first.send(
      fullText: 'primero',
      model: 'hermes-agent',
      history: const [],
    );
    final delivery = ActiveTurnDelivery(
      prepared: const PreparedTurn(
        connectionId: 'old-stop',
        sessionId: 'session-old-stop',
        clientTurnId: 'old-stop-followup',
        createdAtMs: 1,
        updatedAtMs: 1,
        text: 'despues',
        attachments: [],
        model: 'hermes-agent',
        profile: '',
        queued: true,
        queueOrder: 0,
        restoresComposer: false,
      ),
      store: store,
    );
    expect(await first.enqueuePreparedTurn(delivery), isTrue);
    await first.cancel();
    expect(first.queueParked, isTrue);
    final saved = PreparedTurn.fromJson(delivery.current.toJson());
    first.dispose();
    // Simulate losing both process-only registries, as an actual restart does.
    ActiveChat.resetQueueProcessMemoryForTesting();
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'old-stop',
      gateway,
      storedMessageLoader: (_, _) async => [
        {'message_id': 'old-first-user', 'role': 'user', 'content': 'primero'},
        {
          'message_id': 'old-first-answer',
          'role': 'assistant',
          'content': 'ya termine',
        },
      ],
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting = [
      {
        'role': 'assistant_error',
        'content': activeChatDesktopRecoveryUiMessage(''),
        '_prompt': 'primero',
      },
      {'message_id': 'old-first-user', 'role': 'user', 'content': 'primero'},
    ];
    chat.state = ChatPipelineState.failed;
    chat.messagesLoaded = true;
    await chat.restoreQueuedTurns([saved], store, scheduleDrain: false);
    expect(chat.queueParkedFromPreviousSession, isTrue);
    expect(await chat.reconcileAfterResume(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(
      chat.messages.where((row) => row['role'] == 'assistant_error'),
      isEmpty,
    );
    expect(chat.queueParked, isTrue);
    expect(gateway.submitCalls, 0);
    expect(chat.queuedTurns.single.turn.clientTurnId, 'old-stop-followup');
  });

  test(
    'foreground repetido no gasta confirmaciones antes de cinco segundos',
    () async {
      var clock = 0;
      final gateway = _LifecycleRecoverableGateway()
        ..recoveredState = DesktopTurnState.failed;
      final outbox = _NoopOutbox();
      final chat = _recoverableChat(
        'wake-proof-review',
        gateway,
        desktopRecoveryConfirmationInterval: const Duration(seconds: 5),
        wallClockMs: () => clock,
        desktopRecoveryRandom: () => 1,
        desktopRecoveryBackoff: const [Duration.zero, Duration(seconds: 15)],
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'sigue',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('wake-proof-review', outbox),
      );
      gateway.drop();
      await _waitUntil(() => gateway.statusCalls == 1);
      for (var i = 2; i <= 4; i++) {
        await chat.reconcileAfterResume();
        await _waitUntil(() => gateway.statusCalls >= i);
      }
      expect(chat.state, ChatPipelineState.connecting);
      expect(outbox.deleteCalls, 0);
      clock = 5000;
      chat.requestImmediateTransportRecovery();
      await _waitUntil(() => gateway.statusCalls >= 5);
      expect(chat.state, ChatPipelineState.connecting);
      clock = 10000;
      chat.requestImmediateTransportRecovery();
      await _waitUntil(() => chat.state == ChatPipelineState.failed);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        hasLength(1),
      );
      expect(gateway.submitCalls, 1);
    },
  );

  for (final durableFinal in [true, false]) {
    test(
      'known false lee un transcript antes del terminal (final: $durableFinal)',
      () async {
        final gateway = _LifecycleRecoverableGateway()..recoveredKnown = false;
        var recoveryReads = 0;
        final chat = _recoverableChat(
          'unknown-review-$durableFinal',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
          storedMessageLoader: (_, _) async {
            if (gateway.statusCalls >= 3) recoveryReads++;
            return [
              {
                'message_id': 'unknown-user',
                'role': 'user',
                'content': 'mensaje',
              },
              if (durableFinal)
                {
                  'message_id': 'unknown-answer',
                  'role': 'assistant',
                  'content': 'ya termine',
                },
            ];
          },
        );
        addTearDown(chat.dispose);
        await chat.send(
          fullText: 'mensaje',
          model: 'hermes-agent',
          history: const [],
          delivery: _delivery('unknown-review-$durableFinal', _NoopOutbox()),
        );
        gateway.drop();
        // dp-A: an unknown turn on a binding that is not live is over; it
        // settles without error and, with no durable reply, carries the
        // «sin respuesta» notice instead of «No se pudo recuperar el turno».
        await _waitUntil(
          () => durableFinal
              ? chat.state == ChatPipelineState.completed
              : chat.messages.any(
                  (row) =>
                      row['content'] == activeChatTurnEndedWithoutReplyMessage,
                ),
        );
        expect(chat.state, isNot(ChatPipelineState.failed));
        // dp-A: plus the one transcript re-read after settling.
        expect(recoveryReads, durableFinal ? 1 : 2);
        expect(gateway.statusCalls, 3);
        final errors = chat.messages
            .where((row) => row['role'] == 'assistant_error')
            .toList();
        expect(errors, durableFinal ? isEmpty : hasLength(1));
        if (!durableFinal) {
          expect(errors.single['content'], activeChatTurnEndedWithoutReplyMessage);
        }
        expect(gateway.submitCalls, 1);
      },
    );
  }

  for (final wrongClient in [true, false]) {
    test(
      'identidad discordante ofrece aviso y permite recuperar (client: $wrongClient)',
      () async {
        final gateway = _LifecycleRecoverableGateway();
        if (wrongClient) {
          gateway.recoveredClientTurnId = 'foreign-client';
        } else {
          gateway.recoverySnapshot = const DesktopSessionSnapshot(
            runtimeSessionId: 'foreign-runtime',
            storedSessionId: 'foreign-session',
            created: false,
            running: true,
          );
        }
        final outbox = _NoopOutbox();
        final chat = _recoverableChat(
          'mismatch-review-$wrongClient',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
        );
        addTearDown(chat.dispose);
        await chat.send(
          fullText: 'sigue',
          model: 'hermes-agent',
          history: const [],
          delivery: _delivery('mismatch-review-$wrongClient', outbox),
        );
        gateway.drop();
        // conn-registry C8: «Sin confirmar» is retired; Desktop keeps a turn the
        // backend reports working without any notice
        // (apps/desktop/src/store/session-states.ts:515-544).
        await _waitUntil(() => gateway.statusCalls >= 6);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(chat.desktopRecoveryUnconfirmed, isFalse);
        expect(chat.state, ChatPipelineState.connecting);
        expect(outbox.deleteCalls, 0);
        final callsAtNotice = gateway.statusCalls;
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(gateway.statusCalls, callsAtNotice,
          reason: 'wrong identities wait for a wake instead of polling forever');
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
        gateway.recoveredClientTurnId = null;
        gateway.recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'owned-runtime',
          storedSessionId: 'session-mismatch-review-$wrongClient',
          created: false,
          running: true,
        );
        await chat.retryConnectionNow();
        await _waitUntil(() => chat.state == ChatPipelineState.executing);
        expect(chat.desktopRecoveryUnconfirmed, isFalse);
        expect(gateway.submitCalls, 1);
      },
    );
  }

  test(
    'errores estructurales repetidos ofrecen aviso sin falso terminal',
    () async {
      final errors = <Object>[
        for (final code in [401, 403])
          DashboardWebSocketAuthException(
            DashboardWebSocketAuthFailureCode.unavailable,
            statusCode: code,
          ),
        const DashboardHttpException(404),
        const TuiGatewayRpcError('session.resume', 'malformed'),
        const TuiGatewayRpcError(
          'session.resume',
          'denied',
          data: {'reason': 'EXCLUSIVE_SUBMIT_CAPABILITY_DENIED'},
          origin: CompressionFailureOrigin.localPreflight,
        ),
      ];
      for (var i = 0; i < errors.length; i++) {
        final gateway = _RecoverableDesktopGateway()
          ..recoveryConnectError = errors[i];
        final chat = _recoverableChat(
          'structural-review-$i',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
        );
        try {
          await chat.send(
            fullText: 'sigue',
            model: 'hermes-agent',
            history: const [],
            delivery: _delivery('structural-review-$i', _NoopOutbox()),
          );
          gateway.drop();
          // conn-registry C8: «Sin confirmar» is retired (Desktop
          // session-states.ts:515-544); the outcome stays: no false terminal.
          await _waitUntil(() => gateway.connectCalls >= 8);
          expect(chat.desktopRecoveryUnconfirmed, isFalse);
          expect(chat.isStreaming, isTrue);
          expect(
            chat.messages.where((row) => row['role'] == 'assistant_error'),
            isEmpty,
          );
          expect(gateway.submitCalls, 1);
        } finally {
          chat.dispose();
        }
      }
    },
  );

  // conn-registry C8: the three-minute «Sin confirmar» is retired; Desktop
  // shows nothing while the backend has not said the turn ended
  // (apps/desktop/src/store/session-states.ts:515-544).
  test('una operacion colgada no muestra aviso a los tres minutos', () {
    fakeAsync((clock) {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectGate = Completer<void>();
      final chat = _recoverableChat(
        'window-review',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(hours: 1),
      );
      chat.send(
        fullText: 'sigue',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('window-review', _NoopOutbox()),
      );
      clock.flushMicrotasks();
      gateway.drop();
      clock.flushMicrotasks();
      clock.elapse(
        const Duration(minutes: 3) - const Duration(milliseconds: 1),
      );
      expect(chat.desktopRecoveryUnconfirmed, isFalse);
      clock.elapse(const Duration(milliseconds: 1));
      expect(chat.desktopRecoveryUnconfirmed, isFalse);
      expect(chat.isStreaming, isTrue);
      chat.dispose();
      clock.flushMicrotasks();
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });

  test('fallo probado del padre termina actividad antes incierta', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..recoveredState = DesktopTurnState.failed;
    final chat = _recoverableChat(
      'failed-child-review',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );
    addTearDown(chat.dispose);
    await chat.send(
      fullText: 'sigue',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('failed-child-review', _NoopOutbox()),
    );
    gateway.emit(
      'subagent.start',
      sessionId: chat.desktopRuntimeSessionId,
      payload: const {
        'subagent_id': 'child-failed-parent',
        'status': 'running',
      },
    );
    await _waitUntil(() => chat.subagentAggregate.activeCount == 1);
    gateway.drop();
    await _waitUntil(() => chat.state == ChatPipelineState.failed);
    expect(chat.subagentAggregate.terminalCount, 1);
    expect(chat.subagentAggregate.unknownCount, 0);
  });

  test('respuesta de otra identidad no retira error ni reanuda cola', () async {
    final gateway = _RecoverableDesktopGateway();
    final outbox = _NoopOutbox();
    final chat = _recoverableChat(
      'foreign-proof',
      gateway,
      storedMessageLoader: (_, _) async => [
        {
          'message_id': 'foreign-user',
          'role': 'user',
          'content': 'mismo texto',
        },
        {
          'message_id': 'foreign-answer',
          'role': 'assistant',
          'content': 'otra respuesta',
        },
      ],
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting = [
      {
        'role': 'assistant_error',
        'content': activeChatDesktopRecoveryUiMessage(''),
        '_prompt': 'mismo texto',
      },
      {'message_id': 'owned-user', 'role': 'user', 'content': 'mismo texto'},
    ];
    chat.state = ChatPipelineState.failed;
    chat.messagesLoaded = true;
    await chat.restoreQueuedTurns(
      [
        _delivery('foreign-proof', outbox).current.copyWith(
          queued: true,
          queueOrder: 0,
          restoresComposer: false,
        ),
      ],
      outbox,
      scheduleDrain: false,
    );
    expect(await chat.reconcileAfterResume(), isFalse);
    expect(chat.messages.first['role'], 'assistant_error');
    expect(chat.queueParked, isTrue);
    expect(gateway.submitCalls, 0);
  });

  for (final refresh in [false, true]) {
    test(
      'respuesta final retira error heredado y drena FIFO actual (refresh: $refresh)',
      () async {
        final gateway = _LifecycleRecoverableGateway();
        final outbox = _NoopOutbox();
        var transcript = <Map<String, dynamic>>[];
        final chat = _recoverableChat(
          'recovery-queue-success',
          gateway,
          storedMessageLoader: (_, _) async => transcript,
        );
        addTearDown(chat.dispose);
        PreparedTurn turn(String id, String text, {int? order}) => PreparedTurn(
          connectionId: 'recovery-queue-success',
          sessionId: 'session-recovery-queue-success',
          clientTurnId: id,
          createdAtMs: 1,
          updatedAtMs: 1,
          text: text,
          attachments: const [],
          model: 'hermes-agent',
          profile: '',
          queued: order != null,
          queueOrder: order,
          restoresComposer: order == null,
        );
        await chat.send(
          fullText: 'primero',
          model: 'hermes-agent',
          history: const [],
          delivery: ActiveTurnDelivery(
            prepared: turn('turn-first', 'primero'),
            store: outbox,
          ),
        );
        expect(
          await chat.enqueuePreparedTurn(
            ActiveTurnDelivery(
              prepared: turn('turn-second', 'segundo', order: 0),
              store: outbox,
            ),
          ),
          isTrue,
        );
        expect(
          await chat.enqueuePreparedTurn(
            ActiveTurnDelivery(
              prepared: turn('turn-third', 'tercero', order: 1),
              store: outbox,
            ),
          ),
          isTrue,
        );
        chat.internalMessagesForTesting = [
          {
            'role': 'assistant_error',
            'content': activeChatDesktopRecoveryUiMessage(''),
            '_prompt': 'primero',
          },
          {'message_id': 'first-user', 'role': 'user', 'content': 'primero'},
        ];
        chat.state = ChatPipelineState.failed;
        chat.messagesLoaded = true;
        expect(chat.queueParked, isFalse);
        transcript = [
          {'message_id': 'first-user', 'role': 'user', 'content': 'primero'},
          {
            'message_id': 'first-answer',
            'role': 'assistant',
            'content': 'ya termine',
          },
        ];
        if (refresh) {
          await chat.loadMessages(passiveOnly: true);
        } else {
          await Future.wait([
            chat.reconcileAfterResume(),
            chat.reconcileAfterResume(),
          ]);
        }
        await _waitUntil(() => gateway.submitCalls == 2);
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
        expect(chat.queueParked, isFalse);
        expect(gateway.idempotentSubmissions, [
          (clientTurnId: 'turn-first', text: 'primero'),
          (clientTurnId: 'turn-second', text: 'segundo'),
        ]);
        expect(chat.queuedMessages, ['tercero']);
        transcript = [
          ...transcript,
          {'message_id': 'second-user', 'role': 'user', 'content': 'segundo'},
          {
            'message_id': 'second-answer',
            'role': 'assistant',
            'content': 'segundo listo',
          },
        ];
        gateway.emit(
          'message.complete',
          sessionId: gateway.submittedRuntimeIds.last,
          payload: const {'text': 'segundo listo'},
        );
        await _waitUntil(() => gateway.submitCalls == 3);
        await chat.reconcileAfterResume();
        expect(gateway.idempotentSubmissions, [
          (clientTurnId: 'turn-first', text: 'primero'),
          (clientTurnId: 'turn-second', text: 'segundo'),
          (clientTurnId: 'turn-third', text: 'tercero'),
        ]);
        expect(chat.queuedMessages, isEmpty);
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
      },
    );
  }

  test(
    'resume malformado luego running conserva outbox cola y envio unico',
    () async {
      final gateway = _LifecycleRecoverableGateway()
        ..scriptedRecoveryResults.add(
          const TuiGatewayRpcError('session.resume', 'malformed response'),
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-uncertain',
          storedSessionId: 'session-uncertain',
          created: false,
          messagesProvided: false,
          running: true,
          inflight: DesktopInflightTurn(user: 'continua', streaming: true),
        );
      final outbox = _NoopOutbox();
      final delivery = _delivery('uncertain', outbox);
      final chat = _recoverableChat(
        'uncertain',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(seconds: 15)],
        desktopRecoveryRandom: () => 1,
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'continua',
        model: 'hermes-agent',
        history: const [],
        delivery: delivery,
      );
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 2);
      chat.enqueue('despues');
      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.noActivityHint, isFalse);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(chat.queuedMessages, contains('despues'));
      expect(outbox.deleteCalls, 0);

      await Future.wait([
        chat.reconcileAfterResume(),
        chat.retryConnectionNow(),
        chat.reconcileAfterResume(),
      ]);
      await _waitUntil(() => chat.state == ChatPipelineState.executing);
      expect(gateway.submitCalls, 1);
      expect(gateway.statusCalls, 1);
      expect(delivery.current.state, PreparedTurnState.running);
      expect(outbox.deleteCalls, 0);
      expect(chat.queuedMessages, contains('despues'));
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
    },
  );

  // dp-F (Desktop store/session-states.ts liveTurnVerdict,
  // use-background-sync.ts rehydrateLiveSessionStatuses): back in the
  // foreground one session.active_list per gateway withdraws the live row of
  // a runtime listed idle or no longer listed; a busy one keeps it.
  test('dp-F: el roster al volver retira la fila viva de un runtime ausente',
      () async {
    SharedPreferences.setMockInitialValues({
      'app_locale': 'es',
      'notif_hide_sensitive_content': false,
    });
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('dp-f-');
    addTearDown(() => removeTestDir(dir));
    final sink = _DpLiveSink();
    final notifications = NotificationService(prefs)
      ..setRichForTesting(
        sink,
        faces: BotFaceBitmapCache(directory: () async => dir),
      )
      ..appInForeground = false;
    final service = ActiveChatService(
      notifications: notifications,
      compressionRestoreStore: testCompressionRestoreStore(),
    );
    addTearDown(service.dispose);
    final gateway = _ActivityLifecycleRecoverableGateway();
    final chat = service.attach(
      connection: _connection('dp-f'),
      sessionId: 'session-dp-f',
      sessionTitle: 'dp-f',
      desktopGateway: gateway,
      disableForegroundKeepAlive: true,
      attachDesktopRuntimeOnLoad: false,
      allowUnownedDesktopSnapshotForTesting: true,
      turnIdempotencyCapability: () async => false,
      storedMessageLoader: (_, _) async => [],
      api: testApiClient(
        baseUrl: 'http://127.0.0.1:1',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      ),
    );
    // A turn this phone sent: only its own turn has a live row.
    await chat.send(fullText: 'sigue', model: 'hermes-agent', history: const []);
    final runtime = chat.desktopRuntimeSessionId!;
    gateway
      ..emit('message.start', sessionId: runtime)
      ..activeListOverride = DesktopActiveSessionList(
        sessions: [
          DesktopActiveSession(
            runtimeSessionId: runtime,
            storedSessionId: 'session-dp-f',
            status: 'working',
          ),
        ],
      );
    // The first row waits for a face rendered off the event loop: on a loaded
    // host that takes longer than the two seconds the other waits allow.
    await _waitUntil(
      () => chat.isStreaming && sink.live.isNotEmpty,
      timeout: const Duration(seconds: 10),
    );

    expect(await service.settleLiveTurnRowsFromRoster(), 0);
    expect(sink.cancelled, isEmpty);

    service.liveRowRosterRetryDelay = const Duration(milliseconds: 50);
    gateway.activeListError = StateError('roster unavailable');
    expect(await service.settleLiveTurnRowsFromRoster(), 0);
    expect(sink.cancelled, isEmpty);

    // Resume edge: the socket is still parked for the first read; the one
    // retry, once it redialled, sees the runtime gone.
    gateway.activeListOverride = const DesktopActiveSessionList();
    final settling = service.settleLiveTurnRowsFromRoster();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    gateway.activeListError = null;
    expect(await settling, 1);
    expect(sink.cancelled, isNotEmpty);
  });

  test(
    'foreground del servicio despierta recovery quiet sin otro transcript',
    () async {
      SharedPreferences.setMockInitialValues({});
      final service = ActiveChatService(
        compressionRestoreStore: testCompressionRestoreStore(),
      );
      addTearDown(service.dispose);
      final gateway = _LifecycleRecoverableGateway()
        ..scriptedRecoveryResults.add(
          const TuiGatewayRpcError('session.resume', 'malformed response'),
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-service-wake',
          storedSessionId: 'session-service-wake',
          created: false,
          running: true,
          messagesProvided: false,
          inflight: DesktopInflightTurn(user: 'continua', streaming: true),
        );
      var reads = 0;
      final chat = service.attach(
        connection: _connection('service-wake'),
        sessionId: 'session-service-wake',
        sessionTitle: 'service-wake',
        desktopGateway: gateway,
        allowUnownedDesktopSnapshotForTesting: true,
        turnIdempotencyCapability: () async => false,
        storedMessageLoader: (_, _) async {
          reads++;
          return [];
        },
        api: testApiClient(
          baseUrl: 'http://127.0.0.1:1',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
      );
      await chat.send(
        fullText: 'continua',
        model: 'hermes-agent',
        history: const [],
      );
      // Both the roster resume and its direct fallback must fail this attempt.
      gateway.scriptedRecoveryResults.add(
        const TuiGatewayRpcError('session.resume', 'malformed response'),
      );
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls >= 3);
      expect(chat.recoveryReadsQuiet, isTrue);
      final readsBeforeWake = reads;
      await service.reconcileAfterResume();
      await _waitUntil(
        () => chat.state == ChatPipelineState.executing,
        timeout: const Duration(milliseconds: 800),
      );
      expect(reads, readsBeforeWake);
      expect(gateway.submitCalls, 1);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
    },
  );

  test(
    'confirmaciones se reinician al cambiar la identidad del turno',
    () async {
      DesktopSessionSnapshot observed(String runtime, {bool running = false}) =>
          DesktopSessionSnapshot(
            runtimeSessionId: runtime,
            storedSessionId: 'session-identity-confirmation',
            created: false,
            messagesProvided: false,
            running: running,
            inflight: DesktopInflightTurn(
              user: 'continua',
              streaming: running,
              error: running ? null : 'failed',
            ),
          );
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = observed('runtime-a', running: true)
        ..scriptedRecoveryResults.addAll([
          observed('runtime-a'),
          observed('runtime-a'),
          observed('runtime-b'),
          observed('runtime-b'),
          observed('runtime-b'),
        ]);
      final chat = _recoverableChat(
        'identity-confirmation',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(seconds: 15)],
        desktopRecoveryRandom: () => 1,
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      for (var attempt = 1; attempt <= 5; attempt++) {
        await _waitUntil(() => gateway.resumeExistingCalls >= attempt + 1);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (attempt < 5) {
          expect(chat.state, ChatPipelineState.connecting);
          chat.requestImmediateTransportRecovery();
        }
      }
      await _waitUntil(() => chat.state == ChatPipelineState.failed);
      expect(gateway.resumeExistingCalls, 6);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        hasLength(1),
      );
    },
  );

  test(
    '404 de canal y timeouts locales no confirman ausencia en resume',
    () async {
      final errors = <Object>[
        const DashboardHttpException(404),
        const TuiGatewayRpcError(
          'session.resume',
          'timeout',
          code: 4007,
          failureKind: TuiGatewayRpcFailureKind.timeout,
        ),
        const TuiGatewayRpcError(
          'session.resume',
          'preflight',
          code: 4007,
          origin: CompressionFailureOrigin.localPreflight,
        ),
      ];
      for (var index = 0; index < errors.length; index++) {
        final gateway = _LifecycleRecoverableGateway();
        final chat = _recoverableChat(
          'ambiguous-absence-$index',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 10),
          ],
          desktopRecoveryRandom: () => 1,
        );
        try {
          await chat.send(
            fullText: 'sigue',
            model: 'hermes-agent',
            history: const [],
            delivery: _delivery('ambiguous-absence-$index', _NoopOutbox()),
          );
          gateway.resumeExistingError = errors[index];
          gateway.drop();
          await _waitUntil(() => gateway.resumeExistingCalls >= 4);
          expect(chat.state, ChatPipelineState.connecting);
          expect(
            chat.messages.where((row) => row['role'] == 'assistant_error'),
            isEmpty,
          );
          expect(gateway.submitCalls, 1);
        } finally {
          chat.dispose();
        }
      }
    },
  );

  test('timeouts no gastan las tres confirmaciones frescas de fallo', () async {
    final failed = DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-confirmed',
      storedSessionId: 'session-confirmed',
      created: false,
      messagesProvided: false,
      running: false,
      inflight: DesktopInflightTurn(
        user: 'continua',
        status: 'error',
        error: 'failed',
      ),
    );
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-confirmed',
        storedSessionId: 'session-confirmed',
        created: false,
        messagesProvided: false,
        running: true,
        inflight: DesktopInflightTurn(user: 'continua', streaming: true),
      )
      ..scriptedRecoveryResults.addAll([
        failed,
        TimeoutException('unread'),
        TimeoutException('unread'),
        failed,
        TimeoutException('unread'),
        TimeoutException('unread'),
        failed,
      ]);
    var errorEvents = 0;
    final chat = _recoverableChat(
      'confirmed',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(seconds: 15)],
      desktopRecoveryRandom: () => 1,
      onEvent: (event) {
        if (event == ActiveChatEvent.error) errorEvents++;
      },
    );
    addTearDown(chat.dispose);
    await chat.loadMessages();
    chat.markCurrentTurnClientSubmittedForTesting();
    gateway.drop();
    const resumeCounts = [2, 4, 5, 7, 8];
    for (var attempt = 1; attempt <= 5; attempt++) {
      await _waitUntil(
        () => gateway.resumeExistingCalls >= resumeCounts[attempt - 1],
      );
      // Let the awaited RPC settle before waking its next backoff.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (attempt < 5) {
        expect(
          chat.state,
          ChatPipelineState.connecting,
          reason: 'attempt $attempt',
        );
        expect(errorEvents, 0);
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
        chat.requestImmediateTransportRecovery();
      }
    }
    await _waitUntil(() => chat.state == ChatPipelineState.failed);
    expect(gateway.resumeExistingCalls, 8);
    expect(errorEvents, 1);
    expect(
      chat.messages.where((row) => row['role'] == 'assistant_error'),
      hasLength(1),
    );
  });

  test(
    'snapshot running con error no falla al abrir ni al recuperar',
    () async {
      final liveWithError = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-running-error',
        storedSessionId: 'session-running-error',
        created: false,
        messagesProvided: false,
        running: true,
        inflight: DesktopInflightTurn(
          user: 'continua',
          error: 'stale error',
          status: 'error',
        ),
      );
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = liveWithError
        ..recoverySnapshot = liveWithError;
      final chat = _recoverableChat('running-error', gateway);
      addTearDown(chat.dispose);
      await chat.loadMessages();
      expect(chat.state, ChatPipelineState.executing);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(() => gateway.turnRecoveryCommits == 1);
      expect(chat.state, ChatPipelineState.executing);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
    },
  );

  test(
    'padre incierto conserva hijo sin confirmar y cola sin drenarla',
    () async {
      final gateway = _DroppingDesktopGateway();
      final chat = _recoverableChat('uncertain-child', gateway);
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'continua',
        model: 'hermes-agent',
        history: const [],
      );
      gateway.emit(
        'subagent.start',
        payload: const {'subagent_id': 'child-live', 'status': 'running'},
      );
      await _waitUntil(() => chat.subagentAggregate.activeCount == 1);
      chat.enqueue('despues');
      gateway.drop();
      await _waitUntil(() => chat.awaitingDurableTurnRecovery);
      expect(chat.subagentAggregate.phase, SubagentAggregatePhase.unknown);
      expect(chat.subagentAggregate.unknownCount, 1);
      expect(chat.subagentAggregate.terminalCount, 0);
      expect(chat.isStreaming, isTrue);
      expect(chat.noActivityHint, isFalse);
      expect(chat.queuedMessages, contains('despues'));
      expect(gateway.submitCalls, 1);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
    },
  );
  test(
    'idle attached socket drop automatically resumes exact durable id',
    () async {
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-idle-1',
          storedSessionId: 'session-idle-attach',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-idle-2',
          storedSessionId: 'session-idle-attach',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      final chat = _productionAttachChat(
        'idle-attach',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'idle-answer',
            'role': 'assistant',
            'content': 'durable transcript stays visible',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.desktopRuntimeSessionId, 'runtime-idle-1');
      expect(
        chat.messages.single['content'],
        'durable transcript stays visible',
      );

      gateway.drop();
      await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-idle-2');

      expect(gateway.resumeExistingStoredIds, ['session-idle-attach']);
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-idle-2']);
      expect(
        chat.messages.single['content'],
        'durable transcript stays visible',
      );
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.activateCalls, 1);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test(
    'commit false keeps automatic reattach quarantined and unadopted',
    () async {
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..recoveryCommitSucceeds = false
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-commit-false-1',
          storedSessionId: 'session-commit-false',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-commit-false-2',
          storedSessionId: 'session-commit-false',
          created: false,
          messagesProvided: true,
          running: true,
          status: 'running',
        );
      final chat = _productionAttachChat(
        'commit-false',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {'message_id': 'kept', 'role': 'assistant', 'content': 'kept'},
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.messages.single['content'], 'kept');
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(chat.state, isNot(ChatPipelineState.executing));
    },
  );

  test(
    'passive refresh does not cancel automatic exact-durable reattach',
    () async {
      final recoveryGate = Completer<DesktopSessionSnapshot>();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-race-1',
          storedSessionId: 'session-passive-race',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-race-2',
          storedSessionId: 'session-passive-race',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoveryExistingGate = recoveryGate;
      final chat = _productionAttachChat(
        'passive-race',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'passive-race-answer',
            'role': 'assistant',
            'content': 'durable transcript survives passive refresh',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.desktopRuntimeSessionId, 'runtime-passive-race-1');

      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      await chat.loadMessages(profile: 'owner-profile', passiveOnly: true);
      recoveryGate.complete(
        const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-race-2',
          storedSessionId: 'session-passive-race',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        ),
      );

      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-passive-race-2',
      );
      expect(gateway.resumeExistingStoredIds, ['session-passive-race']);
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-passive-race-2']);
      expect(chat.messages, [
        containsPair('content', 'durable transcript survives passive refresh'),
      ]);
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.activateCalls, 1);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test('resume does not wait for a viewer RPC suspended in background', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final held = Completer<DesktopSessionSnapshot>();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-viewer-before-background',
        storedSessionId: 'session-viewer-background', created: false,
        messagesProvided: true, running: false, status: 'completed',
      )
      ..recoverySnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-viewer-after-background',
        storedSessionId: 'session-viewer-background', created: false,
        messagesProvided: true, running: false, status: 'completed',
      );
    final chat = _productionAttachChat('viewer-background', gateway,
      storedMessageLoader: (_, _) async => const [
        {'message_id': 'viewer-answer', 'role': 'assistant', 'content': 'finished'},
      ],
    );
    addTearDown(() {
      chat.dispose();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await chat.loadMessages(profile: 'owner-profile');
    gateway.scriptedResumeExisting.add(held.future);
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-viewer-after-background');
    expect(gateway.resumeExistingCalls, 2);
    expect(chat.transportStatus.isConnected, isTrue);
    held.complete(const DesktopSessionSnapshot(
      runtimeSessionId: 'stale-viewer-must-not-bind',
      storedSessionId: 'session-viewer-background', created: false,
      messagesProvided: true, running: false,
    ));
    await pumpEventQueue();
    expect(chat.desktopRuntimeSessionId, 'runtime-viewer-after-background');
    expect(gateway.committedRecoveryRuntimeIds, ['runtime-viewer-after-background']);
    expect(gateway.submitCalls, 0);
  });

  test('disposed chat rejects held automatic reattach response', () async {
    final recoveryGate = Completer<DesktopSessionSnapshot>();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-dispose-fence-1',
        storedSessionId: 'session-dispose-fence',
        created: false,
        messagesProvided: true,
        running: false,
      )
      ..recoveryExistingGate = recoveryGate;
    final chat = _productionAttachChat(
      'dispose-fence',
      gateway,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'dispose-fence-answer',
          'role': 'assistant',
          'content': 'durable before disposal',
        },
      ],
    );

    await chat.loadMessages(profile: 'owner-profile');
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);

    chat.dispose();
    recoveryGate.complete(
      const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-disposed-must-not-bind',
        storedSessionId: 'session-dispose-fence',
        created: false,
        messagesProvided: true,
        running: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(chat.desktopRuntimeSessionId, isNull);
    expect(gateway.committedRecoveryRuntimeIds, isEmpty);
    expect(gateway.submitCalls, 0);
    expect(gateway.createForFirstSubmitCalls, 0);
    expect(gateway.activateCalls, 1);
    expect(gateway.interruptCalls, 0);
    expect(gateway.resumeCalls, 0);
  });

  // A socket loss during the automatic reattach's own resume retires the
  // runtime again and moves the bind/session epochs, so the in-flight loop
  // can never adopt. That loss must hand recovery to a fresh loop instead of
  // being dropped behind the stale one.
  test(
    'socket loss during the automatic reattach resume schedules a fresh one',
    () async {
      final heldResume = Completer<DesktopSessionSnapshot>();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-mid-resume-1',
          storedSessionId: 'session-mid-resume',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-mid-resume-2',
          storedSessionId: 'session-mid-resume',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      gateway.scriptedResumeExisting.add(heldResume.future);
      final chat = _productionAttachChat(
        'mid-resume',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'mid-resume-answer',
            'role': 'assistant',
            'content': 'durable before the cuts',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.desktopRuntimeSessionId, 'runtime-mid-resume-1');

      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      // The second cut lands while the first reattach resume is in flight.
      gateway.drop();
      heldResume.completeError(
        const TuiGatewayRpcError(
          'session.resume',
          'Hermes Desktop connection lost',
          failureKind: TuiGatewayRpcFailureKind.connectionLost,
        ),
      );

      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-mid-resume-2',
      );
      await pumpEventQueue();
      expect(gateway.resumeExistingCalls, 2);
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-mid-resume-2']);
      expect(gateway.viewerAttachmentCommits, 1);
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.activateCalls, 1);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test(
    'superseded reattach resume answering late cannot adopt its runtime',
    () async {
      final heldResume = Completer<DesktopSessionSnapshot>();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-late-1',
          storedSessionId: 'session-late',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-late-2',
          storedSessionId: 'session-late',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      gateway.scriptedResumeExisting.add(heldResume.future);
      final chat = _productionAttachChat('late', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      gateway.drop();
      await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-late-2');

      // The stale loop's resume answers only now, with the same runtime the
      // fresh loop already adopted: it must neither commit nor rebind.
      heldResume.complete(gateway.recoverySnapshot!);
      await pumpEventQueue();
      expect(chat.desktopRuntimeSessionId, 'runtime-late-2');
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-late-2']);
      expect(gateway.viewerAttachmentCommits, 1);
      expect(gateway.resumeExistingCalls, 2);
    },
  );

  // QA 9491: after one loss every later turn kept saying «Conexión perdida —
  // reconectando…» while the socket worked. The automatic reattach published
  // offline and then stopped (the user's next turn made it non-current), and
  // nothing else ever published connected again.
  group('rc1215 a turn that reaches the server clears a stale loss', () {
    Future<
      ({ActiveChat chat, _ActivityLifecycleRecoverableGateway gateway})
    >
    stranded(String id) async {
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-$id-1',
          storedSessionId: 'session-$id',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        )
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'Hermes Desktop connection lost',
          failureKind: TuiGatewayRpcFailureKind.connectionLost,
        )
        ..resumeExistingFailuresRemaining = 1;
      final chat = _productionAttachChat(
        id,
        gateway,
        // The reattach loop's second attempt waits an hour: the loss stays
        // published while the user types the next turn.
        desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
        desktopRecoveryRandom: () => 1.0,
      );
      await chat.loadMessages(profile: 'owner-profile');
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      await pumpEventQueue();
      expect(chat.transportStatus.isConnected, isFalse, reason: 'staged loss');
      expect(chat.desktopRuntimeSessionId, isNull);
      return (chat: chat, gateway: gateway);
    }

    test('the next submit publishes the transport connected', () async {
      final (:chat, :gateway) = await stranded('rc-next');
      addTearDown(chat.dispose);
      gateway.initialSnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rc-next-2',
        storedSessionId: 'session-rc-next',
        created: false,
        messagesProvided: true,
        running: false,
        status: 'completed',
      );

      unawaited(
        chat.send(
          fullText: 'siguiente turno',
          model: 'hermes-agent',
          history: const [],
          delivery: _delivery('rc-next', _NoopOutbox()),
        ),
      );
      await _waitUntil(() => gateway.submitCalls == 1);
      await pumpEventQueue();

      expect(gateway.submittedRuntimeIds, ['runtime-rc-next-2']);
      expect(chat.state, ChatPipelineState.waiting);
      expect(chat.transportStatus.state, ChatTransportState.connected);
      expect(chat.transportStatus.disconnectedSince, isNull);
    });
  });

  test('socket loss while the automatic reattach waits out its backoff '
      'restarts recovery at once', () async {
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-backoff-1',
        storedSessionId: 'session-backoff',
        created: false,
        messagesProvided: true,
        running: false,
        status: 'completed',
      )
      ..recoverySnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-backoff-2',
        storedSessionId: 'session-backoff',
        created: false,
        messagesProvided: true,
        running: false,
        status: 'completed',
      );
    gateway
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'Hermes Desktop connection lost',
        failureKind: TuiGatewayRpcFailureKind.connectionLost,
      )
      ..resumeExistingFailuresRemaining = 1;
    final chat = _productionAttachChat(
      'backoff',
      gateway,
      // The second attempt of a loop would wait an hour: only a fresh loop
      // (whose first attempt is immediate) can reattach within the test.
      desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
      desktopRecoveryRandom: () => 1.0,
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile');
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);
    await pumpEventQueue();
    expect(chat.desktopRuntimeSessionId, isNull);

    gateway.drop();
    await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-backoff-2');
    expect(gateway.resumeExistingCalls, 2);
    expect(gateway.committedRecoveryRuntimeIds, ['runtime-backoff-2']);
    expect(gateway.submitCalls, 0);
    expect(gateway.resumeCalls, 0);
  });

  test(
    'authoritative stored-session replacement rejects old held reattach response',
    () async {
      final recoveryGate = Completer<DesktopSessionSnapshot>();
      final oldGateway = _ActivityLifecycleRecoverableGateway()
        ..initialAdvertisedStoredSessionId = 'session-retarget-old'
        ..initialAdvertisedRuntimeSessionId = 'runtime-retarget-old-1'
        ..recoveryAdvertisedStoredSessionId = 'session-retarget-old'
        ..recoveryAdvertisedRuntimeSessionId = 'runtime-retarget-old-1'
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-retarget-old-1',
          storedSessionId: 'session-retarget-old',
          created: false,
          messagesProvided: true,
          running: false,
        )
        ..recoveryExistingGate = recoveryGate;
      final service = ActiveChatService(
        compressionRestoreStore: testCompressionRestoreStore(),
      );
      addTearDown(service.dispose);
      final oldChat = service.attach(
        connection: _connection('retarget-fence'),
        sessionId: 'mobile-retarget-route',
        sessionTitle: 'old durable binding',
        sessionProfile: 'owner-profile',
        initialStoredSessionId: 'session-retarget-old',
        authoritativeStoredSessionBinding: true,
        api: testApiClient(
          baseUrl: 'http://127.0.0.1:1',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
        desktopGateway: oldGateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'retarget-old-answer',
            'role': 'assistant',
            'content': 'old durable transcript',
          },
        ],
        attachDesktopRuntimeOnLoad: true,
        disableForegroundKeepAlive: true,
      );

      await oldChat.loadMessages(profile: 'owner-profile');
      oldGateway.drop();
      await _waitUntil(() => oldGateway.resumeExistingCalls == 1);

      final replacementGateway = _ActivityLifecycleRecoverableGateway();
      final replacement = service.attach(
        connection: _connection('retarget-fence'),
        sessionId: 'mobile-retarget-route',
        sessionTitle: 'new durable binding',
        sessionProfile: 'owner-profile',
        initialStoredSessionId: 'session-retarget-new',
        authoritativeStoredSessionBinding: true,
        api: testApiClient(
          baseUrl: 'http://127.0.0.1:1',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
        desktopGateway: replacementGateway,
        storedMessageLoader: (_, _) async => const [],
        attachDesktopRuntimeOnLoad: true,
        disableForegroundKeepAlive: true,
      );
      expect(replacement, isNot(same(oldChat)));
      expect(replacement.storedSessionId, 'session-retarget-new');

      recoveryGate.complete(
        const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-retarget-old-must-not-bind',
          storedSessionId: 'session-retarget-old',
          created: false,
          messagesProvided: true,
          running: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(oldChat.desktopRuntimeSessionId, isNull);
      expect(oldGateway.committedRecoveryRuntimeIds, isEmpty);
      expect(oldGateway.submitCalls, 0);
      expect(oldGateway.createForFirstSubmitCalls, 0);
      expect(oldGateway.activateCalls, 1);
      expect(oldGateway.interruptCalls, 0);
      expect(oldGateway.resumeCalls, 0);
      expect(replacementGateway.submitCalls, 0);
      expect(replacementGateway.createForFirstSubmitCalls, 0);
      expect(replacementGateway.activateCalls, 0);
      expect(replacementGateway.interruptCalls, 0);
      expect(replacementGateway.resumeCalls, 0);
    },
  );

  test(
    'transient cold-open resume failure automatically reattaches after REST success',
    () async {
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-cold-recovered',
          storedSessionId: 'session-cold-retry',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      final chat = _productionAttachChat(
        'cold-retry',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'cold-answer',
            'role': 'assistant',
            'content': 'REST loaded while gateway warmed',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(
        chat.messages.single['content'],
        'REST loaded while gateway warmed',
      );
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-cold-recovered',
      );

      expect(gateway.resumeExistingStoredIds, [
        'session-cold-retry',
        'session-cold-retry',
      ]);
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-cold-recovered']);
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.activateCalls, 0);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test(
    'transient automatic reattach rejects a runtime absent from fresh active '
    'proof',
    () async {
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..recoveryAdvertisedRuntimeSessionId =
            'runtime-advertised-before-transient'
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-unproved-after-transient',
          storedSessionId: 'session-transient-proof',
          created: false,
          messagesProvided: true,
        );
      final chat = _productionAttachChat(
        'transient-proof',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'transient-proof-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(() => gateway.resumeExistingCalls >= 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(gateway.listActiveSessionsCalls, greaterThanOrEqualTo(2));
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
    },
  );

  test(
    'WebSocketChannelException cold open retries exact durable viewer resume',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = WebSocketChannelException.from(
          const SocketException('Connection refused'),
        )
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-websocket-wrapper-recovered',
          storedSessionId: 'session-websocket-wrapper',
          created: false,
        );
      final chat = _productionAttachChat(
        'websocket-wrapper',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'websocket-wrapper-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(
        () =>
            chat.desktopRuntimeSessionId ==
            'runtime-websocket-wrapper-recovered',
      );

      expect(gateway.resumeExistingStoredIds, [
        'session-websocket-wrapper',
        'session-websocket-wrapper',
      ]);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'real failed upgrades classify viewer-only retries without mutations',
    () async {
      for (final status in const [401, 403, 404, 429, 500, 503]) {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        // A refused ticket (401/403) earns one fresh ticket inside the same
        // dial: the server refuses that one too, so the refusal is real.
        final ticketRefused = status == 401 || status == 403;
        final refusals = ticketRefused ? 2 : 1;
        var upgradeRequests = 0;
        server.listen((request) async {
          upgradeRequests += 1;
          if (upgradeRequests <= refusals) {
            request.response.statusCode = status;
            request.response.write('PRIVATE_UPGRADE_BODY_$status');
            await request.response.close();
            return;
          }
          final socket = await WebSocketTransformer.upgrade(request);
          socket.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'event',
              'params': {
                'type': 'gateway.ready',
                'payload': {'replay_epoch': 'epoch-a'},
              },
            }),
          );
          await for (final raw in socket) {
            final frame = jsonDecode(raw as String) as Map<String, dynamic>;
            final method = frame['method'];

            final result = method == 'gateway.capabilities'
                ? <String, dynamic>{'per_session_exclusive_submit': true}
                : <String, dynamic>{
                    'session_id': 'runtime-real-upgrade-$status',
                    'stored_session_id': 'session-real-upgrade-$status',
                    'created': false,
                  };
            socket.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': frame['id'],
                'result': result,
              }),
            );
          }
        });
        final tickets = _StaticTicketDashboardClient();
        final delegate = TuiGatewayClient(
          SavedConnection(
            id: 'real-upgrade-$status',
            label: 'Real upgrade $status',
            host: '127.0.0.1',
            port: 8642,
            apiKey: String.fromCharCodes(const [113, 97]),
            dashboardUrl: 'http://127.0.0.1:${server.port}',
          ),
          dashboard: tickets,
        );
        final gateway = _CountingRealLifecycleGateway(delegate);
        final chat = _productionAttachChat(
          'real-upgrade-$status',
          gateway,
          storedMessageLoader: (_, _) async => [
            {
              'message_id': 'real-upgrade-history-$status',
              'role': 'assistant',
              'content': 'durable history',
            },
          ],
          desktopRecoveryBackoff: const [Duration.zero],
        );

        await chat.loadMessages(profile: 'owner-profile');
        final transient = status == 429 || status >= 500;
        if (transient) {
          await _waitUntil(() => gateway.resumeExistingCalls == 1);
          expect(gateway.connectCalls, 2, reason: 'HTTP $status');
          expect(upgradeRequests, 2, reason: 'HTTP $status');
          expect(gateway.resumeExistingCalls, 1, reason: 'HTTP $status');
          // The retry reaches current upstream, but no coverage/cut authority is
          // available, so the live overlay remains quarantined.
          expect(gateway.committedRuntimeIds, isEmpty, reason: 'HTTP $status');
          expect(chat.desktopRuntimeSessionId, isNull, reason: 'HTTP $status');
        } else if (ticketRefused) {
          await _waitUntil(() => upgradeRequests == 2);
          // Past the second refusal's teardown (1 s budget): a third attempt
          // would have been dialled by now.
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          expect(gateway.connectCalls, 1, reason: 'HTTP $status');
          expect(upgradeRequests, 2, reason: 'HTTP $status: one fresh ticket');
          expect(tickets.tickets, 2, reason: 'HTTP $status: one fresh ticket');
          expect(delegate.isConnected, isFalse, reason: 'HTTP $status');
          expect(delegate.linkAuthRejected, isFalse, reason: 'HTTP $status');
          expect(chat.dashboardAuthRequired, isFalse, reason: 'HTTP $status');
          expect(gateway.resumeExistingCalls, 0, reason: 'HTTP $status');
          expect(gateway.committedRuntimeIds, isEmpty, reason: 'HTTP $status');
          expect(chat.desktopRuntimeSessionId, isNull, reason: 'HTTP $status');
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(gateway.connectCalls, 1, reason: 'HTTP $status');
          expect(upgradeRequests, 1, reason: 'HTTP $status');
          expect(gateway.resumeExistingCalls, 0, reason: 'HTTP $status');
          expect(gateway.committedRuntimeIds, isEmpty, reason: 'HTTP $status');
          expect(chat.desktopRuntimeSessionId, isNull, reason: 'HTTP $status');
        }
        expect(gateway.createCalls, 0, reason: 'HTTP $status');
        expect(gateway.legacyResumeCalls, 0, reason: 'HTTP $status');
        expect(gateway.submitCalls, 0, reason: 'HTTP $status');
        expect(gateway.interruptCalls, 0, reason: 'HTTP $status');
        expect(gateway.steerCalls, 0, reason: 'HTTP $status');
        expect(gateway.approvalCalls, 0, reason: 'HTTP $status');

        chat.dispose();
        await gateway.close();
        await server.close(force: true);
      }
    },
    timeout: const Timeout(Duration(seconds: 15)),
  );

  test('real idle socket loss after the server reaped the runtime settles '
      'connected without adopting a new runtime', () async {
    // Android Doze/app freezing drops an idle Bot Chat socket (1006) and
    // Hermes Agent reaps the orphaned idle runtime after its grace window.
    // On reconnect the durable session is dormant: absent from the roster.
    const storedSessionId = 'session-reaped-idle';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>{};
    final methodsBySocket = <List<String>>[];
    var advertisedRuntimeId = '';
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      final methods = <String>[];
      methodsBySocket.add(methods);
      sockets.add(socket);
      socket.done.whenComplete(() => sockets.remove(socket));
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'epoch-${methodsBySocket.length}'},
          },
        }),
      );
      await for (final raw in socket) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        final method = frame['method']?.toString() ?? '';
        methods.add(method);
        final result = switch (method) {
          'gateway.capabilities' => <String, dynamic>{
            'per_session_exclusive_submit': true,
          },
          'session.active_list' => <String, dynamic>{
            'sessions': [
              if (advertisedRuntimeId.isNotEmpty)
                {
                  'id': advertisedRuntimeId,
                  'session_key': storedSessionId,
                  'status': 'idle',
                },
            ],
          },
          'session.resume' => <String, dynamic>{
            'session_id': advertisedRuntimeId.isEmpty
                ? 'runtime-cold-open'
                : advertisedRuntimeId,
            'stored_session_id': storedSessionId,
            'created': false,
            'messages': <dynamic>[],
            'running': false,
            'status': 'idle',
          },
          _ => <String, dynamic>{},
        };
        if (socket.readyState != WebSocket.open) break;
        try {
          socket.add(
            jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}),
          );
        } on StateError {
          break;
        }
      }
    });
    Future<void> dropSockets() async {
      for (final socket in sockets.toList(growable: false)) {
        await socket.close(WebSocketStatus.goingAway, 'client gone');
      }
    }

    final gateway = TuiGatewayClient(
      SavedConnection(
        id: 'real-reaped-idle',
        label: 'Real reaped idle',
        host: '127.0.0.1',
        port: 8642,
        apiKey: String.fromCharCodes(const [113, 97]),
        dashboardUrl: 'http://127.0.0.1:${server.port}',
      ),
      dashboard: _StaticTicketDashboardClient(),
    );
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('real-reaped-idle'),
      sessionId: storedSessionId,
      sessionTitle: 'Bot Chat',
      notifications: null,
      onTerminal: () {},
      api: testApiClient(
        baseUrl: 'http://127.0.0.1:1',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      ),
      desktopGateway: gateway,
      attachDesktopRuntimeOnLoad: true,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'reaped-idle-history',
          'role': 'assistant',
          'content': 'durable history',
        },
      ],
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(() async {
      chat.dispose();
      await gateway.close();
      await server.close(force: true);
    });

    await chat.loadMessages(profile: 'owner-profile');
    await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-cold-open');

    await dropSockets();
    await _waitUntil(
      () =>
          methodsBySocket.length == 2 &&
          methodsBySocket[1].contains('session.active_list'),
    );
    await _waitUntil(
      () => chat.transportStatus.state == ChatTransportState.connected,
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));

    // A dormant durable session has no live runtime to rejoin. Recovery must
    // not strand the chat in "Reconnecting…" nor cold-resume on its own.
    expect(chat.transportStatus.state, ChatTransportState.connected);
    expect(chat.desktopRuntimeSessionId, isNull);
    expect(methodsBySocket[1], isNot(contains('session.resume')));
    expect(methodsBySocket[1], isNot(contains('session.create')));
    expect(methodsBySocket[1], isNot(contains('prompt.submit')));

    // Recovery stays open: once another surface revives the runtime, the next
    // socket loss rejoins it through the unchanged roster-bound proof.
    advertisedRuntimeId = 'runtime-revived-elsewhere';
    await dropSockets();
    await _waitUntil(
      () => chat.desktopRuntimeSessionId == 'runtime-revived-elsewhere',
    );
    expect(chat.transportStatus.state, ChatTransportState.connected);
  }, timeout: const Timeout(Duration(seconds: 15)));

  test('real socket-refused upgrade retries viewer only', () async {
    final reservation = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final refusedPort = reservation.port;
    await reservation.close();
    final delegate = TuiGatewayClient(
      SavedConnection(
        id: 'real-socket-refused',
        label: 'Real socket refused',
        host: '127.0.0.1',
        port: 8642,
        apiKey: String.fromCharCodes(const [113, 97]),
        dashboardUrl: 'http://127.0.0.1:$refusedPort',
      ),
      dashboard: _StaticTicketDashboardClient(),
    );
    final gateway = _CountingRealLifecycleGateway(delegate);
    final chat = _productionAttachChat(
      'real-socket-refused',
      gateway,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'real-refused-history',
          'role': 'assistant',
          'content': 'durable history',
        },
      ],
      desktopRecoveryBackoff: const [
        Duration.zero,
        Duration(milliseconds: 100),
      ],
    );

    await chat.loadMessages(profile: 'owner-profile');
    await _waitUntil(() => gateway.connectCalls == 2);
    expect(gateway.resumeExistingCalls, 0);
    expect(gateway.committedRuntimeIds, isEmpty);
    expect(gateway.createCalls, 0);
    expect(gateway.legacyResumeCalls, 0);
    expect(gateway.submitCalls, 0);
    expect(gateway.interruptCalls, 0);
    expect(gateway.steerCalls, 0);
    expect(gateway.approvalCalls, 0);

    chat.dispose();
    await gateway.close();
  });

  test(
    'typed connection loss retries exact durable viewer resume and binds once',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'Connection lost before JSON-RPC response',
          failureKind: TuiGatewayRpcFailureKind.connectionLost,
        )
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-typed-loss-recovered',
          storedSessionId: 'session-typed-loss',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      final chat = _productionAttachChat(
        'typed-loss',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'typed-loss-answer',
            'role': 'assistant',
            'content': 'durable survivor',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-typed-loss-recovered',
      );

      expect(gateway.resumeExistingStoredIds, [
        'session-typed-loss',
        'session-typed-loss',
      ]);
      expect(gateway.committedRecoveryRuntimeIds, [
        'runtime-typed-loss-recovered',
      ]);
      expect(chat.messages.single['content'], 'durable survivor');
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'passive cold open never resumes or creates a desktop runtime',
    () async {
      final gateway = _ActivityLifecycleRecoverableGateway();
      final chat = _productionAttachChat(
        'passive-open',
        gateway,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'passive-answer',
            'role': 'assistant',
            'content': 'read only',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile', passiveOnly: true);
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(chat.messages.single['content'], 'read only');
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.connectCalls, 0);
      expect(gateway.resumeExistingCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.submitCalls, 0);
      expect(gateway.activateCalls, 0);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test(
    'transient cold-open failure with valid empty REST retries exact durable id',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-empty-recovered',
          storedSessionId: 'session-empty-retry',
          created: false,
          messagesProvided: true,
          messageCount: 0,
        );
      final chat = _productionAttachChat(
        'empty-retry',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(
        profile: 'owner-profile',
        expectedMessageCount: 0,
      );
      _expectNoViewerAttachmentMutations(gateway, api);
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-empty-recovered',
      );

      expect(gateway.resumeExistingStoredIds, [
        'session-empty-retry',
        'session-empty-retry',
      ]);
      expect(gateway.committedRecoveryRuntimeIds, ['runtime-empty-recovered']);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'transient resume with expected-count violation still schedules attachment recovery',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-count-recovered',
          storedSessionId: 'session-count-retry',
          created: false,
        );
      final chat = _productionAttachChat(
        'count-retry',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await expectLater(
        chat.loadMessages(profile: 'owner-profile', expectedMessageCount: 2),
        throwsStateError,
      );
      _expectNoViewerAttachmentMutations(gateway, api);
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-count-recovered',
      );

      expect(gateway.resumeExistingCalls, 2);
      expect(
        gateway.resumeExistingStoredIds,
        everyElement('session-count-retry'),
      );
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'transient resume with REST transport failure still schedules attachment recovery',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-rest-error-recovered',
          storedSessionId: 'session-rest-error-retry',
          created: false,
        );
      final chat = _productionAttachChat(
        'rest-error-retry',
        gateway,
        api: api,
        storedMessageLoader: (_, _) =>
            Future.error(http.ClientException('typed REST transport failure')),
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await expectLater(
        chat.loadMessages(profile: 'owner-profile'),
        throwsA(anything),
      );
      _expectNoViewerAttachmentMutations(gateway, api);
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-rest-error-recovered',
      );

      expect(gateway.resumeExistingCalls, 2);
      expect(
        gateway.resumeExistingStoredIds,
        everyElement('session-rest-error-retry'),
      );
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'legacy code-null JSON-RPC timeout retries viewer attachment and exact resume succeeds',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'Timeout waiting for JSON-RPC response',
        )
        ..resumeExistingFailuresRemaining = 2
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-timeout-recovered',
          storedSessionId: 'session-timeout-retry',
          created: false,
        );
      final chat = _productionAttachChat(
        'timeout-retry',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'timeout-history',
            'role': 'assistant',
            'content': 'history remains readable during timeout recovery',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      _expectNoViewerAttachmentMutations(gateway, api);
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-timeout-recovered',
      );

      expect(gateway.resumeExistingCalls, 3);
      expect(
        gateway.resumeExistingStoredIds,
        everyElement('session-timeout-retry'),
      );
      expect(gateway.committedRecoveryRuntimeIds, [
        'runtime-timeout-recovered',
      ]);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'malformed code-null RPC stops viewer attachment without retry',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'Invalid JSON-RPC response',
          origin: CompressionFailureOrigin.malformed,
        );
      final chat = _productionAttachChat(
        'malformed-stop',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'malformed-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      _expectNoViewerAttachmentMutations(gateway, api);
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'unknown coded remote RPC stops viewer attachment as ambiguous',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'future server rejection',
          code: 712345,
          data: {'reason': 'SESSION_NOT_OWNED'},
          origin: CompressionFailureOrigin.remoteRpc,
        );
      final chat = _productionAttachChat(
        'unknown-code-stop',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'unknown-code-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      _expectNoViewerAttachmentMutations(gateway, api);
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test('unknown Object stops viewer attachment as ambiguous', () async {
    final api = _RestFallbackApiClient();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..resumeExistingError = StateError('programmer error');
    final chat = _productionAttachChat(
      'unknown-object-stop',
      gateway,
      api: api,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'unknown-object-history',
          'role': 'assistant',
          'content': 'durable history',
        },
      ],
      desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile');
    await Future<void>.delayed(const Duration(milliseconds: 40));

    _expectNoViewerAttachmentMutations(gateway, api);
    expect(gateway.resumeExistingCalls, 1);
    expect(chat.desktopRuntimeSessionId, isNull);
    _expectNoViewerAttachmentMutations(gateway, api);
  });

  test(
    'Dashboard ticket transport timeout retries exact durable viewer resume',
    () async {
      final dashboard = DashboardClient(
        host: 'hermes.local',
        manualToken: 'unused',
        httpClientOverride: MockClient(
          (_) async => throw TimeoutException('synthetic ticket timeout'),
        ),
      );
      addTearDown(dashboard.close);
      final api = _RestFallbackApiClient();
      const id = 'ws-ticket-transport-timeout';
      final gateway = _TicketTransportOnceGateway(dashboard)
        ..recoveryAdvertisedRuntimeSessionId =
            'runtime-ws-ticket-transport-timeout'
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-ws-ticket-transport-timeout',
          storedSessionId: 'session-ws-ticket-transport-timeout',
          created: false,
        );
      final chat = _productionAttachChat(
        id,
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'ws-ticket-timeout-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.ticketConnectAttempts, 2);
      expect(gateway.resumeExistingCalls, 1);
      expect(gateway.resumeExistingStoredIds, [
        'session-ws-ticket-transport-timeout',
      ]);
      expect(
        chat.desktopRuntimeSessionId,
        'runtime-ws-ticket-transport-timeout',
      );
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'online signal wakes delayed viewer ticket recovery without takeover',
    () async {
      final dashboard = DashboardClient(
        host: 'hermes.local',
        manualToken: 'unused',
        httpClientOverride: MockClient(
          (_) async => throw TimeoutException('synthetic ticket timeout'),
        ),
      );
      addTearDown(dashboard.close);
      final api = _RestFallbackApiClient();
      const id = 'ws-ticket-online-wake';
      final gateway =
          _TicketTransportOnceGateway(dashboard, ticketFailureAttempts: 2)
            ..recoveryAdvertisedRuntimeSessionId =
                'runtime-ws-ticket-online-wake'
            ..recoverySnapshot = const DesktopSessionSnapshot(
              runtimeSessionId: 'runtime-ws-ticket-online-wake',
              storedSessionId: 'session-ws-ticket-online-wake',
              created: false,
            );
      final chat = _productionAttachChat(
        id,
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'ws-ticket-online-wake-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration(hours: 1)],
        desktopRecoveryRandom: () => 1.0,
      );
      addTearDown(chat.dispose);
      final viewer = chat.changes.listen((_) {});
      addTearDown(viewer.cancel);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(() => gateway.ticketConnectAttempts == 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      chat.requestImmediateTransportRecovery();
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-ws-ticket-online-wake',
      );

      expect(gateway.ticketConnectAttempts, 3);
      expect(chat.desktopRuntimeSessionId, 'runtime-ws-ticket-online-wake');
      expect(gateway.resumeExistingStoredIds, [
        'session-ws-ticket-online-wake',
      ]);
      expect(gateway.viewerAttachmentCommits, 1);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'malformed status-less Dashboard ticket stops viewer attachment',
    () async {
      final dashboard = DashboardClient(
        host: 'hermes.local',
        manualToken: 'unused',
        httpClientOverride: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(dashboard.close);
      final api = _RestFallbackApiClient();
      const id = 'ws-ticket-malformed';
      final gateway = _TicketTransportOnceGateway(dashboard);
      final chat = _productionAttachChat(
        id,
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'ws-ticket-malformed-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.ticketConnectAttempts, 1);
      expect(gateway.resumeExistingCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test('Dashboard WebSocket auth 401 and 403 stop without retry', () async {
    for (final status in const [401, 403]) {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
          statusCode: status,
        );
      final chat = _productionAttachChat(
        'ws-auth-$status',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => [
          {
            'message_id': 'ws-auth-history-$status',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      _expectNoViewerAttachmentMutations(gateway, api);
      expect(gateway.resumeExistingCalls, 1, reason: 'HTTP $status');
      expect(chat.desktopRuntimeSessionId, isNull, reason: 'HTTP $status');
      _expectNoViewerAttachmentMutations(gateway, api);
    }
  });

  test('Dashboard WebSocket auth 408 429 and 5xx retry exact resume', () async {
    for (final status in const [408, 429, 500, 503]) {
      final api = _RestFallbackApiClient();
      final id = 'ws-transient-$status';
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
          statusCode: status,
        )
        ..resumeExistingFailuresRemaining = 2
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-$id',
          storedSessionId: 'session-$id',
          created: false,
        );
      final chat = _productionAttachChat(
        id,
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => [
          {
            'message_id': 'ws-transient-history-$status',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero, Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(() => chat.desktopRuntimeSessionId == 'runtime-$id');

      expect(gateway.resumeExistingCalls, 3, reason: 'HTTP $status');
      expect(gateway.resumeExistingStoredIds, everyElement('session-$id'));
      _expectNoViewerAttachmentMutations(gateway, api);
    }
  });

  test(
    '4007 with nonempty REST preserves history marks missing and never retries',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'session not found',
          code: 4007,
          origin: CompressionFailureOrigin.remoteRpc,
        );
      final chat = _productionAttachChat(
        'missing-with-history',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'missing-history',
            'role': 'assistant',
            'content': 'preserve this durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(chat.messages.single['content'], 'preserve this durable history');
      _expectNoViewerAttachmentMutations(gateway, api);
      expect(chat.storedSessionKnownMissing, isTrue);
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test('4007 cold-open stop absorbs a later gateway stream error', () async {
    final api = _RestFallbackApiClient();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'session not found',
        code: 4007,
        origin: CompressionFailureOrigin.remoteRpc,
      );
    final chat = _productionAttachChat(
      'missing-absorbs-drop',
      gateway,
      api: api,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'missing-absorbs-history',
          'role': 'assistant',
          'content': 'durable history',
        },
      ],
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile');
    gateway.drop();
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(gateway.resumeExistingCalls, 1);
    expect(chat.desktopRuntimeSessionId, isNull);
    _expectNoViewerAttachmentMutations(gateway, api);
  });

  test(
    'attached malformed stream closure absorbs a later transient stream error',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-malformed-stream',
          storedSessionId: 'session-malformed-stream',
          created: false,
          messagesProvided: true,
          running: false,
          status: 'completed',
        );
      final chat = _productionAttachChat(
        'malformed-stream',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'malformed-stream-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration(milliseconds: 10)],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.desktopRuntimeSessionId, 'runtime-malformed-stream');

      gateway.failWith(
        const TuiGatewayRpcError(
          'events',
          'Invalid JSON-RPC response',
          origin: CompressionFailureOrigin.malformed,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(chat.desktopRuntimeSessionId, isNull);

      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.resumeExistingCalls, 0);
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(
        gateway,
        api,
        expectedActivateCalls: 1,
      );
    },
  );

  test(
    'malformed and unknown cold-open stops absorb later gateway stream errors',
    () async {
      final cases = <String, Object>{
        'malformed': const TuiGatewayRpcError(
          'session.resume',
          'Invalid JSON-RPC response',
          origin: CompressionFailureOrigin.malformed,
        ),
        'unknown': const TuiGatewayRpcError(
          'session.resume',
          'future server rejection',
          code: 712345,
          origin: CompressionFailureOrigin.remoteRpc,
        ),
      };
      for (final entry in cases.entries) {
        final api = _RestFallbackApiClient();
        final gateway = _ActivityLifecycleRecoverableGateway()
          ..resumeExistingError = entry.value;
        final chat = _productionAttachChat(
          '${entry.key}-absorbs-drop',
          gateway,
          api: api,
          storedMessageLoader: (_, _) async => const [
            {
              'message_id': 'absorbing-history',
              'role': 'assistant',
              'content': 'durable history',
            },
          ],
          desktopRecoveryBackoff: const [Duration.zero],
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(profile: 'owner-profile');
        gateway.drop();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(gateway.resumeExistingCalls, 1, reason: entry.key);
        expect(chat.desktopRuntimeSessionId, isNull, reason: entry.key);
        _expectNoViewerAttachmentMutations(gateway, api);
      }
    },
  );

  test(
    'later explicit visible load reassesses repaired 4007 configuration',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'session not found',
          code: 4007,
          origin: CompressionFailureOrigin.remoteRpc,
        );
      final chat = _productionAttachChat(
        'explicit-reassess',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'explicit-reassess-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(gateway.resumeExistingCalls, 1);
      gateway
        ..resumeExistingError = null
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-explicit-repaired',
          storedSessionId: 'session-explicit-reassess',
          created: false,
        );

      await chat.loadMessages(profile: 'owner-profile');

      expect(gateway.resumeExistingCalls, 2);
      expect(chat.desktopRuntimeSessionId, 'runtime-explicit-repaired');
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'explicit visible reassessment supersedes an existing recovery backoff',
    () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = const DashboardHttpException(503)
        ..resumeExistingFailuresRemaining = 3
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-explicit-backoff-recovered',
          storedSessionId: 'session-explicit-backoff',
          created: false,
        );
      final chat = _productionAttachChat(
        'explicit-backoff',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'explicit-backoff-history',
            'role': 'assistant',
            'content': 'durable history',
          },
        ],
        desktopRecoveryBackoff: const [Duration(milliseconds: 250)],
        desktopRecoveryRandom: () => 1,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(
        () =>
            chat.desktopRuntimeSessionId ==
            'runtime-explicit-backoff-recovered',
      );
      expect(gateway.resumeExistingCalls, 4);
      expect(gateway.committedRecoveryRuntimeIds, [
        'runtime-explicit-backoff-recovered',
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(gateway.resumeExistingCalls, 4);
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'terminal cold-open result cancels an already-held automatic reattach',
    () async {
      final cases = <String, Object>{
        '4007': const TuiGatewayRpcError(
          'session.resume',
          'not found',
          code: 4007,
          origin: CompressionFailureOrigin.remoteRpc,
        ),
        'malformed': const TuiGatewayRpcError(
          'session.resume',
          'invalid envelope PRIVATE_TERMINAL_MARKER',
          origin: CompressionFailureOrigin.malformed,
        ),
        'auth': const DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
          statusCode: 401,
        ),
        'unknown': const TuiGatewayRpcError(
          'session.resume',
          'future rejection PRIVATE_TERMINAL_MARKER',
          code: 712345,
          origin: CompressionFailureOrigin.remoteRpc,
        ),
      };
      for (final entry in cases.entries) {
        final heldRecovery = Completer<DesktopSessionSnapshot>();
        final terminalColdOpen = Completer<DesktopSessionSnapshot>();
        final api = _RestFallbackApiClient();
        final gateway = _ActivityLifecycleRecoverableGateway()
          ..recoveryAdvertisedRuntimeSessionId = 'runtime-${entry.key}-initial'
          ..initialSnapshot = DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-${entry.key}-initial',
            storedSessionId: 'session-held-terminal-${entry.key}',
            created: false,
            messagesProvided: true,
          )
          ..scriptedResumeExisting.addAll([
            heldRecovery.future,
            terminalColdOpen.future,
          ]);
        final chat = _productionAttachChat(
          'held-terminal-${entry.key}',
          gateway,
          api: api,
          storedMessageLoader: (_, _) async => const [
            {
              'message_id': 'held-terminal-history',
              'role': 'assistant',
              'content': 'durable history',
            },
          ],
          desktopRecoveryBackoff: const [Duration.zero],
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(profile: 'owner-profile');
        gateway.drop();
        await _waitUntil(() => gateway.resumeExistingCalls == 1);
        gateway
          ..initialAdvertisedStoredSessionId = null
          ..initialAdvertisedRuntimeSessionId = null;
        final terminalLoad = chat.loadMessages(profile: 'owner-profile');
        await _waitUntil(() => gateway.resumeExistingCalls == 2);
        terminalColdOpen.completeError(entry.value);
        await terminalLoad;
        final connectsAtTerminal = gateway.connectCalls;
        final resumesAtTerminal = gateway.resumeExistingCalls;

        heldRecovery.complete(
          DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-${entry.key}-must-not-bind',
            storedSessionId: 'session-held-terminal-${entry.key}',
            created: false,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(gateway.connectCalls, connectsAtTerminal, reason: entry.key);
        expect(
          gateway.resumeExistingCalls,
          resumesAtTerminal,
          reason: entry.key,
        );
        expect(gateway.committedRecoveryRuntimeIds, isEmpty, reason: entry.key);
        expect(chat.desktopRuntimeSessionId, isNull, reason: entry.key);
        _expectNoViewerAttachmentMutations(
          gateway,
          api,
          expectedActivateCalls: 1,
        );
      }
    },
  );

  test('snapshot fallback copy preserves identity evidence', () async {
    final api = _RestFallbackApiClient();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = const DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-copy-untrusted',
        storedSessionId: 'session-copy-evidence',
        created: false,
        identityAliasesConsistent: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage(
            role: DesktopSessionMessageRole.assistant,
            rawRole: 'assistant',
            content: 'desktop fallback',
          ),
        ],
      );
    final chat = _productionAttachChat(
      'copy-evidence',
      gateway,
      api: api,
      storedMessageLoader: (_, _) async => const [
        {
          'message_id': 'rest-copy',
          'role': 'assistant',
          'content': 'REST authoritative fallback',
        },
      ],
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile', expectedMessageCount: 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(chat.desktopRuntimeSessionId, isNull);
    expect(gateway.committedRecoveryRuntimeIds, isEmpty);
  });

  test('-32601 with valid empty REST stops without retry', () async {
    final api = _RestFallbackApiClient();
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'method not found',
        code: -32601,
        origin: CompressionFailureOrigin.remoteRpc,
      );
    final chat = _productionAttachChat(
      'method-missing-empty',
      gateway,
      api: api,
      storedMessageLoader: (_, _) async => const [],
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile', expectedMessageCount: 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(gateway.resumeExistingCalls, 1);
    expect(chat.desktopRuntimeSessionId, isNull);
    _expectNoViewerAttachmentMutations(gateway, api);
  });

  test(
    'untrusted and created snapshots with valid empty REST do not retry',
    () async {
      final snapshots = <DesktopSessionSnapshot>[
        const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-created',
          storedSessionId: 'session-invalid-snapshot-created',
          created: true,
        ),
        const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-untrusted',
          storedSessionId: 'session-invalid-snapshot-untrusted',
          created: false,
          identityAliasesConsistent: false,
        ),
      ];
      for (var index = 0; index < snapshots.length; index++) {
        final api = _RestFallbackApiClient();
        final id = index == 0
            ? 'invalid-snapshot-created'
            : 'invalid-snapshot-untrusted';
        final gateway = _ActivityLifecycleRecoverableGateway()
          ..initialSnapshot = snapshots[index];
        final chat = _productionAttachChat(
          id,
          gateway,
          api: api,
          storedMessageLoader: (_, _) async => const [],
          desktopRecoveryBackoff: const [Duration.zero],
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(
          profile: 'owner-profile',
          expectedMessageCount: 0,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(gateway.resumeExistingCalls, 0, reason: id);
        expect(chat.desktopRuntimeSessionId, isNull, reason: id);
        expect(gateway.committedRecoveryRuntimeIds, isEmpty, reason: id);
        _expectNoViewerAttachmentMutations(
          gateway,
          api,
          expectedActivateCalls: 1,
        );
      }
    },
  );

  test('passive valid-empty cold open issues zero lifecycle calls', () async {
    final api = _RestFallbackApiClient();
    final gateway = _ActivityLifecycleRecoverableGateway();
    final chat = _productionAttachChat(
      'passive-empty-open',
      gateway,
      api: api,
      storedMessageLoader: (_, _) async => const [],
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(
      profile: 'owner-profile',
      expectedMessageCount: 0,
      passiveOnly: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(chat.messages, isEmpty);
    expect(gateway.connectCalls, 0);
    expect(gateway.resumeExistingCalls, 0);
    _expectNoViewerAttachmentMutations(gateway, api);
  });

  test(
    'older transient empty load cannot schedule after newer trusted successful load',
    () async {
      final oldResume = Completer<DesktopSessionSnapshot>();
      final oldRest = Completer<List<Map<String, dynamic>>>();
      var restCalls = 0;
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..scriptedResumeExisting.addAll([
          oldResume.future,
          Future.value(
            const DesktopSessionSnapshot(
              runtimeSessionId: 'runtime-newer-trusted',
              storedSessionId: 'session-load-generation',
              created: false,
              messagesProvided: true,
              messageCount: 0,
            ),
          ),
        ]);
      final chat = _productionAttachChat(
        'load-generation',
        gateway,
        api: api,
        storedMessageLoader: (_, _) {
          restCalls += 1;
          return restCalls == 1 ? oldRest.future : Future.value(const []);
        },
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      final older = chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(
        () => gateway.resumeExistingCalls == 1 && restCalls == 1,
      );
      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.desktopRuntimeSessionId, 'runtime-newer-trusted');

      oldRest.complete(const []);
      oldResume.completeError(const DashboardHttpException(503));
      await older;
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.resumeExistingCalls, 2);
      expect(gateway.resumeExistingStoredIds, [
        'session-load-generation',
        'session-load-generation',
      ]);
      expect(chat.desktopRuntimeSessionId, 'runtime-newer-trusted');
      _expectNoViewerAttachmentMutations(gateway, api);
    },
  );

  test(
    'invalidatePassiveRead cancels stale REST but does not cancel exact-durable reattach',
    () async {
      final recoveryGate = Completer<DesktopSessionSnapshot>();
      final staleReadGate = Completer<List<Map<String, dynamic>>>();
      var transcriptCalls = 0;
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-invalidate-1',
          storedSessionId: 'session-passive-invalidate',
          created: false,
          messagesProvided: true,
          running: false,
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-invalidate-2',
          storedSessionId: 'session-passive-invalidate',
          created: false,
          messagesProvided: true,
          running: false,
        )
        ..recoveryExistingGate = recoveryGate;
      final chat = _productionAttachChat(
        'passive-invalidate',
        gateway,
        storedMessageLoader: (_, _) {
          transcriptCalls += 1;
          if (transcriptCalls == 1) {
            return Future.value(const [
              {
                'message_id': 'durable-answer',
                'role': 'assistant',
                'content': 'authoritative durable transcript',
              },
            ]);
          }
          return staleReadGate.future;
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);

      final staleRead = chat.loadMessages(
        profile: 'owner-profile',
        passiveOnly: true,
      );
      await _waitUntil(() => transcriptCalls == 2);
      chat.invalidatePassiveRead();
      staleReadGate.complete(const [
        {
          'message_id': 'stale-rest-answer',
          'role': 'assistant',
          'content': 'must not replace the durable transcript',
        },
      ]);
      await staleRead;
      recoveryGate.complete(
        const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-passive-invalidate-2',
          storedSessionId: 'session-passive-invalidate',
          created: false,
          messagesProvided: true,
          running: false,
        ),
      );

      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-passive-invalidate-2',
      );
      expect(
        chat.messages.single['content'],
        'authoritative durable transcript',
      );
      expect(gateway.committedRecoveryRuntimeIds, [
        'runtime-passive-invalidate-2',
      ]);
      expect(gateway.submitCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.activateCalls, 1);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
    },
  );

  test(
    'V1 viewer rejoins the running turn after loss without painting the '
    'recovery snapshot, and settles from durable state',
    () async {
      var durableFinalReady = false;
      var transcriptCalls = 0;
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-desktop-1',
          storedSessionId: 'session-desktop-owned',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'desktop-owned-user',
              'role': 'user',
              'content': 'turno iniciado en Desktop',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: 'turno iniciado en Desktop',
            assistant: 'parcial Desktop visible',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-desktop-2',
          storedSessionId: 'session-desktop-owned',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'desktop-owned-user',
              'role': 'user',
              'content': 'turno iniciado en Desktop',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: 'turno iniciado en Desktop',
            assistant: 'snapshot de recovery no publicable',
            streaming: true,
          ),
          running: true,
        );
      final chat = _productionAttachChat(
        'desktop-owned',
        gateway,
        storedMessageLoader: (_, _) async {
          transcriptCalls += 1;
          if (!durableFinalReady) {
            return const [
              {
                'message_id': 'desktop-owned-user',
                'role': 'user',
                'content': 'turno iniciado en Desktop',
              },
            ];
          }
          return const [
            {
              'message_id': 'desktop-owned-user',
              'role': 'user',
              'content': 'turno iniciado en Desktop',
            },
            {
              'message_id': 'desktop-owned-answer',
              'role': 'assistant',
              'content': 'respuesta durable final',
            },
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(chat.isStreaming, isTrue);
      expect(chat.desktopRuntimeSessionId, 'runtime-desktop-1');
      final visibleBeforeCut = jsonEncode(chat.messages);

      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);

      // The resume re-attached the socket (Hermes 0.23.4
      // session_lifecycle.py:961-978; Desktop use-route-resume.ts:200-205):
      // the viewer follows the turn on the recovered runtime, legacy or not.
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-desktop-2',
      );
      expect(chat.isStreaming, isTrue);
      expect(chat.state, isNot(ChatPipelineState.connecting));
      expect(jsonEncode(chat.messages), visibleBeforeCut);
      expect(
        jsonEncode(chat.messages),
        isNot(contains('snapshot de recovery no publicable')),
      );
      expect(gateway.viewerAttachmentCommits, 0);
      expect(gateway.turnRecoveryCommits, 0);

      durableFinalReady = true;
      gateway.emit(
        'message.complete',
        sessionId: 'runtime-desktop-2',
        payload: const {'text': 'respuesta durable final'},
      );
      await _waitUntil(() => !chat.isStreaming);
      await _waitUntil(() => transcriptCalls == 2);

      expect(chat.assistantContent, 'respuesta durable final');
      expect(
        chat.messages.where(
          (message) => message['content'] == 'respuesta durable final',
        ),
        hasLength(1),
      );
      expect(transcriptCalls, 2);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.submitCalls, 0);
      expect(gateway.interruptCalls, 0);
      expect(gateway.resumeCalls, 0);
      expect(
        chat.messages.any((message) => message['role'] == 'assistant_error'),
        isFalse,
      );
    },
  );

  test(
    'V2 viewer loss converges after two terminal stored-session rosters',
    () async {
      var durableFinalReady = false;
      var transcriptCalls = 0;
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-viewer-v2-1',
          storedSessionId: 'session-viewer-v2',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'viewer-v2-user',
              'role': 'user',
              'content': 'viewer v2 prompt',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: 'viewer v2 prompt',
            streaming: true,
          ),
          running: true,
        )
        ..recoveryExistingGate = Completer<DesktopSessionSnapshot>();
      final chat = _productionAttachChat(
        'viewer-v2',
        gateway,
        storedMessageLoader: (_, _) async {
          transcriptCalls += 1;
          if (!durableFinalReady) {
            return const [
              {
                'message_id': 'viewer-v2-user',
                'role': 'user',
                'content': 'viewer v2 prompt',
              },
            ];
          }
          return const [
            {
              'message_id': 'viewer-v2-user',
              'role': 'user',
              'content': 'viewer v2 prompt',
            },
            {
              'message_id': 'viewer-v2-answer',
              'role': 'assistant',
              'content': 'viewer v2 durable answer',
            },
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      expect(transcriptCalls, 1);
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      durableFinalReady = true;
      gateway.activeListOverride = const DesktopActiveSessionList();

      await chat.refreshPassiveRemoteActivity();
      expect(chat.isStreaming, isTrue);
      gateway.activeListOverride = const DesktopActiveSessionList(
        sessions: [
          DesktopActiveSession(
            runtimeSessionId: 'runtime-viewer-v2-idle',
            storedSessionId: 'session-viewer-v2',
            status: 'completed',
          ),
        ],
      );
      await chat.refreshPassiveRemoteActivity();

      expect(chat.state, ChatPipelineState.completed);
      expect(chat.assistantContent, 'viewer v2 durable answer');
      expect(transcriptCalls, 2);
      expect(gateway.viewerAttachmentCommits, 0);
      expect(gateway.turnRecoveryCommits, 0);
      expect(
        chat.messages.where(
          (message) => message['content'] == 'viewer v2 durable answer',
        ),
        hasLength(1),
      );
      expect(
        chat.messages.any((message) => message['role'] == 'assistant_error'),
        isFalse,
      );
    },
  );

  test('V3 busy roster keeps disconnected viewer working', () async {
    var transcriptCalls = 0;
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-viewer-v3-1',
        storedSessionId: 'session-viewer-v3',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'message_id': 'viewer-v3-user',
            'role': 'user',
            'content': 'viewer v3 prompt',
          })!,
        ],
        inflight: DesktopInflightTurn(
          user: 'viewer v3 prompt',
          streaming: true,
        ),
        running: true,
      )
      ..recoveryExistingGate = Completer<DesktopSessionSnapshot>();
    final chat = _productionAttachChat(
      'viewer-v3',
      gateway,
      storedMessageLoader: (_, _) async {
        transcriptCalls += 1;
        return const [
          {
            'message_id': 'viewer-v3-user',
            'role': 'user',
            'content': 'viewer v3 prompt',
          },
        ];
      },
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile');
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);
    gateway.activeListOverride = const DesktopActiveSessionList(
      sessions: [
        DesktopActiveSession(
          runtimeSessionId: 'runtime-viewer-v3-live',
          storedSessionId: 'session-viewer-v3',
          status: 'waiting',
        ),
      ],
    );
    await chat.refreshPassiveRemoteActivity();
    await chat.refreshPassiveRemoteActivity();

    expect(chat.state, ChatPipelineState.connecting);
    expect(chat.isStreaming, isTrue);
    expect(transcriptCalls, 1);
    expect(gateway.turnRecoveryCommits, 0);
    expect(
      chat.messages.any((message) => message['role'] == 'assistant_error'),
      isFalse,
    );
  });

  test(
    'V5 converged viewer relaunches the roster-bound reattach at terminal',
    () async {
      var durableFinalReady = false;
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-viewer-v5-1',
          storedSessionId: 'session-viewer-v5',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'viewer-v5-user',
              'role': 'user',
              'content': 'viewer v5 prompt',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: 'viewer v5 prompt',
            streaming: true,
          ),
          running: true,
        )
        ..recoveryExistingGate = Completer<DesktopSessionSnapshot>();
      final chat = _productionAttachChat(
        'viewer-v5',
        gateway,
        storedMessageLoader: (_, _) async => [
          const {
            'message_id': 'viewer-v5-user',
            'role': 'user',
            'content': 'viewer v5 prompt',
          },
          if (durableFinalReady)
            const {
              'message_id': 'viewer-v5-answer',
              'role': 'assistant',
              'content': 'viewer v5 durable answer',
            },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      gateway.drop();
      // The convergence-era read is parked: it never adopts a runtime.
      await _waitUntil(() => gateway.resumeExistingCalls == 1);
      expect(chat.desktopRuntimeSessionId, isNull);

      // The delegated work outlives the turn: the runtime stays advertised.
      gateway
        ..recoveryExistingGate = null
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-viewer-v5-1',
          storedSessionId: 'session-viewer-v5',
          created: false,
        );
      durableFinalReady = true;
      gateway.activeListOverride = const DesktopActiveSessionList(
        sessions: [
          DesktopActiveSession(
            runtimeSessionId: 'runtime-viewer-v5-1',
            storedSessionId: 'session-viewer-v5',
            status: 'completed',
          ),
        ],
      );
      await chat.refreshPassiveRemoteActivity();
      await chat.refreshPassiveRemoteActivity();
      expect(chat.state, ChatPipelineState.completed);

      // Terminal convergence relaunches the normal attach, which adopts the
      // runtime so process.list/subagent.list can recover background work.
      await _waitUntil(() => gateway.viewerAttachmentCommits == 1);
      await _waitUntil(() => chat.desktopRuntimeSessionId != null);
      expect(chat.desktopRuntimeSessionId, 'runtime-viewer-v5-1');
      expect(gateway.turnRecoveryCommits, 0);
    },
  );

  test('V4 failed or malformed roster does not advance convergence', () async {
    var durableFinalReady = false;
    var transcriptCalls = 0;
    final gateway = _ActivityLifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-viewer-v4-1',
        storedSessionId: 'session-viewer-v4',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'message_id': 'viewer-v4-user',
            'role': 'user',
            'content': 'viewer v4 prompt',
          })!,
        ],
        inflight: DesktopInflightTurn(
          user: 'viewer v4 prompt',
          streaming: true,
        ),
        running: true,
      )
      ..recoveryExistingGate = Completer<DesktopSessionSnapshot>();
    final chat = _productionAttachChat(
      'viewer-v4',
      gateway,
      storedMessageLoader: (_, _) async {
        transcriptCalls += 1;
        if (!durableFinalReady) {
          return const [
            {
              'message_id': 'viewer-v4-user',
              'role': 'user',
              'content': 'viewer v4 prompt',
            },
          ];
        }
        return const [
          {
            'message_id': 'viewer-v4-user',
            'role': 'user',
            'content': 'viewer v4 prompt',
          },
          {
            'message_id': 'viewer-v4-answer',
            'role': 'assistant',
            'content': 'viewer v4 durable answer',
          },
        ];
      },
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(profile: 'owner-profile');
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);
    gateway.activeListError = StateError('roster unavailable');
    await chat.refreshPassiveRemoteActivity();
    gateway
      ..activeListError = null
      ..activeListOverride = const DesktopActiveSessionList(
        hasMalformedRows: true,
      );
    await chat.refreshPassiveRemoteActivity();
    durableFinalReady = true;
    gateway.activeListOverride = const DesktopActiveSessionList();

    await chat.refreshPassiveRemoteActivity();
    expect(chat.isStreaming, isTrue);
    expect(transcriptCalls, 1);
    await chat.refreshPassiveRemoteActivity();

    expect(chat.state, ChatPipelineState.completed);
    expect(chat.assistantContent, 'viewer v4 durable answer');
    expect(transcriptCalls, 2);
    expect(gateway.turnRecoveryCommits, 0);
    expect(
      chat.messages.any((message) => message['role'] == 'assistant_error'),
      isFalse,
    );
  });

  test(
    'recovery running usa el anchor previo para no duplicar el prompt',
    () async {
      const currentPrompt = 'turno activo durante recovery';
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-anchor-1',
          storedSessionId: 'session-recovery-anchor',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'anchor-old-user',
              'role': 'user',
              'content': 'pregunta anterior',
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'anchor-old-answer',
              'role': 'assistant',
              'content': 'respuesta anterior',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: currentPrompt,
            assistant: 'parcial previo',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-anchor-2',
          storedSessionId: 'session-recovery-anchor',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'anchor-old-user',
              'role': 'user',
              'content': 'pregunta anterior',
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'anchor-old-answer',
              'role': 'assistant',
              'content': 'respuesta anterior',
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'anchor-current-user',
              'role': 'user',
              'content': currentPrompt,
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: currentPrompt,
            assistant: 'parcial recuperado',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat('recovery-anchor', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(
        chat.internalMessagesForTesting.where(
          (message) =>
              message['role'] == 'user' && message['content'] == currentPrompt,
        ),
        hasLength(1),
      );

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains('runtime-anchor-2'),
      );

      expect(
        chat.internalMessagesForTesting.where(
          (message) =>
              message['role'] == 'user' && message['content'] == currentPrompt,
        ),
        hasLength(1),
      );
    },
  );

  test(
    'snapshot terminal de recovery backfillea y sella actividad viva',
    () async {
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-1',
          storedSessionId: 'session-terminal-snapshot',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'role': 'user',
              'content': 'termina fuera del socket',
            })!,
          ],
          inflight: DesktopInflightTurn(
            user: 'termina fuera del socket',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-2',
          storedSessionId: 'session-terminal-snapshot',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'role': 'user',
              'content': 'termina fuera del socket',
            })!,
            DesktopSessionMessage.tryParse(const {
              'role': 'assistant',
              'content': 'respuesta durable final',
            })!,
          ],
          running: false,
          status: 'completed',
        );
      final chat = _recoverableChat('terminal-snapshot', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      gateway.emit(
        'tool.start',
        sessionId: 'runtime-terminal-1',
        payload: const {'name': 'terminal'},
      );
      gateway.emit(
        'subagent.start',
        sessionId: 'runtime-terminal-1',
        payload: const {
          'subagent_id': 'child-terminal-snapshot',
          'status': 'running',
        },
      );
      await _waitUntil(
        () => chat.trace.isNotEmpty && chat.subagentAggregate.activeCount == 1,
      );
      expect(chat.subagentActivities, isEmpty);

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(() => chat.state == ChatPipelineState.completed);

      expect(chat.assistantContent, 'respuesta durable final');
      expect(chat.trace.single.status, 'completed');
      expect(chat.subagentAggregate.terminalCount, 1);
      expect(chat.subagentAggregate.unknownCount, 0);
      expect(chat.subagentActivities, isEmpty);
      expect(
        chat.messages.any(
          (message) => message['content'].toString().contains('StateError'),
        ),
        isFalse,
      );
    },
  );

  test(
    'lp1215 reconnect mid-tool keeps the running tool, tasks and text',
    () async {
      DesktopSessionSnapshot running(String runtimeId) =>
          DesktopSessionSnapshot(
            runtimeSessionId: runtimeId,
            storedSessionId: 'session-lp1215-midtool',
            created: false,
            messagesProvided: true,
            messages: [
              DesktopSessionMessage.tryParse(const {
                'role': 'user',
                'content': 'trabaja largo',
              })!,
            ],
            inflight: DesktopInflightTurn(
              user: 'trabaja largo',
              assistant: 'PUBLIC_PARTIAL',
              streaming: true,
            ),
            running: true,
            todoState: AgentTaskList.tryParse(const {
              'revision': 2,
              'todos': [
                {'id': '1', 'content': 'Uno', 'status': 'completed'},
                {'id': '2', 'content': 'Dos', 'status': 'in_progress'},
              ],
            }),
          );
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = running('runtime-midtool-1')
        ..recoverySnapshot = running('runtime-midtool-1');
      final chat = _recoverableChat('lp1215-midtool', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages();
      gateway.emit(
        'tool.start',
        sessionId: 'runtime-midtool-1',
        payload: const {
          'tool_id': 'call-long',
          'name': 'terminal',
          'args': {'command': 'sleep 60'},
        },
      );
      ActivityStep? current() => ActivitySnapshot.splitSteps(
        normalizeAssistantActivityTrace(
          chat.messages.firstWhere(
            (message) => message['role'] == 'assistant',
            orElse: () => const {},
          )[assistantActivityTraceKey],
        ),
      ).current;
      await _waitUntil(() => current()?.label == 'terminal');
      expect(chat.agentTasks.done, 1);

      final published = <String?>[];
      final sub = chat.changes.listen((_) => published.add(current()?.label));
      addTearDown(sub.cancel);
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains('runtime-midtool-1'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(chat.isStreaming, isTrue);
      expect(current()?.label, 'terminal');
      expect(current()?.detail, 'sleep');
      expect(published, isNot(contains(null)), reason: 'no empty flash');
      expect(chat.agentTasks.done, 1);
      expect(chat.agentTasks.total, 2);
      expect(
        chat.messages.any(
          (message) =>
              message['role'] == 'assistant' &&
              '${message['content']}'.contains('PUBLIC_PARTIAL'),
        ),
        isTrue,
      );

      gateway.emit(
        'tool.complete',
        sessionId: 'runtime-midtool-1',
        payload: const {'tool_id': 'call-long', 'name': 'terminal'},
      );
      await _waitUntil(() => current() == null);
    },
  );

  for (final resumedStatus in const <String?>['completed', null]) {
    test('non-idempotent long outage adopts durable final after '
        '${resumedStatus ?? 'plain idle'} resume without takeover', () async {
      const storedId = 'session-nonidem-long-outage';
      const prompt = 'sleep 70 then answer';
      const finalAnswer = 'durable final after long outage';
      final gateway = _NonIdempotentLifecycleGateway(storedId)
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-lightweight-viewer',
          storedSessionId: storedId,
          created: false,
          running: false,
          status: resumedStatus,
        );
      var durableReads = 0;
      final chat = _recoverableChat(
        'nonidem-long-outage-${resumedStatus ?? 'plain'}',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
          Duration(milliseconds: 2),
          Duration(milliseconds: 4),
          Duration(milliseconds: 8),
          Duration(milliseconds: 15),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          durableReads += 1;
          if (!gateway.networkAvailable) {
            throw const SocketException('durable transcript unavailable');
          }
          return const [
            {
              'message_id': 'nonidem-outage-user',
              'role': 'user',
              'content': prompt,
            },
            {
              'message_id': 'nonidem-outage-final',
              'role': 'assistant',
              'content': finalAnswer,
            },
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      expect(gateway, isNot(isA<HermesDesktopIdempotentGateway>()));
      expect(gateway.submitCalls, 1);
      final createsBeforeOutage = gateway.createForFirstSubmitCalls;
      final resumesBeforeOutage = gateway.resumeExistingCalls;
      final resumeIdsBeforeOutage = gateway.resumeExistingStoredIds.length;

      gateway.networkAvailable = false;
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(gateway.connectCalls, greaterThanOrEqualTo(8));
      expect(durableReads, 1);

      gateway
        ..networkAvailable = true
        ..restoredFailuresRemaining = 1;
      chat.requestImmediateTransportRecovery();
      await _waitUntil(() => chat.state == ChatPipelineState.completed);

      expect(gateway.rosterResumeCalls, 1);
      expect(gateway.resumeExistingCalls, resumesBeforeOutage + 1);
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.assistantContent, finalAnswer);
      expect(
        chat.messages.where((message) => message['content'] == finalAnswer),
        hasLength(1),
      );
      expect(
        chat.messages.where((message) => message['content'] == prompt),
        hasLength(1),
      );
      expect(gateway.resumeExistingStoredIds.skip(resumeIdsBeforeOutage), [
        storedId,
      ]);
      expect(gateway.submitCalls, 1);
      expect(gateway.createForFirstSubmitCalls, createsBeforeOutage);
      expect(gateway.recoveryCommits, 0);
      expect(chat.desktopRuntimeSessionId, isNull);

      final connects = gateway.connectCalls;
      final resumes = gateway.resumeExistingCalls;
      chat.requestImmediateTransportRecovery();
      await chat.reconcileAfterResume();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(gateway.connectCalls, connects);
      expect(gateway.resumeExistingCalls, resumes);
      expect(chat.state, ChatPipelineState.completed);
      expect(
        chat.messages.where((message) => message['content'] == finalAnswer),
        hasLength(1),
      );
      expect(gateway.submitCalls, 1);
    });
  }

  test(
    'non-idempotent running snapshot reattaches after capped outage',
    () async {
      const storedId = 'session-nonidem-running';
      const prompt = 'keep working after reconnect';
      final gateway = _NonIdempotentLifecycleGateway(storedId)
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-nonidem-running-recovered',
          storedSessionId: storedId,
          created: false,
          inflight: DesktopInflightTurn(
            user: prompt,
            assistant: 'partial after reconnect',
            streaming: true,
          ),
          running: true,
          status: 'running',
        );
      final chat = _recoverableChat(
        'nonidem-running',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
          Duration(milliseconds: 15),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async => const [],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      final createsBeforeOutage = gateway.createForFirstSubmitCalls;
      final resumeIdsBeforeOutage = gateway.resumeExistingStoredIds.length;
      gateway.networkAvailable = false;
      gateway.drop();
      await _waitUntil(() => gateway.connectCalls >= 5);
      gateway
        ..networkAvailable = true
        ..restoredFailuresRemaining = 1;
      chat.requestImmediateTransportRecovery();

      await _waitUntil(
        () =>
            chat.desktopRuntimeSessionId == 'runtime-nonidem-running-recovered',
      );
      expect(chat.state, ChatPipelineState.streaming);
      expect(chat.assistantContent, 'partial after reconnect');
      expect(gateway.rosterResumeCalls, 1);
      expect(gateway.recoveryCommits, 1);
      expect(gateway.resumeExistingStoredIds.skip(resumeIdsBeforeOutage), [
        storedId,
      ]);
      expect(gateway.submitCalls, 1);
      expect(gateway.createForFirstSubmitCalls, createsBeforeOutage);
    },
  );

  // Pixel 29/09 21:40: el socket seguía vivo, el servidor terminó el turno y
  // cada resume devolvía `running=false` sin mensajes (`messages_omitted`).
  // La recuperación se quedaba en «Conexión perdida — reconectando…» y
  // «Trabajando…» para siempre, releyendo el transcript cada pocos segundos.
  for (final (firstLossWhileRunning, socketStaysOpen) in const [
    (false, true),
    (true, true),
    (false, false),
    (true, false),
  ]) {
    test('turno propio terminado durante la pérdida converge y deja conectado '
        '(pérdida previa en curso: $firstLossWhileRunning, '
        'socket abierto: $socketStaysOpen)', () async {
      const storedId = 'session-finished-while-lost';
      const prompt =
          'mensaje largo que termina mientras el chat está '
          'desconectado, con varias frases.';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var serverFinished = false;
      final chat = _recoverableChat(
        'finished-while-lost-$firstLossWhileRunning',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          return [
            const {
              'message_id': 'finished-user',
              'role': 'user',
              'content': prompt,
            },
            if (serverFinished)
              const {
                'message_id': 'finished-final',
                'role': 'assistant',
                'content': 'respuesta final durable',
              },
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: '$prompt\n',
        model: 'hermes-agent',
        history: const [],
      );
      if (firstLossWhileRunning) {
        // Primera pérdida con el turno aún en curso: se re-adopta el inflight.
        gateway.recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-finished-running',
          storedSessionId: storedId,
          created: false,
          inflight: DesktopInflightTurn(
            user: prompt,
            assistant: 'parcial',
            streaming: true,
          ),
          running: true,
          status: 'running',
        );
        gateway.drop();
        await _waitUntil(
          () => chat.desktopRuntimeSessionId == 'runtime-finished-running',
        );
      }
      // El servidor termina el turno; el resume ya no trae mensajes.
      serverFinished = true;
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-finished-idle',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      if (socketStaysOpen) {
        gateway.loseStreamKeepingSocket();
      } else {
        gateway.drop();
      }

      await _waitUntil(
        () =>
            (chat.state == ChatPipelineState.completed &&
                chat.transportStatus.isConnected) ||
            loaderCalls > 25,
      );
      expect(
        loaderCalls,
        lessThanOrEqualTo(25),
        reason: 'recovery must not poll the transcript forever',
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.transportStatus.state, ChatTransportState.connected);
      expect(
        chat.messages.where(
          (message) =>
              message['role'] == 'user' && message['content'] == prompt,
        ),
        hasLength(1),
        reason: 'the optimistic prompt and its durable row are one turn',
      );
      expect(
        chat.messages.where(
          (message) => message['content'] == 'respuesta final durable',
        ),
        hasLength(1),
      );
    });
  }

  // rl1215: during the network switch Hermes finished the phone's turn and
  // then ran a runtime-event turn (a background process completed). The
  // durable tail after the phone's prompt now holds an editorial
  // `process_complete` user row. Terminal authority rejected that tail
  // (`invalidRole`), so every idle snapshot ended in durable_pending and the
  // chat re-read /messages forever while showing "connection lost".
  for (final editorialKind in const [
    'process_complete',
    'async_delegation_complete',
  ]) {
    test('rl1215 idle recovery adopts a transcript that ends in a '
        '$editorialKind turn', () async {
      const storedId = 'session-rl1215-runtime-event';
      const prompt = 'genera las poses que faltan';
      const firstAnswer = 'respuesta del turno del teléfono';
      const eventAnswer = 'respuesta al proceso terminado';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var serverFinished = false;
      final chat = _recoverableChat(
        'rl1215-runtime-event-$editorialKind',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          return [
            const {'id': 101, 'role': 'user', 'content': prompt},
            if (serverFinished) ...[
              const {'id': 102, 'role': 'assistant', 'content': firstAnswer},
              {
                'id': 103,
                'role': 'user',
                'display_kind': editorialKind,
                'content': '[IMPORTANT: background work finished]',
              },
              const {'id': 104, 'role': 'assistant', 'content': eventAnswer},
            ],
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      serverFinished = true;
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-event-idle',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            (chat.state == ChatPipelineState.completed &&
                chat.transportStatus.isConnected) ||
            loaderCalls > 25,
      );
      expect(
        loaderCalls,
        lessThanOrEqualTo(3),
        reason: 'an idle server must converge without polling /messages',
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      expect(chat.transportStatus.state, ChatTransportState.connected);
      for (final text in const [prompt, firstAnswer, eventAnswer]) {
        expect(
          chat.messages.where((message) => message['content'] == text),
          hasLength(1),
          reason: text,
        );
      }
      expect(gateway.submitCalls, 1);
    });
  }

  // rl1215 (review): the editorial-row relaxation is gated by serverIdle.
  // The first adoption attempt runs right after reconnect, before any fresh
  // snapshot, and must keep the strict verdict: a `process_complete` row in
  // the tail while the server may still be running the turn is not proof
  // that the phone's turn ended. Only an idle snapshot may relax it.
  for (final editorialKind in const [
    'process_complete',
    'async_delegation_complete',
  ]) {
    test('rl1215 a running server never lets an editorial tail settle the '
        'turn ($editorialKind)', () {
      fakeAsync((async) {
        const storedId = 'session-rl1215-running';
        const prompt = 'genera las poses que faltan';
        const partialAnswer = 'respuesta parcial antes del evento';
        final gateway = _NonIdempotentLifecycleGateway(storedId);
        var loaderCalls = 0;
        var tailVisible = false;
        final chat = _recoverableChat(
          'rl1215-running-$editorialKind',
          gateway,
          desktopRecoveryBackoff: const [
            Duration.zero,
            Duration(milliseconds: 1),
          ],
          desktopRecoveryRandom: () => 1.0,
          storedMessageLoader: (_, _) async {
            loaderCalls++;
            return [
              const {'id': 201, 'role': 'user', 'content': prompt},
              if (tailVisible) ...[
                const {
                  'id': 202,
                  'role': 'assistant',
                  'content': partialAnswer,
                },
                {
                  'id': 203,
                  'role': 'user',
                  'display_kind': editorialKind,
                  'content': '[IMPORTANT: background work finished]',
                },
                const {
                  'id': 204,
                  'role': 'assistant',
                  'content': 'respuesta al evento',
                },
              ],
            ];
          },
        );

        // Every change is checked against the server state of that moment,
        // so a wrong adoption is caught whenever it lands, however late.
        var serverRunning = true;
        final completedWhileRunning = <int>[];
        var completedAfterIdleSnapshot = false;
        var resumesAtIdle = -1;
        final sub = chat.changes.listen((_) {
          if (chat.state != ChatPipelineState.completed) return;
          if (serverRunning) completedWhileRunning.add(loaderCalls);
          if (!serverRunning && gateway.resumeExistingCalls > resumesAtIdle) {
            completedAfterIdleSnapshot = true;
          }
        });

        void settle(bool Function() done, String what) {
          for (var step = 0; step < 2000 && !done(); step++) {
            async.elapse(const Duration(milliseconds: 10));
          }
          expect(done(), isTrue, reason: what);
        }

        chat.send(fullText: prompt, model: 'hermes-agent', history: const []);
        async.flushMicrotasks();
        tailVisible = true;
        gateway.recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-rl1215-running',
          storedSessionId: storedId,
          created: false,
          messagesProvided: false,
          running: true,
          status: 'running',
        );

        // Three losses while the server keeps running: each runs the
        // pre-snapshot adoption attempt and reads a fresh running snapshot.
        for (var cycle = 1; cycle <= 3; cycle++) {
          final readsBefore = loaderCalls;
          final resumesBefore = gateway.resumeExistingCalls;
          gateway.failWith(
            const SocketException('Connection attempt cancelled'),
          );
          settle(
            () =>
                loaderCalls > readsBefore &&
                gateway.resumeExistingCalls > resumesBefore &&
                chat.transportStatus.isConnected,
            'cycle $cycle recovered on a running snapshot',
          );
        }
        // The server keeps running for a long while; nothing may settle it.
        async.elapse(const Duration(minutes: 10));
        expect(completedWhileRunning, isEmpty);
        expect(chat.state, isNot(ChatPipelineState.completed));
        expect(
          chat.messages.where((m) => m['content'] == partialAnswer),
          isEmpty,
          reason: 'the durable tail must not be adopted while running',
        );

        // Only an explicit idle snapshot may settle the turn.
        serverRunning = false;
        resumesAtIdle = gateway.resumeExistingCalls;
        gateway.recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-rl1215-idle',
          storedSessionId: storedId,
          created: false,
          messagesProvided: false,
          running: false,
          status: 'idle',
        );
        gateway.failWith(const SocketException('Connection attempt cancelled'));
        settle(
          () => chat.state == ChatPipelineState.completed,
          'the idle snapshot settles the turn',
        );
        expect(completedWhileRunning, isEmpty);
        expect(completedAfterIdleSnapshot, isTrue);
        expect(
          chat.messages.where((m) => m['content'] == partialAnswer),
          hasLength(1),
        );
        expect(gateway.submitCalls, 1);

        sub.cancel();
        chat.dispose();
        async.flushTimers();
      });
    });
  }

  // rl1215 (external review): the editorial relaxation may only settle a
  // turn whose runtime-event turn already has its durable assistant reply.
  // `[prompt, older reply, process_complete]` must not be reduced to
  // `[prompt, older reply]` and closed: the event's reply has not landed yet
  // and adopting now would drop it. Recovery must wait for it.
  for (final editorialKind in const [
    'process_complete',
    'async_delegation_complete',
  ]) {
    test('rl1215 idle recovery waits for the reply of a trailing '
        '$editorialKind row', () async {
      const storedId = 'session-rl1215-orphan-editorial';
      const prompt = 'genera las poses que faltan';
      const firstAnswer = 'respuesta del turno del teléfono';
      const eventAnswer = 'respuesta tardía al proceso terminado';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var serverFinished = false;
      var readsAfterLoss = 0;
      final chat = _recoverableChat(
        'rl1215-orphan-editorial-$editorialKind',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          if (serverFinished) readsAfterLoss++;
          return [
            const {'id': 101, 'role': 'user', 'content': prompt},
            if (serverFinished) ...[
              const {'id': 102, 'role': 'assistant', 'content': firstAnswer},
              {
                'id': 103,
                'role': 'user',
                'display_kind': editorialKind,
                'content': '[IMPORTANT: background work finished]',
              },
              // The event's reply becomes durable only on the third read.
              if (readsAfterLoss >= 3)
                const {'id': 104, 'role': 'assistant', 'content': eventAnswer},
            ],
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      serverFinished = true;
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-orphan-editorial',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.awaitingDurableTurnRecovery ||
            loaderCalls > 25,
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.isStreaming, isFalse);
      for (final text in const [prompt, firstAnswer, eventAnswer]) {
        expect(
          chat.messages.where((message) => message['content'] == text),
          hasLength(1),
          reason: '$text must be adopted exactly once',
        );
      }
      expect(gateway.submitCalls, 1);
    });
  }

  // Follow-up to b483d2d (external review residual): the idle relaxation
  // must drop every runtime-event row after the phone's prompt, not only the
  // first. Two runtime-event turns that both landed while the phone was away
  // must still adopt the whole transcript in one read; dropping only the
  // first editorial row leaves a foreign user role and recovery polls again.
  for (final kinds in const [
    ['process_complete', 'process_complete'],
    ['process_complete', 'async_delegation_complete'],
    ['async_delegation_complete', 'process_complete'],
  ]) {
    test('rl1215 idle recovery adopts a transcript ending in two runtime-event '
        'turns (${kinds.join(' + ')})', () async {
      const storedId = 'session-rl1215-two-runtime-events';
      const prompt = 'lanza los dos procesos';
      const firstAnswer = 'procesos lanzados';
      const eventAnswers = ['primer proceso listo', 'segundo proceso listo'];
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var serverFinished = false;
      final chat = _recoverableChat(
        'rl1215-two-runtime-events-${kinds.join('-')}',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          return [
            const {'id': 101, 'role': 'user', 'content': prompt},
            if (serverFinished) ...[
              const {'id': 102, 'role': 'assistant', 'content': firstAnswer},
              for (var index = 0; index < kinds.length; index++) ...[
                {
                  'id': 103 + index * 2,
                  'role': 'user',
                  'display_kind': kinds[index],
                  'content': '[IMPORTANT: background work $index finished]',
                },
                {
                  'id': 104 + index * 2,
                  'role': 'assistant',
                  'content': eventAnswers[index],
                },
              ],
            ],
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      serverFinished = true;
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-two-events-idle',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.awaitingDurableTurnRecovery ||
            loaderCalls > 25,
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(
        loaderCalls,
        lessThanOrEqualTo(3),
        reason: 'an idle server must converge without polling /messages',
      );
      for (final text in [prompt, firstAnswer, ...eventAnswers]) {
        expect(
          chat.messages.where((message) => message['content'] == text),
          hasLength(1),
          reason: '$text must be adopted exactly once',
        );
      }
      // chat.messages is newest first: the chronological order must hold.
      final order = [
        for (final text in [prompt, firstAnswer, ...eventAnswers])
          chat.messages.indexWhere((message) => message['content'] == text),
      ];
      expect(order, orderedEquals([...order]..sort((a, b) => b - a)));
      expect(gateway.submitCalls, 1);
    });
  }

  // rl1215 (Pixel 02/10, 94 attempts, 265 GET /messages in 15 min): an idle
  // server whose transcript never proves this turn's final answer kept the
  // chat in "connection lost" + "working" and re-read the whole transcript
  // every few seconds until the app was killed. An idle server is
  // authoritative: after a bounded number of re-reads the turn must settle
  // with its prompt kept once and a retry affordance, polling must stop and
  // the transport must read as connected.
  for (final promptStored in const [true, false]) {
    test('rl1215 idle server without a provable final stops polling '
        '(prompt stored: $promptStored)', () async {
      const storedId = 'session-rl1215-idle-unprovable';
      const prompt = 'mensaje enviado justo al cambiar de red';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var sent = false;
      final chat = _recoverableChat(
        'rl1215-idle-unprovable-$promptStored',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          return [
            const {'id': 201, 'role': 'user', 'content': 'turno anterior'},
            const {'id': 202, 'role': 'assistant', 'content': 'hecho'},
            if (promptStored && sent)
              const {'id': 203, 'role': 'user', 'content': prompt},
          ];
        },
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-unprovable-idle',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      sent = true;
      final readsBeforeLoss = loaderCalls;
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            (!chat.isStreaming &&
                chat.state != ChatPipelineState.connecting &&
                chat.transportStatus.isConnected) ||
            loaderCalls - readsBeforeLoss > 40,
      );
      final readsAtSettle = loaderCalls - readsBeforeLoss;
      expect(
        readsAtSettle,
        // dp-A: +1, the single transcript re-read after settling.
        lessThanOrEqualTo(5),
        reason: 'an idle server bounds the transcript re-reads',
      );
      // dp-A: settled without «No se pudo recuperar el turno».
      expect(
        chat.messages.where(
          (m) =>
              m['content'] ==
              'No se pudo recuperar el turno. Inténtalo de nuevo.',
        ),
        isEmpty,
      );
      expect(chat.isStreaming, isFalse);
      expect(chat.sending, isFalse);
      expect(chat.transportStatus.state, ChatTransportState.connected);
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(
        chat.messages.where(
          (message) =>
              message['role'] == 'user' && message['content'] == prompt,
        ),
        hasLength(1),
        reason: 'the prompt stays exactly once, never lost or duplicated',
      );
      expect(gateway.submitCalls, 1);

      // Polling stopped for good.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(loaderCalls - readsBeforeLoss, readsAtSettle);
      expect(chat.transportStatus.state, ChatTransportState.connected);
    });
  }

  // Follow-up to 7d9d1b6: only a complete, inconclusive transcript read is a
  // proof that the idle server cannot confirm the turn. A /messages read that
  // throws or times out proved nothing, so transient failures must never
  // spend the idle budget: the turn must still adopt its durable answer once
  // a read succeeds, and must give up only after three complete reads.
  for (final failure in const ['throws', 'times out']) {
    test('rl1215 idle recovery counts only complete transcript reads '
        '(read $failure)', () async {
      const storedId = 'session-rl1215-idle-transient';
      const prompt = 'mensaje con lecturas fallidas';
      const answer = 'respuesta durable final';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var failingReads = 0;
      var completeReads = 0;
      var answerStored = false;
      var sent = false;
      final chat = _recoverableChat(
        'rl1215-idle-transient-$failure',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 80),
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          if (failingReads > 0) {
            failingReads--;
            if (failure == 'throws') {
              throw const SocketException('read failed');
            }
            await Future<void>.delayed(const Duration(milliseconds: 400));
            throw const SocketException('late read');
          }
          if (sent) completeReads++;
          return [
            const {'id': 301, 'role': 'user', 'content': 'turno anterior'},
            const {'id': 302, 'role': 'assistant', 'content': 'hecho'},
            if (sent) const {'id': 303, 'role': 'user', 'content': prompt},
            if (answerStored)
              const {'id': 304, 'role': 'assistant', 'content': answer},
          ];
        },
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-idle-transient',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      sent = true;
      // The first read and the next three idle re-reads all fail; the fifth
      // read is the first one that sees the durable answer.
      failingReads = 4;
      answerStored = true;
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            (!chat.isStreaming &&
                chat.state != ChatPipelineState.connecting &&
                chat.transportStatus.isConnected) ||
            loaderCalls > 60,
        timeout: const Duration(seconds: 6),
      );
      expect(
        chat.awaitingDurableTurnRecovery,
        isFalse,
        reason: 'failed reads are not proofs; the durable answer is adopted',
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(
        chat.messages.where(
          (m) => m['role'] == 'assistant' && m['content'] == answer,
        ),
        hasLength(1),
      );
      expect(
        chat.messages.where(
          (m) => m['role'] == 'user' && m['content'] == prompt,
        ),
        hasLength(1),
      );
      expect(completeReads, 1);
      expect(gateway.submitCalls, 1);
    });
  }

  // Follow-up to 7d9d1b6: the idle budget is exactly three complete reads
  // judged against an idle snapshot, after the first unconditional read.
  test(
    'rl1215 idle recovery gives up after exactly three idle proofs',
    () async {
      const storedId = 'session-rl1215-idle-budget';
      const prompt = 'mensaje sin prueba durable';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var loaderCalls = 0;
      var failingReads = 0;
      var sent = false;
      final chat = _recoverableChat(
        'rl1215-idle-budget',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          loaderCalls++;
          if (failingReads > 0) {
            failingReads--;
            throw const SocketException('read failed');
          }
          return [
            const {'id': 401, 'role': 'user', 'content': 'turno anterior'},
            const {'id': 402, 'role': 'assistant', 'content': 'hecho'},
            if (sent) const {'id': 403, 'role': 'user', 'content': prompt},
          ];
        },
      );
      addTearDown(chat.dispose);
      await chat.loadMessages();
      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-idle-budget',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      sent = true;
      failingReads = 2;
      final readsBeforeLoss = loaderCalls;
      gateway.failWith(const SocketException('Connection attempt cancelled'));

      await _waitUntil(
        () =>
            (!chat.isStreaming &&
                chat.state != ChatPipelineState.connecting &&
                chat.transportStatus.isConnected) ||
            loaderCalls - readsBeforeLoss > 40,
      );
      // The unconditional first read and the first idle re-read fail; only
      // the three complete idle reads that follow spend the budget.
      // dp-A: +1, the single transcript re-read after settling.
      expect(loaderCalls - readsBeforeLoss, 6);
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(
        chat.messages.where(
          (m) => m['role'] == 'user' && m['content'] == prompt,
        ),
        hasLength(1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(loaderCalls - readsBeforeLoss, 6);
    },
  );

  // rl1215: a Wi-Fi/cellular switch drops the socket with "Connection
  // attempt cancelled" while the turn keeps running on the server. The first
  // recovery attempt on the new path must re-adopt the live turn, so the
  // transport is back before the 3 s grace of the connection row elapses and
  // the transcript is not re-read on every attempt.
  test('rl1215 network switch mid-turn re-adopts the running turn in one '
      'attempt', () async {
    const storedId = 'session-rl1215-switch';
    const prompt = 'sigue trabajando mientras cambio de red';
    final gateway = _NonIdempotentLifecycleGateway(storedId);
    var loaderCalls = 0;
    final chat = _recoverableChat(
      'rl1215-switch',
      gateway,
      desktopRecoveryRandom: () => 1.0,
      storedMessageLoader: (_, _) async {
        loaderCalls++;
        return const [];
      },
    );
    addTearDown(chat.dispose);

    await chat.send(fullText: prompt, model: 'hermes-agent', history: const []);
    gateway.recoverySnapshot = DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-rl1215-new-path',
      storedSessionId: storedId,
      created: false,
      inflight: DesktopInflightTurn(
        user: prompt,
        assistant: 'parcial en la red nueva',
        streaming: true,
      ),
      running: true,
      status: 'running',
    );
    final connectsBefore = gateway.connectCalls;
    final readsBefore = loaderCalls;
    final lostAt = DateTime.now();
    gateway.failWith(const SocketException('Connection attempt cancelled'));

    await _waitUntil(
      () => chat.desktopRuntimeSessionId == 'runtime-rl1215-new-path',
    );
    expect(
      DateTime.now().difference(lostAt),
      lessThan(chatConnectionActiveGraceForTest),
      reason: 'the loss never outlives the connection row grace',
    );
    expect(chat.state, ChatPipelineState.streaming);
    expect(chat.transportStatus.state, ChatTransportState.connected);
    expect(gateway.connectCalls - connectsBefore, 1);
    expect(gateway.rosterResumeCalls, 1);
    expect(loaderCalls - readsBefore, lessThanOrEqualTo(1));
    expect(
      chat.messages.where(
        (message) => message['role'] == 'user' && message['content'] == prompt,
      ),
      hasLength(1),
    );
    expect(gateway.submitCalls, 1);
  });

  // Captured from the real-gateway E2E lane (hermes serve, TCP cut after the
  // first `message.delta`): the live assistant row already holds streamed
  // text and reasoning when the socket drops, and the reconnect
  // `session.resume` reports the same turn as `inflight` with
  // `messages_omitted`. The inflight is the local open turn: it must stream
  // into the existing prompt/reply instead of painting a second pair.
  test('ms1215 a mid-stream cut adopts the resume inflight into the local '
      'open turn instead of painting a second prompt and reply', () async {
    const storedId = 'e2e-chat-05';
    const prompt = '[E2E:SLOW:k1] please';
    const runtimeId = '0d3f0c47';
    const durableReply =
        'slow reply k1 dolor sit amet dolor sit amet dolor sit amet';
    final gateway = _NonIdempotentLifecycleGateway(storedId);
    var durableTurnStored = false;
    final chat = _recoverableChat(
      'ms1215-midstream',
      gateway,
      desktopRecoveryRandom: () => 1.0,
      storedMessageLoader: (_, _) async => [
        {'id': 309, 'role': 'user', 'content': 'hello e2e-chat-05'},
        {'id': 310, 'role': 'assistant', 'content': 'hi from e2e-chat-05'},
        if (durableTurnStored) ...[
          {'id': 325, 'role': 'user', 'content': prompt},
          {'id': 326, 'role': 'assistant', 'content': durableReply},
        ],
      ],
    );
    addTearDown(chat.dispose);
    SharedPreferences.setMockInitialValues({});

    await chat.loadMessages();
    expect(chat.messages, hasLength(2));
    await chat.send(fullText: prompt, model: 'hermes-agent', history: const []);
    final liveRuntime = chat.desktopRuntimeSessionId!;
    gateway
      ..emit('message.start', sessionId: liveRuntime)
      ..emit(
        'thinking.delta',
        sessionId: liveRuntime,
        payload: const {'text': '(¬_¬) processing...'},
      )
      ..emit(
        'message.delta',
        sessionId: liveRuntime,
        payload: const {'text': 'slow reply'},
      );
    await _waitUntil(
      () => chat.messages.any(
        (m) => m['role'] == 'assistant' && m['content'] == 'slow reply',
      ),
    );

    // Frame #11 of the captured reconnect: running, messages omitted.
    gateway.recoverySnapshot = DesktopSessionSnapshot(
      runtimeSessionId: runtimeId,
      storedSessionId: storedId,
      created: false,
      messagesProvided: false,
      messageCount: 2,
      inflight: DesktopInflightTurn(
        user: prompt,
        assistant: 'slow reply k1 dolor sit amet',
        streaming: true,
      ),
      running: true,
      status: 'working',
    );
    gateway.failWith(const SocketException('Connection reset by peer'));
    await _waitUntil(() => chat.desktopRuntimeSessionId == runtimeId);

    List<Map<String, dynamic>> users() => chat.messages
        .where((m) => m['role'] == 'user' && m['content'] == prompt)
        .toList();
    List<Map<String, dynamic>> replies() => chat.messages
        .where(
          (m) =>
              m['role'] == 'assistant' &&
              '${m['content']}'.startsWith('slow reply'),
        )
        .toList();
    expect(users(), hasLength(1), reason: 'the prompt is painted once');
    expect(replies(), hasLength(1), reason: 'one reply row for the turn');
    expect(chat.state, ChatPipelineState.streaming);

    // The replayed tail streams into that same reply and the turn ends.
    gateway.emit(
      'message.delta',
      sessionId: runtimeId,
      payload: const {'text': ' dolor sit amet'},
    );
    durableTurnStored = true;
    gateway.emit(
      'message.complete',
      sessionId: runtimeId,
      payload: const {
        'text': durableReply,
        'status': 'complete',
        'persisted_turn': {
          'row_ids': [325, 326],
          'complete': true,
          'user_row_id': 325,
          'final_assistant_row_id': 326,
        },
      },
    );
    await _waitUntil(
      () => chat.state == ChatPipelineState.completed,
      timeout: const Duration(seconds: 5),
    );
    expect(users(), hasLength(1));
    expect(replies(), hasLength(1));
    expect(replies().single['content'], durableReply);
    expect(chat.messages.where((m) => m['role'] == 'assistant_error'), isEmpty);
    expect(gateway.submitCalls, 1);
  });

  // ms1215 negative control: the streamed reply is only re-opened for the
  // inflight that provably continues it. A runtime turn with another prompt,
  // or whose text does not extend what this client streamed, never wipes the
  // local reply.
  for (final (label, inflightUser, inflightAssistant) in const [
    ('another prompt', 'otro prompt de otra superficie', 'slow reply k1 more'),
    ('a diverging reply', '[E2E:SLOW:k1] please', 'different text'),
  ]) {
    test('ms1215 $label keeps the locally streamed reply', () async {
      const prompt = '[E2E:SLOW:k1] please';
      final gateway = _NonIdempotentLifecycleGateway('ms1215-negative');
      final chat = _recoverableChat(
        'ms1215-negative',
        gateway,
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async => const [
          {'id': 309, 'role': 'user', 'content': 'hello'},
          {'id': 310, 'role': 'assistant', 'content': 'hi'},
        ],
      );
      addTearDown(chat.dispose);
      SharedPreferences.setMockInitialValues({});
      await chat.loadMessages();
      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      gateway.emit(
        'message.delta',
        sessionId: chat.desktopRuntimeSessionId!,
        payload: const {'text': 'slow reply'},
      );
      await _waitUntil(
        () => chat.messages.any((m) => m['content'] == 'slow reply'),
      );
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-ms1215-negative',
        storedSessionId: 'ms1215-negative',
        created: false,
        messagesProvided: false,
        inflight: DesktopInflightTurn(
          user: inflightUser,
          assistant: inflightAssistant,
          streaming: true,
        ),
        running: true,
        status: 'working',
      );
      gateway.failWith(const SocketException('Connection reset by peer'));
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == 'runtime-ms1215-negative',
      );
      expect(
        chat.messages.where(
          (m) => m['role'] == 'assistant' && m['content'] == 'slow reply',
        ),
        hasLength(1),
        reason: 'the locally streamed reply is never erased',
      );
      expect(
        chat.messages.where(
          (m) => m['role'] == 'user' && m['content'] == prompt,
        ),
        isNotEmpty,
      );
    });
  }

  // ms1215 race: turn A finished while the socket was cut, and another
  // surface then started turn B with the same prompt. B's inflight has the
  // same prompt text and a reply that still extends A's streamed prefix, so
  // matching by content would pour B into A. The durable transcript read
  // after the resume shows A closed (its final reply and B's own prompt row
  // follow A's prompt): B is another turn and A's reply must stay as it was.
  test('ms1215 a same-prompt turn B started after A finished during the cut '
      'is not merged into A', () async {
    const storedId = 'ms1215-race';
    const prompt = '[E2E:SLOW:k1] please';
    const aFinal = 'slow reply k1 dolor sit amet (turn A, complete)';
    final gateway = _NonIdempotentLifecycleGateway(storedId);
    var aSubmitted = false;
    var aClosed = false;
    final chat = _recoverableChat(
      'ms1215-race',
      gateway,
      desktopRecoveryRandom: () => 1.0,
      storedMessageLoader: (_, _) async => [
        {'id': 309, 'role': 'user', 'content': 'hello'},
        {'id': 310, 'role': 'assistant', 'content': 'hi'},
        if (aSubmitted) {'id': 325, 'role': 'user', 'content': prompt},
        if (aClosed) ...[
          {'id': 326, 'role': 'assistant', 'content': aFinal},
          {'id': 327, 'role': 'user', 'content': prompt},
        ],
      ],
    );
    addTearDown(chat.dispose);
    SharedPreferences.setMockInitialValues({});
    await chat.loadMessages();
    await chat.send(fullText: prompt, model: 'hermes-agent', history: const []);
    // Hermes writes the user row at prompt.submit.
    aSubmitted = true;
    gateway.emit(
      'message.delta',
      sessionId: chat.desktopRuntimeSessionId!,
      payload: const {'text': 'slow reply'},
    );
    await _waitUntil(
      () => chat.messages.any((m) => m['content'] == 'slow reply'),
    );

    aClosed = true;
    gateway.recoverySnapshot = DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-ms1215-race',
      storedSessionId: storedId,
      created: false,
      messagesProvided: false,
      messageCount: 4,
      inflight: DesktopInflightTurn(
        user: prompt,
        assistant: 'slow reply k1 (turn B)',
        streaming: true,
      ),
      running: true,
      status: 'working',
    );
    gateway.failWith(const SocketException('Connection reset by peer'));
    await _waitUntil(
      () => chat.desktopRuntimeSessionId == 'runtime-ms1215-race',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(
      chat.messages.where(
        (m) => m['role'] == 'assistant' && m['content'] == 'slow reply',
      ),
      hasLength(1),
      reason: "A's streamed reply is not reopened for B",
    );
    expect(
      chat.messages.where((m) => m['role'] == 'user' && m['content'] == prompt),
      isNotEmpty,
      reason: "A's prompt is never dropped",
    );
  });

  // rl1215: once the socket is back and the server answered, recovery is
  // only re-reading the transcript. The chat must not keep saying
  // "connection lost" for that sync.
  test(
    'rl1215 transcript re-sync incierto con socket sano: conectado '
    '(REVISION-4 A)',
    () async {
      const storedId = 'session-rl1215-resync';
      const prompt = 'resincroniza sin decir que no hay conexión';
      final gateway = _NonIdempotentLifecycleGateway(storedId);
      var lossReads = 0;
      var lost = false;
      final held = Completer<void>();
      final heldReached = Completer<void>();
      final chat = _recoverableChat(
        'rl1215-resync',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 1),
        ],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async {
          if (lost && ++lossReads == 2) {
            heldReached.complete();
            await held.future;
          }
          return const [];
        },
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: prompt,
        model: 'hermes-agent',
        history: const [],
      );
      gateway.recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-rl1215-resync',
        storedSessionId: storedId,
        created: false,
        messagesProvided: false,
        running: false,
        status: 'idle',
      );
      lost = true;
      gateway.failWith(const SocketException('Connection attempt cancelled'));
      await heldReached.future.timeout(const Duration(seconds: 5));

      // REVISION-4 A: the socket is up, so the chat says connected while the
      // re-sync reconciles the turn (use-statusbar-items.tsx:376-407).
      expect(gateway.isConnected, isTrue);
      expect(chat.transportStatus.state, ChatTransportState.connected);

      // The network drops again mid re-sync. conn-registry E1: the chat keeps
      // redialling quietly and says «reconnecting», never a red «offline» per
      // failed attempt (Desktop's pill mirrors the socket's `connecting`
      // state while it retries: use-statusbar-items.tsx:376-407; the screen
      // still turns a platform «no network» into offline through the link).
      final dialsBefore = gateway.connectCalls;
      gateway.networkAvailable = false;
      gateway.failWith(const SocketException('Connection attempt cancelled'));
      held.complete();
      await _waitUntil(() => gateway.connectCalls > dialsBefore + 1);
      expect(chat.transportStatus.state, ChatTransportState.reconnecting);
      expect(chat.isStreaming, isTrue);

      gateway.networkAvailable = true;
      await _waitUntil(() => !chat.isStreaming);
      expect(chat.transportStatus.state, ChatTransportState.connected);
      expect(
        chat.messages.where(
          (message) =>
              message['role'] == 'user' && message['content'] == prompt,
        ),
        hasLength(1),
      );
    },
  );

  test(
    'V5 client-owned turn keeps submitted-turn recovery after stream loss',
    () async {
      // The official gateway never publishes `turn_idempotency_v1`. A socket
      // drop mid-turn must still resume the live session and adopt its
      // inflight turn instead of degrading straight to a failed turn.
      final gateway = _LifecycleRecoverableGateway()
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-live-noidem',
          storedSessionId: 'session-live-noidem',
          created: false,
          messagesProvided: true,
          messages: const [],
          inflight: DesktopInflightTurn(
            user: 'sigue vivo sin idempotencia',
            assistant: 'respuesta parcial viva',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'live-noidem',
        gateway,
        turnIdempotencySupported: false,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'sigue vivo sin idempotencia',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('live-noidem', _NoopOutbox()),
      );
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(
        () =>
            chat.assistantContent == 'respuesta parcial viva' ||
            chat.state == ChatPipelineState.failed,
        timeout: const Duration(seconds: 10),
      );

      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(chat.assistantContent, 'respuesta parcial viva');
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(chat.desktopRuntimeSessionId, 'runtime-live-noidem');
      expect(gateway.resumeExistingCalls, resumesBeforeDrop + 1);
      expect(gateway.statusCalls, 0);
    },
  );

  test(
    'release durable read is bounded and never repeats during reconnect',
    () async {
      final transcript = Completer<List<Map<String, dynamic>>>();
      final resume = Completer<DesktopSessionSnapshot>();
      final gateway = _LifecycleRecoverableGateway()
        ..recoveryExistingGate = resume;
      var dropped = false;
      var reads = 0;
      final chat = _recoverableChat(
        'bounded-durable',
        gateway,
        turnIdempotencySupported: false,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 20),
        desktopRecoveryBackoff: const [Duration.zero],
        storedMessageLoader: (_, _) {
          if (!dropped) return Future.value(const []);
          reads++;
          return transcript.future;
        },
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'Question',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('bounded-durable', _NoopOutbox()),
      );
      final resumes = gateway.resumeExistingCalls;
      dropped = true;
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls >= resumes + 2);
      expect(reads, 1);
      chat.dispose();
      transcript.complete(const [
        {'role': 'user', 'content': 'Question'},
        {'role': 'assistant', 'content': 'Late final'},
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(chat.state, isNot(ChatPipelineState.completed));
    },
  );

  test(
    'release profile recovery retires stale runtime and resumes after REST 401',
    () async {
      final gateway = _NativeHistoryRecoveryGateway()
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-recovered',
          storedSessionId: 'session-native-durable',
          created: false,
          messagesProvided: true,
          messageCount: 2,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'role': 'user',
              'text': 'Question',
            })!,
            DesktopSessionMessage.tryParse(const {
              'role': 'assistant',
              'text': 'Native final',
            })!,
          ],
        );
      var restCalls = 0;
      final chat = _recoverableChat(
        'native-durable',
        gateway,
        turnIdempotencySupported: false,
        api: testApiClient(
          baseUrl: 'https://gateway.invalid',
          httpClient: MockClient((_) async {
            restCalls++;
            return http.Response('Unauthorized', 401);
          }),
        ),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'Question',
        model: 'hermes-agent',
        profile: 'builder',
        history: const [],
      );
      expect(chat.isStreaming, isTrue);
      final resumes = gateway.resumeExistingCalls;
      final restBeforeRecovery = restCalls;
      gateway.historyRequests.clear();
      gateway.drop();
      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.state == ChatPipelineState.failed,
      );
      expect(gateway.historyRequests, isEmpty);
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.assistantContent, 'Native final');
      expect(restCalls, greaterThan(restBeforeRecovery));
      expect(gateway.resumeExistingCalls, resumes + 1);
      expect(gateway.submitCalls, 1);
    },
  );

  test(
    'sin turn_idempotency_v1 un GET durable sella el turno sin reanudar el socket',
    () async {
      final recoveryGate = Completer<DesktopSessionSnapshot>();
      final gateway = _LifecycleRecoverableGateway()
        ..recoveryExistingGate = recoveryGate
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-rest-first',
          storedSessionId: 'session-rest-first-noidem',
          created: false,
          messagesProvided: true,
          messages: const [],
          inflight: DesktopInflightTurn(user: 'dame noticias', streaming: true),
          running: true,
        );
      final api = _CompletedTranscriptApi(const [
        {
          'message_id': 'rest-first-user',
          'role': 'user',
          'content': 'dame noticias',
        },
        {
          'message_id': 'rest-first-assistant',
          'role': 'assistant',
          'content': 'Aquí están las noticias.',
        },
      ]);
      final chat = _recoverableChat(
        'rest-first-noidem',
        gateway,
        api: api,
        turnIdempotencySupported: false,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'dame noticias',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('rest-first-noidem', _NoopOutbox()),
      );
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      expect(chat.isStreaming, isTrue);
      gateway.drop();
      await _waitUntil(
        () => chat.state == ChatPipelineState.completed,
        timeout: const Duration(seconds: 5),
      );

      expect(chat.assistantContent, 'Aquí están las noticias.');
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(api.calls, greaterThan(0));
      expect(gateway.resumeExistingCalls, resumesBeforeDrop);
      expect(recoveryGate.isCompleted, isFalse);
      expect(gateway.statusCalls, 0);
      expect(
        chat.messages.any(
          (message) => message['content'].toString().contains('StateError'),
        ),
        isFalse,
      );
    },
  );

  test(
    'sin turn_idempotency_v1 un resume sin snapshot sigue degradando honesto',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'binding-noidem',
        gateway,
        turnIdempotencySupported: false,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'sin evidencia del servidor',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('binding-noidem', _NoopOutbox()),
      );
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(
        () => chat.awaitingDurableTurnRecovery,
        timeout: const Duration(seconds: 10),
      );

      expect(chat.awaitingDurableTurnRecovery, isTrue);
      expect(gateway.resumeExistingCalls, resumesBeforeDrop + 1);
      expect(gateway.statusCalls, 0);
    },
  );

  test(
    'viewer terminal parcial sin cobertura espera autoridad de roster',
    () async {
      var transcriptCalls = 0;
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-partial-1',
          storedSessionId: 'session-terminal-partial',
          created: false,
          messagesProvided: true,
          messages: const [],
          inflight: DesktopInflightTurn(
            user: 'termina con snapshot parcial',
            assistant: 'respuesta local incompleta',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-partial-2',
          storedSessionId: 'session-terminal-partial',
          created: false,
          messagesProvided: true,
          messageCount: 300,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-partial-user',
              'role': 'user',
              'content': 'termina con snapshot parcial',
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-partial-answer',
              'role': 'assistant',
              'content': 'respuesta durable definitiva',
            })!,
          ],
          running: false,
          status: 'completed',
        );
      final chat = _recoverableChat(
        'terminal-partial',
        gateway,
        storedMessageLoader: (_, _) async {
          if (transcriptCalls++ == 0) return const [];
          return const [
            {
              'message_id': 'terminal-partial-user',
              'role': 'user',
              'content': 'termina con snapshot parcial',
            },
            {
              'message_id': 'terminal-partial-answer',
              'role': 'assistant',
              'content': 'respuesta durable definitiva',
            },
          ];
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 300);
      expect(chat.assistantContent, 'respuesta local incompleta');

      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(
        () => gateway.resumeExistingCalls == resumesBeforeDrop + 1,
      );

      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(chat.isStreaming, isTrue);
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(transcriptCalls, 1);
      expect(
        chat.messages.any(
          (message) => message['content'] == 'respuesta local incompleta',
        ),
        isTrue,
      );
      expect(
        chat.messages.any(
          (message) => message['content'] == 'respuesta durable definitiva',
        ),
        isFalse,
      );
      expect(
        chat.messages.any((message) => message['role'] == 'assistant_error'),
        isFalse,
      );
    },
  );

  test(
    'viewer terminal parcial sin user conserva el prompt y espera roster',
    () async {
      var transcriptCalls = 0;
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-no-user-1',
          storedSessionId: 'session-terminal-no-user',
          created: false,
          messagesProvided: true,
          messages: const [],
          inflight: DesktopInflightTurn(
            user: 'prompt que no puede desaparecer',
            assistant: 'parcial todavía visible',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-no-user-2',
          storedSessionId: 'session-terminal-no-user',
          created: false,
          messagesProvided: true,
          messageCount: 300,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-no-user-final',
              'role': 'assistant',
              'content': 'final cuya página omitió el user',
            })!,
          ],
          running: false,
          status: 'completed',
        );
      final chat = _recoverableChat(
        'terminal-no-user',
        gateway,
        storedMessageLoader: (_, _) {
          transcriptCalls++;
          return Future.value(const []);
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(
        () => gateway.resumeExistingCalls == resumesBeforeDrop + 1,
      );

      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(chat.isStreaming, isTrue);
      expect(
        chat.messages.any(
          (message) => message['content'] == 'prompt que no puede desaparecer',
        ),
        isTrue,
      );
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(transcriptCalls, 1);
      expect(
        chat.messages.any((message) => message['role'] == 'assistant_error'),
        isFalse,
      );
    },
  );

  test(
    'viewer terminal parcial con tool espera roster sin promover transcript',
    () async {
      var transcriptCalls = 0;
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-tool-tail-1',
          storedSessionId: 'session-terminal-tool-tail',
          created: false,
          messagesProvided: true,
          messages: const [],
          inflight: DesktopInflightTurn(
            user: 'espera el assistant final',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-tool-tail-2',
          storedSessionId: 'session-terminal-tool-tail',
          created: false,
          messagesProvided: true,
          messageCount: 300,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-tool-tail-user',
              'role': 'user',
              'content': 'espera el assistant final',
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-tool-tail-call',
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': 'call-intermediate',
                  'function': {'name': 'search', 'arguments': '{}'},
                },
              ],
            })!,
            DesktopSessionMessage.tryParse(const {
              'message_id': 'terminal-tool-tail-result',
              'role': 'tool',
              'tool_call_id': 'call-intermediate',
              'content': 'resultado aún intermedio',
            })!,
          ],
          running: false,
          status: 'completed',
        );
      final chat = _recoverableChat(
        'terminal-tool-tail',
        gateway,
        storedMessageLoader: (_, _) {
          transcriptCalls++;
          return Future.value(const []);
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(
        () => gateway.resumeExistingCalls == resumesBeforeDrop + 1,
      );

      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(chat.isStreaming, isTrue);
      expect(chat.awaitingDurableTurnRecovery, isFalse);
      expect(transcriptCalls, 1);
      expect(
        chat.messages.any(
          (message) => message['content'] == 'assistant final ya durable',
        ),
        isFalse,
      );
      expect(
        chat.messages.any((message) => message['role'] == 'assistant_error'),
        isFalse,
      );
    },
  );

  test('snapshot fallido de recovery no expone el error técnico', () async {
    const secret = '/home/private-user/session-token';
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-private-failure-1',
        storedSessionId: 'session-private-failure',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'message_id': 'private-failure-user',
            'role': 'user',
            'content': 'turno privado',
          })!,
        ],
        inflight: DesktopInflightTurn(user: 'turno privado', streaming: true),
        running: true,
      )
      ..recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-private-failure-2',
        storedSessionId: 'session-private-failure',
        created: false,
        messagesProvided: false,
        inflight: DesktopInflightTurn(
          user: 'turno privado',
          error: 'StateError: $secret',
          status: 'error',
          recoverable: true,
        ),
        running: false,
        status: 'error',
      );
    final chat = _recoverableChat(
      'private-recovery-failure', gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();
    chat.markCurrentTurnClientSubmittedForTesting();
    gateway.drop();
    await _waitUntil(() => chat.state == ChatPipelineState.failed);

    final error = chat.messages.firstWhere(
      (message) => message['role'] == 'assistant_error',
    );
    expect(
      error['content'],
      'No se pudo recuperar el turno. Inténtalo de nuevo.',
    );
    expect(
      chat.messages.expand((message) => message.values).join(' '),
      isNot(contains(secret)),
    );
  });

  group('rec-error: recovery propia con fallo retenido tras el final', () {
    const prompt = 'revisa el parche';
    const finalText = 'He comprobado el parche.';
    const marker = '[ASYNC DELEGATION COMPLETE — deleg_0a1b2c3d]';
    final userRow = {'id': 1, 'role': 'user', 'content': prompt};
    final delegationRows = [
      {
        'id': 2,
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'call-rec',
            'type': 'function',
            'function': {'name': 'delegate_task', 'arguments': '{}'},
          },
        ],
      },
      {
        'id': 3,
        'role': 'tool',
        'tool_call_id': 'call-rec',
        'tool_name': 'delegate_task',
        'content': jsonEncode({
          'status': 'dispatched',
          'delegation_id': 'deleg_0a1b2c3d',
          'subagent_ids': ['sa-rec-1', 'sa-rec-2', 'sa-rec-3'],
        }),
      },
    ];
    final finalRow = {'id': 4, 'role': 'assistant', 'content': finalText};
    final eventRow = {
      'id': 5,
      'role': 'user',
      'content': '$marker\n3 tareas terminadas',
      'display_kind': 'async_delegation_complete',
      'display_metadata': {
        'delegation_id': 'deleg_0a1b2c3d',
        'task_count': 3,
        'completed_count': 3,
        'failed_count': 0,
      },
    };

    _LifecycleRecoverableGateway gatewayFor(String id, {String user = ''}) =>
        _LifecycleRecoverableGateway()
          ..initialSnapshot = DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-$id-1',
            storedSessionId: 'session-$id',
            created: false,
            messagesProvided: true,
            inflight: DesktopInflightTurn(user: prompt, streaming: true),
            running: true,
          )
          ..recoverySnapshot = DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-$id-2',
            storedSessionId: 'session-$id',
            created: false,
            messagesProvided: false,
            inflight: DesktopInflightTurn(
              user: user,
              error: 'AttributeError: post-turn bookkeeping failed',
              status: 'error',
              recoverable: true,
            ),
            running: false,
            status: 'error',
          );

    void expectSettled(ActiveChat chat) {
      expect(chat.state, ChatPipelineState.completed);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );
      expect(
        chat.messages.where((row) => row['content'] == finalText),
        hasLength(1),
      );
    }

    test('(b) socket cortado en segundo plano, resume y lectura durable '
        'fallidas una vez: adopta el final, sin Error', () async {
      final gateway = gatewayFor('rec-owner-b');
      var rows = <Map<String, dynamic>>[];
      var failReads = 0;
      final chat = _recoverableChat(
        'rec-owner-b',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        storedMessageLoader: (_, _) async {
          if (failReads > 0) {
            failReads--;
            throw StateError('tail read failed');
          }
          return rows;
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      rows = [userRow, finalRow];
      failReads = 1;
      // session.resume fails once before the retained-failure snapshot.
      gateway.scriptedRecoveryResults.add(
        const TuiGatewayRpcError(
          'session.resume',
          'Hermes Desktop connection lost',
          failureKind: TuiGatewayRpcFailureKind.connectionLost,
        ),
      );
      gateway.drop();
      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.state == ChatPipelineState.failed,
      );

      expectSettled(chat);
    });

    test('(d) 3 subagentes asíncronos: el turno de evento falla tras el '
        'final; sin Error y la cápsula no queda Detenido', () async {
      final gateway = gatewayFor(
        'rec-owner-d',
        user: '$marker\n3 tareas terminadas',
      );
      var rows = <Map<String, dynamic>>[];
      final chat = _recoverableChat(
        'rec-owner-d',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        storedMessageLoader: (_, _) async => rows,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      for (final id in ['sa-rec-1', 'sa-rec-2', 'sa-rec-3']) {
        gateway.emit(
          'subagent.start',
          sessionId: chat.desktopRuntimeSessionId,
          payload: {
            'subagent_id': id,
            'delegation_id': 'deleg_0a1b2c3d',
            'status': 'running',
          },
        );
      }
      await _waitUntil(() => chat.subagentAggregate.activeCount == 3);
      rows = [userRow, ...delegationRows, finalRow, eventRow];
      gateway.drop();
      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.state == ChatPipelineState.failed,
      );

      expectSettled(chat);
      // Sealed by the adopted durable final (completed), never by the
      // retained failure (which would read «Detenido»).
      expect(chat.subagentPhasesForTesting, hasLength(3));
      expect(
        chat.subagentPhasesForTesting,
        everyElement(SubagentActivityPhase.completed),
      );
    });

    test('un fallo real sin final durable conserva Error con Reintentar',
        () async {
      final gateway = gatewayFor('rec-owner-real', user: prompt);
      final chat = _recoverableChat(
        'rec-owner-real',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        storedMessageLoader: (_, _) async => [userRow],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () =>
            chat.state == ChatPipelineState.completed ||
            chat.state == ChatPipelineState.failed,
      );

      expect(chat.state, ChatPipelineState.failed);
      final error = chat.messages.firstWhere(
        (row) => row['role'] == 'assistant_error',
      );
      expect(
        error['content'],
        'No se pudo recuperar el turno. Inténtalo de nuevo.',
      );
    });

    // dp-A (Desktop store/session-states.ts settleEndedLiveTurn +
    // markTurnWithoutReply): a recovery that gives up after Hermes reported
    // the turn idle never writes «No se pudo recuperar el turno».
    _LifecycleRecoverableGateway idleGatewayFor(String id) =>
        gatewayFor(id)
          ..recoverySnapshot = DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-$id-2',
            storedSessionId: 'session-$id',
            created: false,
            messagesProvided: false,
            running: false,
            status: 'idle',
          );

    bool recoveryError(Map<String, dynamic> row) =>
        row['role'] == 'assistant_error' &&
        row['content'] == 'No se pudo recuperar el turno. Inténtalo de nuevo.';

    bool noReplyNotice(Map<String, dynamic> row) =>
        row['role'] == 'assistant_error' &&
        row['content'] == activeChatTurnEndedWithoutReplyMessage;

    // dp-B: the failed-snapshot branch of _applyDesktopRecoverySnapshot reads
    // durable history first, like the loop's retained-failure branch.
    // (The adopting outcome of that check is the loop's own, covered by
    // (b) and (d) above.)
    test('dp-B: el fallo retenido consulta el historial durable antes de '
        'fallar; sin final durable se conserva', () async {
      final gateway = gatewayFor('dp-b-real');
      var reads = 0;
      final chat = _recoverableChat(
        'dp-b-real',
        gateway,
        storedMessageLoader: (_, _) async {
          reads++;
          return [userRow];
        },
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      final readsBefore = reads;
      await chat.applyDesktopRecoverySnapshotForTesting(
        gateway.recoverySnapshot!,
      );

      expect(reads, greaterThan(readsBefore));

      expect(chat.state, ChatPipelineState.failed);
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        hasLength(1),
      );
    });

    test('dp-A: idle sin respuesta durable cierra sin error y avisa '
        '«sin respuesta» (reintentable)', () async {
      final gateway = idleGatewayFor('dp-a-noreply');
      final chat = _recoverableChat(
        'dp-a-noreply',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        storedMessageLoader: (_, _) async => [userRow],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(() => !chat.isStreaming);
      await _waitUntil(() => chat.messages.any(noReplyNotice));

      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(chat.messages.where(recoveryError), isEmpty);
      final notice = chat.messages.singleWhere(noReplyNotice);
      expect(notice['_prompt'], prompt);
      expect(identical(chat.messages.first, notice), isTrue);
    });

    test('dp-A: con texto ya recibido, sin error y aviso solo si no queda '
        'respuesta', () async {
      final gateway = idleGatewayFor('dp-a-partial');
      final chat = _recoverableChat(
        'dp-a-partial',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        storedMessageLoader: (_, _) async => [userRow],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.emit(
        'message.delta',
        sessionId: chat.desktopRuntimeSessionId,
        payload: const {'text': 'respuesta parcial'},
      );
      await _waitUntil(() => chat.assistantContent == 'respuesta parcial');
      gateway.drop();
      await _waitUntil(() => !chat.isStreaming);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(chat.messages.where(recoveryError), isEmpty);
      // Desktop markTurnWithoutReply: the transcript after the re-read
      // decides; the partial and the notice never show together.
      final partialShown = chat.messages.any(
        (row) => row['content'] == 'respuesta parcial',
      );
      expect(chat.messages.any(noReplyNotice), !partialShown);
    });

    test('dp-A: el aviso se retira cuando la respuesta durable llega después',
        () async {
      final gateway = idleGatewayFor('dp-a-late');
      var rows = <Map<String, dynamic>>[userRow];
      final events = <ActiveChatEvent>[];
      final chat = _recoverableChat(
        'dp-a-late',
        gateway,
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
        onEvent: events.add,
        storedMessageLoader: (_, _) async => rows,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(() => chat.messages.any(noReplyNotice));

      rows = [userRow, finalRow];
      final eventsBefore = events.length;
      await chat.loadMessages(passiveOnly: true);
      await _waitUntil(
        () => chat.messages.any((row) => row['content'] == finalText),
      );

      final shown = [
        for (final row in chat.internalMessagesForTesting)
          '${row['role']}:${row['content']}'
              ' id=${row['id'] ?? row['message_id']}'
              ' pair=${row['_localTranscriptPairId']}'
              ' notice=${row['_noReplyNotice']}'
              ' proj=${row['_localTranscriptProjectionId']}',
        'events=${events.skip(eventsBefore).map((e) => e.name).join(',')}',
      ].join(' | ');
      expect(chat.messages.where(noReplyNotice), isEmpty, reason: shown);
      expect(chat.messages.where(recoveryError), isEmpty);
      expect(
        chat.messages.where(
          (row) => row['role'] == 'user' && row['content'] == prompt,
        ),
        hasLength(1),
        reason: shown,
      );
    });
  });

  // dp-D: one turn clock: existing ?? server turn_started_at ?? now
  // (Desktop gateway-event/message-stream.ts:212, session-info.ts:379-393).
  group('dp-D turn clock', () {
    final serverStart = DateTime.utc(2026, 11, 8, 10);
    final phoneNow = DateTime.utc(2026, 11, 8, 10, 5);

    _LifecycleRecoverableGateway runningGateway(
      String id, {
      DateTime? turnStartedAt,
    }) => _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-$id-1',
        storedSessionId: 'session-$id',
        created: false,
        messagesProvided: true,
        inflight: DesktopInflightTurn(user: 'hola', streaming: true),
        running: true,
        turnStartedAt: turnStartedAt,
      );

    test('message.start keeps the server start adopted from the resume',
        () async {
      final gateway = runningGateway('dp-d-start', turnStartedAt: serverStart);
      final chat = _recoverableChat(
        'dp-d-start',
        gateway,
        wallClockMs: () => phoneNow.millisecondsSinceEpoch,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.desktopTurnStartedAt, serverStart);
      gateway.emit('message.start', sessionId: chat.desktopRuntimeSessionId);
      await Future<void>.delayed(Duration.zero);

      expect(chat.desktopTurnStartedAt, serverStart);
    });

    test('message.start with no known start arms at the phone clock',
        () async {
      final gateway = runningGateway('dp-d-none');
      final chat = _recoverableChat(
        'dp-d-none',
        gateway,
        wallClockMs: () => phoneNow.millisecondsSinceEpoch,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.desktopTurnStartedAt, isNull);
      gateway.emit('message.start', sessionId: chat.desktopRuntimeSessionId);
      await Future<void>.delayed(Duration.zero);

      expect(
        chat.desktopTurnStartedAt?.millisecondsSinceEpoch,
        phoneNow.millisecondsSinceEpoch,
      );
    });

    test('session.info running takes the gateway turn_started_at', () async {
      final gateway = runningGateway('dp-d-info');
      final chat = _recoverableChat(
        'dp-d-info',
        gateway,
        wallClockMs: () => phoneNow.millisecondsSinceEpoch,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.desktopTurnStartedAt, isNull);
      gateway.emit(
        'session.info',
        sessionId: chat.desktopRuntimeSessionId,
        payload: {
          'running': true,
          'turn_started_at': serverStart.millisecondsSinceEpoch / 1000,
        },
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        chat.desktopTurnStartedAt?.millisecondsSinceEpoch,
        serverStart.millisecondsSinceEpoch,
      );
    });
  });

  test('snapshot fallido de recovery conserva el error_surface', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-surface-failure-1',
        storedSessionId: 'session-surface-failure',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'message_id': 'surface-failure-user',
            'role': 'user',
            'content': 'turno con límite',
          })!,
        ],
        inflight: DesktopInflightTurn(user: 'turno con límite', streaming: true),
        running: true,
      )
      ..recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-surface-failure-2',
        storedSessionId: 'session-surface-failure',
        created: false,
        messagesProvided: false,
        inflight: DesktopInflightTurn(
          user: 'turno con límite',
          error: 'Rate limited by the provider',
          status: 'error',
          recoverable: true,
          errorSurface: const {
            'layer': 'provider',
            'code': 'rate_limit',
            'retryable': true,
            'resets_at': 1790000000.5,
          },
        ),
        running: false,
        status: 'error',
      );
    final chat = _recoverableChat(
      'surface-recovery-failure', gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );
    addTearDown(chat.dispose);

    await chat.loadMessages();
    chat.markCurrentTurnClientSubmittedForTesting();
    gateway.drop();
    await _waitUntil(() => chat.state == ChatPipelineState.failed);

    final error = chat.messages.firstWhere(
      (message) => message['role'] == 'assistant_error',
    );
    expect(error['_errorSurface'], {
      'layer': 'provider',
      'code': 'rate_limit',
      'retryable': true,
      'resets_at': 1790000000.5,
    });
  });

  test(
    'recovery sin mensajes no trata una cola parcial como transcript completo',
    () async {
      final partialTail = <Map<String, dynamic>>[
        const {
          'id': 'partial-oldest-user',
          'role': 'user',
          'content': 'prompt repetido en una cola parcial',
        },
        const {
          'id': 'legitimate-tail-answer',
          'role': 'assistant',
          'content': 'respuesta legítima visible',
        },
        for (var index = 0; index < 118; index++)
          {
            'id': 'partial-system-$index',
            'role': 'system',
            'content': 'contexto parcial $index',
          },
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-partial-1',
          storedSessionId: 'session-recovery-partial',
          created: false,
          messagesProvided: false,
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-partial-2',
          storedSessionId: 'session-recovery-partial',
          created: false,
          messagesProvided: false,
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-partial',
        gateway,
        api: _PartialTailApi(partialTail),
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido en una cola parcial',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 300);
      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'legitimate-tail-answer',
        ),
        isTrue,
      );

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains('runtime-partial-2'),
      );

      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'legitimate-tail-answer',
        ),
        isTrue,
      );
      expect(
        chat.messages
            .singleWhere((message) => message['id'] == 'partial-oldest-user')
            .containsKey('_cancelledUser'),
        isFalse,
      );
    },
  );

  test(
    'snapshot con fila descartada no aplica firstUser al prompt repetido visible',
    () async {
      final snapshot = DesktopSessionSnapshot.fromJson(
        const {
          'session_id': 'runtime-malformed-transcript',
          'session_key': 'session-malformed-transcript',
          'messages': [
            {
              'message_id': 'cancelled-user-malformed',
              'content': 'prompt repetido',
            },
            {
              'message_id': 'old-answer',
              'role': 'assistant',
              'content': 'respuesta del turno anterior',
            },
            {
              'message_id': 'legitimate-user',
              'role': 'user',
              'content': 'prompt repetido',
            },
            {
              'message_id': 'legitimate-answer',
              'role': 'assistant',
              'content': 'respuesta legítima que debe seguir visible',
            },
          ],
        },
        requestedStoredSessionId: 'session-malformed-transcript',
        created: false,
        method: 'session.resume',
      );
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = snapshot;
      final chat = _recoverableChat(
        'malformed-transcript',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(content: 'prompt repetido', firstUser: true),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();

      expect(
        chat.internalMessagesForTesting.any(
          (message) =>
              message['_desktopMessageId'] == 'legitimate-answer' &&
              message['content'] ==
                  'respuesta legítima que debe seguir visible',
        ),
        isTrue,
      );
      final repeatedUser = chat.internalMessagesForTesting.singleWhere(
        (message) => message['_desktopMessageId'] == 'legitimate-user',
      );
      expect(repeatedUser.containsKey('_cancelledUser'), isFalse);
    },
  );

  test(
    'recovery hydrating conserva la cola parcial hasta tener historial completo',
    () async {
      final partialTail = <Map<String, dynamic>>[
        const {
          'id': 'hydrating-oldest-user',
          'role': 'user',
          'content': 'prompt visible durante hydration',
        },
        const {
          'id': 'hydrating-legitimate-answer',
          'role': 'assistant',
          'content': 'respuesta legítima durante hydration',
        },
        for (var index = 0; index < 118; index++)
          {
            'id': 'hydrating-system-$index',
            'role': 'system',
            'content': 'contexto hydrating $index',
          },
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-hydrating-1',
          storedSessionId: 'session-recovery-hydrating',
          created: false,
          messagesProvided: false,
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo durante hydration',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-hydrating-2',
          storedSessionId: 'session-recovery-hydrating',
          created: false,
          messagesProvided: true,
          messageCount: 300,
          hydrating: true,
          inflight: DesktopInflightTurn(
            user: 'turno activo durante hydration',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-hydrating',
        gateway,
        api: _PartialTailApi(partialTail),
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt visible durante hydration',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 300);
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () =>
            gateway.committedRecoveryRuntimeIds.contains('runtime-hydrating-2'),
      );

      expect(chat.isHydratingDesktopHistory, isTrue);
      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'hydrating-legitimate-answer',
        ),
        isTrue,
      );
      expect(
        chat.messages
            .singleWhere((message) => message['id'] == 'hydrating-oldest-user')
            .containsKey('_cancelledUser'),
        isFalse,
      );

      partialTail.add(const {
        'id': 'hydrated-final-tail-answer',
        'role': 'assistant',
        'content': 'cola final adoptada tras recovery',
      });
      gateway.emit(
        'session.resume_progress',
        sessionId: 'runtime-hydrating-2',
        payload: const {'status': 'complete', 'message_count': 301},
      );
      await _waitUntil(
        () => chat.messages.any(
          (message) => message['id'] == 'hydrated-final-tail-answer',
        ),
      );

      expect(chat.isHydratingDesktopHistory, isFalse);
      expect(
        chat.messages.firstWhere(
          (message) => message['id'] == 'hydrated-final-tail-answer',
        )['content'],
        'cola final adoptada tras recovery',
      );
    },
  );

  test(
    'recovery hydrating degrada un fallback antes completo sin borrarlo',
    () async {
      final initialRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-complete-user',
          'role': 'user',
          'content': 'pregunta durable anterior',
        })!,
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-complete-answer',
          'role': 'assistant',
          'content': 'respuesta durable anterior',
        })!,
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-complete-before-hydrating',
          storedSessionId: 'session-complete-before-hydrating',
          created: false,
          messagesProvided: true,
          messages: initialRows,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-recovery-now-hydrating',
          storedSessionId: 'session-complete-before-hydrating',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'partial-during-recovery',
              'role': 'user',
              'content': 'ventana parcial durante recovery',
            })!,
          ],
          messageCount: 300,
          hydrating: true,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat('complete-to-hydrating', gateway);
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      expect(chat.hasEarlierMessages, isFalse);
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-recovery-now-hydrating',
        ),
      );

      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.internalMessagesForTesting.any(
          (message) =>
              message['_desktopMessageId'] == 'recovery-complete-answer',
        ),
        isTrue,
      );
    },
  );

  test(
    'recovery omitido con count menor degrada el fallback completo',
    () async {
      final initialRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-compacted-user',
          'role': 'user',
          'content': 'prompt original',
        })!,
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-compacted-answer',
          'role': 'assistant',
          'content': 'respuesta legítima tras recovery',
        })!,
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-before-recovery-compaction',
          storedSessionId: 'session-recovery-smaller-count',
          created: false,
          messagesProvided: true,
          messages: initialRows,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-after-recovery-compaction',
          storedSessionId: 'session-recovery-smaller-count',
          created: false,
          messagesProvided: false,
          messageCount: 1,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-smaller-count',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido tras compactación',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      expect(chat.hasEarlierMessages, isFalse);
      final userIndex = chat.internalMessagesForTesting.indexWhere(
        (message) => message['_desktopMessageId'] == 'recovery-compacted-user',
      );
      chat.internalMessagesForTesting[userIndex] = {
        ...chat.internalMessagesForTesting[userIndex],
        'content': 'prompt repetido tras compactación',
      };

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-after-recovery-compaction',
        ),
      );

      expect(
        chat.internalMessagesForTesting.any(
          (message) =>
              message['_desktopMessageId'] == 'recovery-compacted-answer' &&
              message['content'] == 'respuesta legítima tras recovery',
        ),
        isTrue,
      );
      expect(
        chat.internalMessagesForTesting
            .singleWhere(
              (message) =>
                  message['_desktopMessageId'] == 'recovery-compacted-user',
            )
            .containsKey('_cancelledUser'),
        isFalse,
      );
      expect(chat.hasEarlierMessages, isTrue);
    },
  );

  test(
    'recovery omitido no acredita count contra una fila durable sin id',
    () async {
      final initialRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-idless-coverage-user',
          'role': 'user',
          'content': 'prompt original',
        })!,
        DesktopSessionMessage.tryParse(const {
          'role': 'assistant',
          'content': 'respuesta legítima idless tras recovery',
        })!,
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-before-idless-recovery',
          storedSessionId: 'session-idless-recovery',
          created: false,
          messagesProvided: true,
          messages: initialRows,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-after-idless-recovery',
          storedSessionId: 'session-idless-recovery',
          created: false,
          messagesProvided: false,
          messageCount: 1,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-idless-coverage',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido tras recovery idless',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      expect(chat.hasEarlierMessages, isFalse);
      final userIndex = chat.internalMessagesForTesting.indexWhere(
        (message) =>
            message['_desktopMessageId'] == 'recovery-idless-coverage-user',
      );
      chat.internalMessagesForTesting[userIndex] = {
        ...chat.internalMessagesForTesting[userIndex],
        'content': 'prompt repetido tras recovery idless',
      };

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-after-idless-recovery',
        ),
      );

      expect(
        chat.messages.any(
          (message) =>
              message['content'] == 'respuesta legítima idless tras recovery',
        ),
        isTrue,
      );
      expect(
        chat.internalMessagesForTesting
            .singleWhere(
              (message) =>
                  message['_desktopMessageId'] ==
                  'recovery-idless-coverage-user',
            )
            .containsKey('_cancelledUser'),
        isFalse,
      );
      expect(chat.hasEarlierMessages, isTrue);
    },
  );

  test(
    'recovery provisto con count distinto no acredita transcript completo',
    () async {
      final initialRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-mismatch-user',
          'role': 'user',
          'content': 'prompt original',
        })!,
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-mismatch-answer',
          'role': 'assistant',
          'content': 'respuesta legítima con mismatch en recovery',
        })!,
      ];
      final mismatchedRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-mismatch-user',
          'role': 'user',
          'content': 'prompt repetido con mismatch en recovery',
        })!,
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-mismatch-answer',
          'role': 'assistant',
          'content': 'respuesta legítima con mismatch en recovery',
        })!,
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-before-provided-mismatch',
          storedSessionId: 'session-provided-mismatch',
          created: false,
          messagesProvided: true,
          messages: initialRows,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-after-provided-mismatch',
          storedSessionId: 'session-provided-mismatch',
          created: false,
          messagesProvided: true,
          messages: mismatchedRows,
          messageCount: 1,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-provided-mismatch',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido con mismatch en recovery',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-after-provided-mismatch',
        ),
      );

      expect(
        chat.internalMessagesForTesting.any(
          (message) =>
              message['_desktopMessageId'] ==
                  'recovery-provided-mismatch-answer' &&
              message['content'] ==
                  'respuesta legítima con mismatch en recovery',
        ),
        isTrue,
      );
      expect(
        chat.internalMessagesForTesting
            .singleWhere(
              (message) =>
                  message['_desktopMessageId'] ==
                  'recovery-provided-mismatch-user',
            )
            .containsKey('_cancelledUser'),
        isFalse,
      );
      expect(chat.hasEarlierMessages, isTrue);
    },
  );

  test(
    'recovery provisto vacío degrada el fallback visible que conserva',
    () async {
      final initialRows = <DesktopSessionMessage>[
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-empty-user',
          'role': 'user',
          'content': 'prompt original',
        })!,
        DesktopSessionMessage.tryParse(const {
          'message_id': 'recovery-provided-empty-answer',
          'role': 'assistant',
          'content': 'respuesta legítima antes del recovery vacío',
        })!,
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-before-recovery-provided-empty',
          storedSessionId: 'session-recovery-provided-empty',
          created: false,
          messagesProvided: true,
          messages: initialRows,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo anterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-recovery-provided-empty',
          storedSessionId: 'session-recovery-provided-empty',
          created: false,
          messagesProvided: true,
          messages: [],
          messageCount: 0,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'recovery-provided-empty',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido antes del recovery vacío',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      final userIndex = chat.internalMessagesForTesting.indexWhere(
        (message) =>
            message['_desktopMessageId'] == 'recovery-provided-empty-user',
      );
      chat.internalMessagesForTesting[userIndex] = {
        ...chat.internalMessagesForTesting[userIndex],
        'content': 'prompt repetido antes del recovery vacío',
      };

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-recovery-provided-empty',
        ),
      );

      expect(
        chat.internalMessagesForTesting.any(
          (message) =>
              message['_desktopMessageId'] ==
                  'recovery-provided-empty-answer' &&
              message['content'] ==
                  'respuesta legítima antes del recovery vacío',
        ),
        isTrue,
      );
      expect(
        chat.internalMessagesForTesting
            .singleWhere(
              (message) =>
                  message['_desktopMessageId'] ==
                  'recovery-provided-empty-user',
            )
            .containsKey('_cancelledUser'),
        isFalse,
      );
      expect(chat.hasEarlierMessages, isTrue);
    },
  );

  test(
    'recovery hydrating omitido no aplica firstUser sobre fallback viejo',
    () async {
      final durableRows = <Map<String, dynamic>>[
        {
          'message_id': 'recovery-stale-user',
          'role': 'user',
          'content': 'prompt aún no cancelado',
        },
        {
          'message_id': 'recovery-stale-answer',
          'role': 'assistant',
          'content': 'respuesta legítima mientras recovery hidrata',
        },
      ];
      final initialMessages = durableRows
          .map((row) => DesktopSessionMessage.tryParse(row)!)
          .toList(growable: false);
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-stale-recovery-1',
          storedSessionId: 'session-stale-recovery',
          created: false,
          messagesProvided: true,
          messages: initialMessages,
          messageCount: 2,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-stale-recovery-2',
          storedSessionId: 'session-stale-recovery',
          created: false,
          messagesProvided: false,
          messageCount: 2,
          hydrating: true,
          inflight: DesktopInflightTurn(
            user: 'turno activo posterior',
            streaming: true,
          ),
          running: true,
        );
      final api = _PartialTailApi(durableRows);
      final chat = _recoverableChat(
        'stale-recovery-hydrating',
        gateway,
        api: api,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(content: 'prompt repetido', firstUser: true),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);
      final userIndex = chat.messages.indexWhere(
        (message) => message['message_id'] == 'recovery-stale-user',
      );
      chat.internalMessagesForTesting[userIndex] = {
        ...chat.messages[userIndex],
        'content': 'prompt repetido',
      };
      durableRows[0] = {...durableRows[0], 'content': 'prompt repetido'};

      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-stale-recovery-2',
        ),
      );

      expect(chat.isHydratingDesktopHistory, isTrue);
      expect(
        chat.messages.any(
          (message) => message['message_id'] == 'recovery-stale-answer',
        ),
        isTrue,
      );
      expect(chat.messages[userIndex].containsKey('_cancelledUser'), isFalse);

      gateway.emit(
        'session.resume_progress',
        sessionId: 'runtime-stale-recovery-2',
        payload: const {'status': 'complete', 'message_count': 2},
      );
      await _waitUntil(
        () => !chat.messages.any(
          (message) => message['message_id'] == 'recovery-stale-answer',
        ),
      );

      expect(chat.isHydratingDesktopHistory, isFalse);
      expect(
        chat.messages.singleWhere(
          (message) => message['message_id'] == 'recovery-stale-user',
        )['_cancelledUser'],
        isTrue,
      );
    },
  );

  test(
    'recovery con snapshot parcial conserva la cola visible como fallback',
    () async {
      final partialTail = <Map<String, dynamic>>[
        const {
          'id': 'partial-snapshot-oldest-user',
          'role': 'user',
          'content': 'usuario visible antes del snapshot parcial',
        },
        const {
          'id': 'partial-snapshot-legitimate-answer',
          'role': 'assistant',
          'content': 'respuesta visible antes del snapshot parcial',
        },
        for (var index = 0; index < 118; index++)
          {
            'id': 'partial-snapshot-system-$index',
            'role': 'system',
            'content': 'contexto parcial de snapshot $index',
          },
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-partial-snapshot-1',
          storedSessionId: 'session-recovery-partial-snapshot',
          created: false,
          messagesProvided: false,
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo sobre cola visible',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-partial-snapshot-2',
          storedSessionId: 'session-recovery-partial-snapshot',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'only-partial-desktop-row',
              'role': 'user',
              'content': 'fila parcial no autoritativa',
            })!,
          ],
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo sobre cola visible',
            streaming: true,
          ),
          running: true,
        );
      final api = _PartialTailApi(partialTail);
      final chat = _recoverableChat(
        'recovery-partial-snapshot',
        gateway,
        api: api,
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 300);
      chat.markCurrentTurnClientSubmittedForTesting();
      gateway.drop();
      await _waitUntil(
        () => gateway.committedRecoveryRuntimeIds.contains(
          'runtime-partial-snapshot-2',
        ),
      );

      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'partial-snapshot-legitimate-answer',
        ),
        isTrue,
      );

      partialTail.add(const {
        'id': 'only-partial-desktop-row',
        'role': 'user',
        'content': 'fila parcial no autoritativa',
      });
      expect(await chat.loadEarlierMessages(), isTrue);

      expect(api.requestedOffsets.last, 0);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'only-partial-desktop-row',
        ),
        isTrue,
      );
    },
  );

  test('recovery con snapshot vacío no borra el historial visible', () async {
    final partialTail = <Map<String, dynamic>>[
      const {
        'id': 'visible-user-before-empty-recovery',
        'role': 'user',
        'content': 'pregunta visible antes de reconectar',
      },
      const {
        'id': 'visible-answer-before-empty-recovery',
        'role': 'assistant',
        'content': 'respuesta visible antes de reconectar',
      },
      for (var index = 0; index < 118; index++)
        {
          'id': 'visible-context-$index',
          'role': 'system',
          'content': 'contexto visible $index',
        },
    ];
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-empty-recovery-1',
        storedSessionId: 'session-empty-recovery',
        created: false,
        messagesProvided: false,
        messageCount: 300,
        inflight: DesktopInflightTurn(
          user: 'turno activo antes de reconectar',
          streaming: true,
        ),
        running: true,
      )
      ..recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-empty-recovery-2',
        storedSessionId: 'session-empty-recovery',
        created: false,
        messagesProvided: true,
        messages: const [],
        messageCount: 0,
        inflight: DesktopInflightTurn(
          user: 'turno activo antes de reconectar',
          streaming: true,
        ),
        running: true,
      );
    final chat = _recoverableChat(
      'empty-recovery',
      gateway,
      api: _PartialTailApi(partialTail),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 300);
    chat.markCurrentTurnClientSubmittedForTesting();
    gateway.drop();
    await _waitUntil(
      () => gateway.committedRecoveryRuntimeIds.contains(
        'runtime-empty-recovery-2',
      ),
    );

    expect(chat.hasEarlierMessages, isTrue);
    expect(
      chat.messages.any(
        (message) => message['id'] == 'visible-answer-before-empty-recovery',
      ),
      isTrue,
    );
  });

  test(
    'snapshot terminal vacío conserva parcial el fallback durante recovery',
    () async {
      final partialTail = <Map<String, dynamic>>[
        const {
          'id': 'terminal-empty-partial-user',
          'role': 'user',
          'content': 'prompt repetido en cola parcial',
        },
        const {
          'id': 'terminal-empty-partial-answer',
          'role': 'assistant',
          'content': 'respuesta legítima visible',
        },
        for (var index = 0; index < 118; index++)
          {
            'id': 'terminal-empty-context-$index',
            'role': 'system',
            'content': 'contexto parcial $index',
          },
      ];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-empty-1',
          storedSessionId: 'session-terminal-empty',
          created: false,
          messagesProvided: false,
          messageCount: 300,
          inflight: DesktopInflightTurn(
            user: 'turno activo antes del terminal vacío',
            streaming: true,
          ),
          running: true,
        )
        ..recoverySnapshot = const DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-terminal-empty-2',
          storedSessionId: 'session-terminal-empty',
          created: false,
          messagesProvided: true,
          messages: [],
          messageCount: 0,
        );
      final chat = _recoverableChat(
        'terminal-empty-partial-fallback',
        gateway,
        api: _PartialTailApi(partialTail),
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido en cola parcial',
            firstUser: true,
          ),
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 300);
      expect(chat.hasEarlierMessages, isTrue);
      chat.markCurrentTurnClientSubmittedForTesting();
      final resumesBeforeDrop = gateway.resumeExistingCalls;
      gateway.drop();
      await _waitUntil(() => gateway.resumeExistingCalls > resumesBeforeDrop);
      expect(gateway.committedRecoveryRuntimeIds, isEmpty);
      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.messages.where((row) => row['role'] == 'assistant_error'), isEmpty);

      expect(chat.hasEarlierMessages, isTrue);
      expect(
        chat.messages.any(
          (message) => message['id'] == 'terminal-empty-partial-answer',
        ),
        isTrue,
      );
      expect(
        chat.messages
            .singleWhere(
              (message) => message['id'] == 'terminal-empty-partial-user',
            )
            .containsKey('_cancelledUser'),
        isFalse,
      );
    },
  );

  test('recovery completo retira el backfill de una cola anterior', () async {
    final partialTail = <Map<String, dynamic>>[
      for (var index = 0; index < 120; index++)
        {
          'id': 'old-partial-$index',
          'role': index.isEven ? 'user' : 'assistant',
          'content': 'fila parcial anterior $index',
        },
    ];
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-complete-bookkeeping-1',
        storedSessionId: 'session-complete-bookkeeping',
        created: false,
        messagesProvided: false,
        messageCount: 300,
        inflight: DesktopInflightTurn(
          user: 'turno que completará el snapshot',
          streaming: true,
        ),
        running: true,
      )
      ..recoverySnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-complete-bookkeeping-2',
        storedSessionId: 'session-complete-bookkeeping',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'message_id': 'complete-user',
            'role': 'user',
            'content': 'historial completo',
          })!,
          DesktopSessionMessage.tryParse(const {
            'message_id': 'complete-answer',
            'role': 'assistant',
            'content': 'respuesta completa',
          })!,
        ],
        messageCount: 2,
        running: true,
      );
    final chat = _recoverableChat(
      'complete-bookkeeping',
      gateway,
      api: _PartialTailApi(partialTail),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 300);
    expect(chat.hasEarlierMessages, isTrue);

    chat.markCurrentTurnClientSubmittedForTesting();
    gateway.drop();
    await _waitUntil(
      () => gateway.committedRecoveryRuntimeIds.contains(
        'runtime-complete-bookkeeping-2',
      ),
    );

    expect(chat.hasEarlierMessages, isFalse);
    expect(
      chat.internalMessagesForTesting
          .map((message) => message['_desktopMessageId'])
          .whereType<String>(),
      ['complete-answer', 'complete-user'],
    );
  });

  test('Stop no inventa firstUser desde un snapshot parcial', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: 'runtime-partial-stop',
        storedSessionId: 'session-partial-stop',
        created: false,
        messagesProvided: true,
        messages: [
          DesktopSessionMessage.tryParse(const {
            'role': 'user',
            'content': 'turno sin ancla en snapshot parcial',
          })!,
        ],
        messageCount: 300,
        inflight: DesktopInflightTurn(
          user: 'turno sin ancla en snapshot parcial',
          streaming: true,
        ),
        running: true,
      );
    final chat = _recoverableChat(
      'partial-stop',
      gateway,
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);

    await chat.loadMessages(expectedMessageCount: 300);
    expect(chat.isStreaming, isTrue);

    await chat.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(gateway.interruptCalls, 1);
    expect(recorded, isEmpty);
    expect(chat.isStreaming, isFalse);
  });

  test(
    'Stop no enlaza por texto un inflight nuevo al user canónico anterior',
    () async {
      final recorded = <CancelledTurnTombstone>[];
      final gateway = _LifecycleRecoverableGateway()
        ..initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: 'runtime-homonymous-inflight-stop',
          storedSessionId: 'session-homonymous-inflight-stop',
          created: false,
          messagesProvided: true,
          messages: [
            DesktopSessionMessage.tryParse(const {
              'message_id': 'historical-user-a',
              'role': 'user',
              'content': 'prompt repetido sin identidad compartida',
              'timestamp': 90,
            })!,
          ],
          messageCount: 1,
          inflight: DesktopInflightTurn(
            user: 'prompt repetido sin identidad compartida',
            assistant: 'respuesta parcial del turno nuevo B',
            streaming: true,
            startedAt: DateTime.fromMillisecondsSinceEpoch(100000, isUtc: true),
          ),
          running: true,
        );
      final chat = _recoverableChat(
        'homonymous-inflight-stop',
        gateway,
        onCancelledTurn: (tombstone) async => recorded.add(tombstone),
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'historical-user-a',
            'role': 'user',
            'content': 'prompt repetido sin identidad compartida',
            'timestamp': 90,
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 1);

      final repeatedUsers = chat.internalMessagesForTesting
          .where(
            (message) =>
                isRealUserTurn(message) &&
                message['content'] ==
                    'prompt repetido sin identidad compartida',
          )
          .toList(growable: false);
      expect(repeatedUsers, hasLength(2));
      expect(
        repeatedUsers.any(
          (message) =>
              canonicalTranscriptMessageId(message) == 'historical-user-a',
        ),
        isTrue,
      );
      expect(
        repeatedUsers.any(
          (message) => message['_desktopSnapshotKind'] == 'inflight',
        ),
        isTrue,
      );

      await chat.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(gateway.interruptCalls, 1);
      expect(recorded, isEmpty);
      expect(chat.isStreaming, isFalse);
      expect(
        chat.internalMessagesForTesting.singleWhere(
          (message) =>
              canonicalTranscriptMessageId(message) == 'historical-user-a',
        )['_cancelledUser'],
        isNot(true),
      );
      expect(
        chat.internalMessagesForTesting.singleWhere(
          (message) =>
              isRealUserTurn(message) &&
              message['_desktopSnapshotKind'] == 'inflight',
        )['_cancelledUser'],
        isNot(true),
      );
    },
  );

  test(
    'Stop liga el user actual por sus aliases aunque haya un user id-less anterior',
    () async {
      for (final alias in const ['_desktopMessageId', 'message_id', 'id']) {
        final recorded = <CancelledTurnTombstone>[];
        final gateway = _LifecycleRecoverableGateway()
          ..initialSnapshot = DesktopSessionSnapshot(
            runtimeSessionId: 'runtime-target-id-$alias',
            storedSessionId: 'session-target-id-$alias',
            created: false,
            messagesProvided: true,
            messages: [
              DesktopSessionMessage.tryParse(const {
                'role': 'user',
                'content': 'turno histórico sin identidad',
              })!,
              DesktopSessionMessage.tryParse({
                'message_id': 'source-current-$alias',
                'role': 'user',
                'content': 'turno actual identificado por $alias',
              })!,
            ],
            messageCount: 300,
            inflight: DesktopInflightTurn(
              user: 'turno actual identificado por $alias',
              assistant: 'respuesta parcial $alias',
              streaming: true,
            ),
            running: true,
          );
        final chat = _recoverableChat(
          'target-id-$alias',
          gateway,
          onCancelledTurn: (tombstone) async => recorded.add(tombstone),
        );
        addTearDown(chat.dispose);

        await chat.loadMessages(expectedMessageCount: 300);
        final userIndex = chat.messages.indexWhere(
          (message) =>
              message['content'] == 'turno actual identificado por $alias',
        );
        expect(userIndex, greaterThanOrEqualTo(0), reason: alias);
        final exactId = '  current-target-$alias  ';
        chat.internalMessagesForTesting[userIndex] =
            Map<String, dynamic>.of(chat.messages[userIndex])
              ..remove('_desktopMessageId')
              ..remove('message_id')
              ..remove('id')
              ..[alias] = exactId;

        await chat.cancel();

        expect(recorded, hasLength(1), reason: alias);
        expect(recorded.single.cancelledMessageId, exactId, reason: alias);
        expect(recorded.single.anchorMessageId, isNull, reason: alias);
        expect(recorded.single.firstUser, isFalse, reason: alias);
        expect(
          CancelledTurnTombstone.fromJson(
            recorded.single.stamped(123).toJson(),
          )?.cancelledMessageId,
          exactId,
          reason: alias,
        );
      }
    },
  );

  test('reconciliar transcript oculta la respuesta del turno detenido', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'QA4931_OFFLINE_CANCEL_OLD',
          firstUser: true,
        ),
      ],
      incomingNewestFirst: const [
        {
          'id': 'cancelled-answer',
          'role': 'assistant',
          'content': 'QA4931_OFFLINE_CANCEL_OLD',
        },
        {
          'id': 'cancelled-user',
          'role': 'user',
          'content': 'QA4931_OFFLINE_CANCEL_OLD',
        },
      ],
    );

    expect(projected, hasLength(1));
    expect(projected.single['id'], 'cancelled-user');
    expect(projected.single['_cancelledUser'], isTrue);
  });

  test('tombstone distingue prompts repetidos por ancla durable', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'mismo prompt',
          anchorMessageId: 'anchor-old',
        ),
      ],
      incomingNewestFirst: const [
        {'id': 'answer-new', 'role': 'assistant', 'content': 'respuesta nueva'},
        {'id': 'user-new', 'role': 'user', 'content': 'mismo prompt'},
        {'id': 'answer-old', 'role': 'assistant', 'content': 'respuesta vieja'},
        {'id': 'user-old', 'role': 'user', 'content': 'mismo prompt'},
        {
          'id': 'anchor-old',
          'role': 'assistant',
          'content': 'respuesta previa',
        },
      ],
    );

    expect(projected.map((message) => message['content']), [
      'respuesta nueva',
      'mismo prompt',
      'mismo prompt',
      'respuesta previa',
    ]);
    expect(projected[2]['_cancelledUser'], isTrue);
  });

  test('tombstone reaplica el ancla al cruzar aliases de identidad', () {
    for (final anchorKey in const ['_desktopMessageId', 'message_id', 'id']) {
      final projected = projectCancelledTurnTombstones(
        existingNewestFirst: const [],
        incomingTranscriptComplete: true,
        durableTombstones: const [
          CancelledTurnTombstone(
            content: 'turno detenido por alias',
            anchorMessageId: 'anchor-cross-alias',
          ),
        ],
        incomingNewestFirst: [
          const {
            'id': 'cancelled-answer',
            'role': 'assistant',
            'content': 'respuesta cancelada',
          },
          const {
            'message_id': 'cancelled-user',
            'role': 'user',
            'content': 'turno detenido por alias',
          },
          {
            anchorKey: 'anchor-cross-alias',
            'role': 'assistant',
            'content': 'respuesta anterior',
          },
        ],
      );

      expect(projected.map((message) => message['content']), [
        'turno detenido por alias',
        'respuesta anterior',
      ], reason: 'alias $anchorKey');
      expect(projected.first['_cancelledUser'], isTrue);
    }
  });

  test('tombstone reaplica un ancla de fila entre REST y Desktop', () {
    for (final anchorAlias in const ['_desktopRowId', 'row_id', 'id']) {
      final projected = projectCancelledTurnTombstones(
        existingNewestFirst: const [],
        incomingTranscriptComplete: false,
        durableTombstones: const [
          CancelledTurnTombstone(
            content: 'turno detenido por ancla de fila',
            anchorRowId: 73,
          ),
        ],
        incomingNewestFirst: [
          const {
            'id': 75,
            'role': 'assistant',
            'content': 'respuesta cancelada',
          },
          const {
            'id': 74,
            'role': 'user',
            'content': 'turno detenido por ancla de fila',
          },
          {
            anchorAlias: 73,
            'role': 'assistant',
            'content': 'respuesta anterior',
          },
        ],
      );

      expect(projected.map((message) => message['content']), [
        'turno detenido por ancla de fila',
        'respuesta anterior',
      ], reason: anchorAlias);
      expect(projected.first['_cancelledUser'], isTrue, reason: anchorAlias);
    }
  });

  test('tombstone ligado reaplica el target cruzando aliases exactos', () {
    for (final userAlias in const ['_desktopMessageId', 'message_id', 'id']) {
      const targetId = '  cancelled-target-opaque  ';
      final projected = projectCancelledTurnTombstones(
        existingNewestFirst: const [],
        incomingTranscriptComplete: false,
        durableTombstones: const [
          CancelledTurnTombstone(
            content: 'prompt repetido',
            cancelledMessageId: targetId,
          ),
        ],
        incomingNewestFirst: [
          const {
            'id': 'new-answer',
            'role': 'assistant',
            'content': 'respuesta legítima nueva',
          },
          const {
            'id': 'new-user',
            'role': 'user',
            'content': 'prompt repetido',
          },
          const {
            'id': 'cancelled-answer',
            'role': 'assistant',
            'content': 'respuesta cancelada',
          },
          {userAlias: targetId, 'role': 'user', 'content': 'prompt repetido'},
          const {
            'id': 'older-answer',
            'role': 'assistant',
            'content': 'respuesta anterior intacta',
          },
        ],
      );

      expect(projected.map((message) => message['content']), [
        'respuesta legítima nueva',
        'prompt repetido',
        'prompt repetido',
        'respuesta anterior intacta',
      ], reason: userAlias);
      expect(projected[2]['_cancelledUser'], isTrue, reason: userAlias);
    }
  });

  test('tombstone no equipara un id numérico con el string homónimo', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: false,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'prompt legítimo',
          cancelledMessageId: '42',
        ),
      ],
      incomingNewestFirst: const [
        {
          'id': 'answer-42',
          'role': 'assistant',
          'content': 'respuesta legítima',
        },
        {'id': 42, 'role': 'user', 'content': 'prompt legítimo'},
      ],
    );

    expect(canonicalTranscriptMessageId(projected.last), isNull);
    expect(projected.map((message) => message['content']), [
      'respuesta legítima',
      'prompt legítimo',
    ]);
    expect(projected.last.containsKey('_cancelledUser'), isFalse);
  });

  test('tombstone ignora filas steer al contar turnos de usuario', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'turno detenido', firstUser: true),
      ],
      incomingNewestFirst: const [
        {'id': 'answer-new', 'role': 'assistant', 'content': 'respuesta nueva'},
        {'id': 'user-new', 'role': 'user', 'content': 'turno nuevo'},
        {
          'id': 'answer-cancelled',
          'role': 'assistant',
          'content': 'respuesta que debe ocultarse',
        },
        {'id': 'user-cancelled', 'role': 'user', 'content': 'turno detenido'},
      ],
    );

    expect(projected.map((message) => message['content']), [
      'respuesta nueva',
      'turno nuevo',
      'turno detenido',
    ]);
    expect(projected.last['_cancelledUser'], isTrue);
  });

  test('firstUser no se proyecta sobre una ventana parcial', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: false,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'prompt repetido', firstUser: true),
      ],
      incomingNewestFirst: const [
        {
          'id': 'answer-tail',
          'role': 'assistant',
          'content': 'respuesta válida',
        },
        {'id': 'user-tail', 'role': 'user', 'content': 'prompt repetido'},
      ],
    );

    expect(projected.map((message) => message['id']), [
      'answer-tail',
      'user-tail',
    ]);
    expect(projected.last.containsKey('_cancelledUser'), isFalse);
  });

  test('firstUser nunca cae sobre un inflight sintético del mismo texto', () {
    final incoming = <Map<String, dynamic>>[
      {
        '_desktopMessageId': 'synthetic-inflight',
        '_desktopSnapshotKind': 'inflight',
        'role': 'user',
        'content': 'prompt repetido',
      },
    ];

    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingNewestFirst: incoming,
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'prompt repetido', firstUser: true),
      ],
    );

    expect(projected, incoming);
    expect(projected.single.containsKey('_cancelledUser'), isFalse);
  });

  test('tombstone anclado no salta a inflight si falta el user durable', () {
    final incoming = <Map<String, dynamic>>[
      {
        '_desktopMessageId': 'synthetic-inflight',
        '_desktopSnapshotKind': 'inflight',
        'role': 'user',
        'content': 'prompt repetido',
      },
      {
        'message_id': 'cancel-anchor',
        'role': 'assistant',
        'content': 'respuesta anterior',
      },
    ];

    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingNewestFirst: incoming,
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'prompt repetido',
          anchorMessageId: 'cancel-anchor',
        ),
      ],
    );

    expect(projected, incoming);
    expect(projected.first.containsKey('_cancelledUser'), isFalse);
  });

  test('tombstone conserva metadatos user del turno cancelado', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'turno detenido', firstUser: true),
      ],
      incomingNewestFirst: const [
        {
          'id': 'cancelled-answer',
          'role': 'assistant',
          'content': 'respuesta que debe ocultarse',
        },
        {
          'id': 'metadata-user',
          'role': 'user',
          'content': 'cambio de modelo',
          'display_kind': 'model_switch',
        },
        {'id': 'cancelled-user', 'role': 'user', 'content': 'turno detenido'},
      ],
    );

    expect(projected.map((message) => message['content']), [
      'cambio de modelo',
      'turno detenido',
    ]);
    expect(projected.last['_cancelledUser'], isTrue);
  });

  test('tombstone conserva tool y artefactos del turno cancelado', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'turno detenido', firstUser: true),
      ],
      incomingNewestFirst: const [
        {
          'id': 'cancelled-answer',
          'role': 'assistant',
          'content': 'respuesta que debe ocultarse',
        },
        {
          'role': 'tool',
          'content': 'resultado estructurado',
          'call_id': 'call-1',
        },
        {
          'role': 'artifact',
          'content': 'informe.pdf',
          'artifact_id': 'artifact-1',
        },
        {'id': 'cancelled-user', 'role': 'user', 'content': 'turno detenido'},
      ],
    );

    expect(projected.map((message) => message['role']), [
      'tool',
      'artifact',
      'user',
    ]);
    expect(projected.last['_cancelledUser'], isTrue);
  });

  test('tombstone durable sobrevive sin mensajes locales', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'turno detenido', firstUser: true),
      ],
      incomingNewestFirst: const [
        {
          'id': 'cancelled-answer',
          'role': 'assistant',
          'content': 'respuesta que debe ocultarse',
        },
        {'id': 'cancelled-user', 'role': 'user', 'content': 'turno detenido'},
      ],
    );

    expect(projected.map((message) => message['content']), ['turno detenido']);
    expect(projected.single['_cancelledUser'], isTrue);
  });

  test('cold open conserva transcript si el tombstone perdió su ancla', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'prompt compactado',
          anchorMessageId: 'anchor-eliminada',
        ),
      ],
      incomingNewestFirst: const [
        {'id': 'answer-new', 'role': 'assistant', 'content': 'respuesta nueva'},
        {'id': 'user-new', 'role': 'user', 'content': 'pregunta nueva'},
      ],
    );

    expect(projected.map((message) => message['content']), [
      'respuesta nueva',
      'pregunta nueva',
    ]);
  });

  test(
    'firstUser invalidado por compactación no oculta un prompt repetido nuevo',
    () {
      final projected = projectCancelledTurnTombstones(
        existingNewestFirst: const [],
        incomingTranscriptComplete: true,
        durableTombstones: const [
          CancelledTurnTombstone(
            content: 'mismo prompt',
            firstUser: true,
            invalidated: true,
          ),
        ],
        incomingNewestFirst: const [
          {
            'id': 'new-answer-after-compaction',
            'role': 'assistant',
            'content': 'respuesta legítima post-compaction',
          },
          {
            'id': 'new-user-after-compaction',
            'role': 'user',
            'content': 'mismo prompt',
          },
        ],
      );

      expect(projected.map((message) => message['content']), [
        'respuesta legítima post-compaction',
        'mismo prompt',
      ]);
      expect(projected.last.containsKey('_cancelledUser'), isFalse);
    },
  );

  test('refresh canónico reemplaza el snapshot viejo pese al tombstone', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [
        {'id': 'old-answer', 'role': 'assistant', 'content': 'respuesta vieja'},
        {'id': 'old-user', 'role': 'user', 'content': 'pregunta vieja'},
      ],
      incomingTranscriptComplete: true,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'turno ya compactado',
          anchorMessageId: 'anchor-eliminada',
        ),
      ],
      incomingNewestFirst: const [
        {
          'id': 'canonical-answer',
          'role': 'assistant',
          'content': 'respuesta canónica',
        },
        {
          'id': 'canonical-user',
          'role': 'user',
          'content': 'pregunta canónica',
        },
      ],
    );

    expect(projected.map((message) => message['id']), [
      'canonical-answer',
      'canonical-user',
    ]);
  });

  test('tombstone no cae por texto sobre una ventana parcial', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: false,
      durableTombstones: const [
        CancelledTurnTombstone(
          content: 'prompt repetido',
          anchorMessageId: 'missing-anchor',
        ),
      ],
      incomingNewestFirst: const [
        {'role': 'assistant', 'content': 'respuesta legítima reciente'},
        {'role': 'user', 'content': 'prompt repetido'},
      ],
    );

    expect(projected.map((message) => message['content']), [
      'respuesta legítima reciente',
      'prompt repetido',
    ]);
    expect(projected.last.containsKey('_cancelledUser'), isFalse);
  });

  test(
    'loadMessages reaplica tombstone restaurado tras recrear proceso',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'restore-load',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'turno detenido',
            anchorMessageId: 'anchor-before',
          ),
        ],
        storedMessageLoader: (_, _) async => const [
          {
            'id': 'anchor-before',
            'role': 'assistant',
            'content': 'respuesta anterior',
          },
          {'id': 'cancelled-user', 'role': 'user', 'content': 'turno detenido'},
          {
            'id': 'cancelled-answer',
            'role': 'assistant',
            'content': 'respuesta que no debe reaparecer',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 3);

      expect(chat.messages.map((message) => message['content']), [
        'turno detenido',
        'respuesta anterior',
      ]);
      expect(chat.messages.first['_cancelledUser'], isTrue);
    },
  );

  test(
    'close/reopen tras compactación conserva el transcript canónico',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'restore-compacted',
        gateway,
        initialCancelledTurnTombstones: const [
          CancelledTurnTombstone(
            content: 'turno compactado',
            anchorMessageId: 'anchor-eliminada',
          ),
        ],
        storedMessageLoader: (_, _) async => const [
          {
            'id': 'compacted-user',
            'role': 'user',
            'content': 'resumen tras compactar',
          },
          {
            'id': 'compacted-answer',
            'role': 'assistant',
            'content': 'historial canónico preservado',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(expectedMessageCount: 2);

      expect(chat.messages.map((message) => message['content']), [
        'historial canónico preservado',
        'resumen tras compactar',
      ]);
    },
  );

  test('Stop publica un tombstone durable anclado', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway();
    // The fake gateway never streams a terminal after `session.interrupt`,
    // so Stop finalizes when its settle window (min(recovery attempt
    // timeout, 2 s)) runs out. With the default 15 s attempt timeout that
    // window was exactly 2 s — the same as `_waitUntil`'s deadline — and the
    // tombstone landed at ~2.02 s: a coin flip. Bound the window like the
    // sibling Stop tests so the wait has real slack.
    final chat = _recoverableChat(
      'persist-cancel',
      gateway,
      desktopRecoveryAttemptTimeout: const Duration(milliseconds: 200),
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);
    chat.markStoredSessionMissing();

    await chat.send(
      fullText: 'turno que se detiene',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('persist-cancel-1', _NoopOutbox()),
    );
    chat.cancel();
    await _waitUntil(() => recorded.isNotEmpty);

    expect(recorded.single.content, 'turno que se detiene');
    expect(recorded.single.firstUser, isTrue);
    expect(recorded.single.anchorMessageId, isNull);
  });

  test(
    'dos Stop consecutivos rehidratan el ancla durable entre turnos',
    () async {
      final recorded = <CancelledTurnTombstone>[];
      final durable = <Map<String, dynamic>>[];
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'two-durable-stops',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
        storedMessageLoader: (_, _) async => List.of(durable),
        onCancelledTurn: (tombstone) async => recorded.add(tombstone),
      );
      addTearDown(chat.dispose);
      chat.markStoredSessionMissing();

      await chat.send(
        fullText: 'primer turno detenido',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('two-durable-stops-1', _NoopOutbox()),
      );
      await chat.cancel();
      await _waitUntil(() => recorded.isNotEmpty);
      durable.add(const {
        'message_id': 'first-cancelled-user',
        'role': 'user',
        'content': 'primer turno detenido',
        'timestamp': 50,
      });
      await chat.loadMessages(expectedMessageCount: durable.length);

      final accepted = await chat.send(
        fullText: 'segundo turno detenido',
        model: 'hermes-agent',
        history: chat.buildHistory(),
        delivery: _delivery('two-durable-stops-2', _NoopOutbox()),
      );
      expect(accepted, isTrue);
      gateway.initialSnapshot = DesktopSessionSnapshot(
        runtimeSessionId: chat.desktopRuntimeSessionId!,
        storedSessionId: chat.serverSessionId,
        created: false,
        messagesProvided: false,
        messageCount: durable.length,
        running: true,
        inflight: DesktopInflightTurn(
          user: 'segundo turno detenido',
          streaming: true,
          startedAt: DateTime.fromMillisecondsSinceEpoch(100000, isUtc: true),
        ),
      );
      await chat.cancel();

      final created = recorded
          .where((tombstone) => tombstone.cancelledMessageId == null)
          .toList(growable: false);
      expect(created, hasLength(2));
      expect(created.first.firstUser, isTrue);
      expect(created.last.firstUser, isFalse);
      expect(created.last.anchorMessageId, 'first-cancelled-user');
      expect(recorded[1].cancelledMessageId, 'first-cancelled-user');
    },
  );

  for (final sameAnnotation in [true, false]) {
    test(
      'mention Stop retains exact annotation evidence: $sameAnnotation',
      () async {
        const mention = BotMention(
          connectionId: 'fixture',
          profile: 'ops',
          handle: 'ops',
        );
        final note = buildBotMentionAnnotation([mention]);
        final prompt = appendBotMentionNote('segundo turno @ops', note);
        final recorded = <CancelledTurnTombstone>[];
        final durable = <Map<String, dynamic>>[];
        final gateway = _LifecycleRecoverableGateway();
        final chat = _recoverableChat(
          'two-durable-stops',
          gateway,
          desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
          storedMessageLoader: (_, _) async => List.of(durable),
          onCancelledTurn: (tombstone) async => recorded.add(tombstone),
        );
        addTearDown(chat.dispose);
        chat.markStoredSessionMissing();

        await chat.send(
          fullText: 'primer turno detenido',
          model: 'hermes-agent',
          history: const [],
          delivery: _delivery('two-durable-stops-1', _NoopOutbox()),
        );
        await chat.cancel();
        await _waitUntil(() => recorded.isNotEmpty);
        durable.add(const {
          'message_id': 'first-cancelled-user',
          'role': 'user',
          'content': 'primer turno detenido',
          'timestamp': 50,
        });
        await chat.loadMessages(expectedMessageCount: durable.length);

        final accepted = await chat.send(
          fullText: prompt,
          model: 'hermes-agent',
          history: chat.buildHistory(),
          delivery: ActiveTurnDelivery(
            prepared: _delivery('two-durable-stops-2', _NoopOutbox()).current
                .copyWith(
                  text: 'segundo turno @ops',
                  fullText: 'segundo turno @ops',
                  desktopText: 'segundo turno @ops',
                  mentionAnnotation: note,
                  mentions: [mention],
                ),
            store: _NoopOutbox(),
          ),
        );
        expect(accepted, isTrue);
        gateway.initialSnapshot = DesktopSessionSnapshot(
          runtimeSessionId: chat.desktopRuntimeSessionId!,
          storedSessionId: chat.serverSessionId,
          created: false,
          messagesProvided: false,
          messageCount: durable.length,
          running: true,
          inflight: DesktopInflightTurn(
            user: sameAnnotation
                ? prompt
                : prompt.replaceFirst(
                    'agent profile "ops"',
                    'agent profile "other"',
                  ),
            streaming: true,
            startedAt: DateTime.fromMillisecondsSinceEpoch(100000, isUtc: true),
          ),
        );
        if (!sameAnnotation) {
          await chat.loadMessages(expectedMessageCount: durable.length);
        }
        expect(
          chat.messages.where((m) => m['role'] == 'user').first['content'],
          'segundo turno @ops',
        );
        expect(
          chat.internalMessagesForTesting
              .where((m) => m['role'] == 'user')
              .first['content'],
          sameAnnotation
              ? prompt
              : prompt.replaceFirst(
                  'agent profile "ops"',
                  'agent profile "other"',
                ),
        );
        if (!sameAnnotation) {
          await chat.cancel();
          await Future<void>.delayed(Duration.zero);
          expect(gateway.interruptCalls, 2);
          expect(
            recorded.every(
              (tombstone) => tombstone.content == 'primer turno detenido',
            ),
            isTrue,
          );
          expect(
            recorded.where((tombstone) => tombstone.content == prompt),
            isEmpty,
          );
          expect(chat.isStreaming, isFalse);
          return;
        }
        await chat.cancel();

        final created = recorded
            .where((tombstone) => tombstone.cancelledMessageId == null)
            .toList(growable: false);
        expect(created, hasLength(2));
        expect(created.first.firstUser, isTrue);
        expect(created.last.firstUser, isFalse);
        expect(created.last.anchorMessageId, 'first-cancelled-user');
        expect(recorded[1].cancelledMessageId, 'first-cancelled-user');
      },
    );
  }

  test(
    'resume 4007 más REST vacío autoriza firstUser del primer Stop',
    () async {
      final recorded = <CancelledTurnTombstone>[];
      final gateway = _LifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'session not found',
          code: 4007,
        );
      final chat = _recoverableChat(
        'missing-before-first-stop',
        gateway,
        storedMessageLoader: (_, _) async => const [],
        onCancelledTurn: (tombstone) async => recorded.add(tombstone),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages();
      expect(chat.storedSessionKnownMissing, isTrue);

      gateway.resumeExistingError = null;
      await chat.send(
        fullText: 'primer turno tras confirmar que no existe',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('missing-before-first-stop-1', _NoopOutbox()),
      );
      await chat.cancel();

      expect(recorded, hasLength(1));
      expect(recorded.single.firstUser, isTrue);
      expect(recorded.single.anchorMessageId, isNull);
    },
  );

  test('Stop usa el id durable anterior como ancla', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'persist-anchor',
      gateway,
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting.add({
      'id': 'durable-before-turn',
      'role': 'assistant',
      'content': 'respuesta anterior',
    });

    await chat.send(
      fullText: 'turno anclado',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('persist-anchor-1', _NoopOutbox()),
    );
    await chat.cancel();

    expect(recorded, hasLength(1));
    expect(recorded.single.anchorMessageId, 'durable-before-turn');
    expect(recorded.single.firstUser, isFalse);
  });

  test('Stop usa una fila SQLite numérica como ancla exacta', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'persist-numeric-row-anchor',
      gateway,
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);
    // `/api/sessions/:id/messages` entrega el `messages.id` de SQLite como
    // número. No debe convertirse al string "73", pero sí es una identidad
    // durable exacta que Desktop también proyecta como `_desktopRowId`.
    chat.internalMessagesForTesting.add(const {
      'id': 73,
      'role': 'assistant',
      'content': 'respuesta anterior con row id',
    });

    await chat.send(
      fullText: 'turno anclado por fila',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('persist-numeric-row-anchor-1', _NoopOutbox()),
    );

    await chat.cancel();

    expect(recorded, hasLength(1));
    expect(recorded.single.anchorMessageId, isNull);
    expect(recorded.single.anchorRowId, 73);
    expect(recorded.single.cancelledMessageId, isNull);
    expect(recorded.single.cancelledRowId, isNull);
    expect(
      CancelledTurnTombstone.fromJson(
        recorded.single.stamped(123).toJson(),
      )?.anchorRowId,
      73,
    );
    expect(chat.isStreaming, isFalse);
  });

  test(
    'Stop tolera que el ancla se ligue a un target mientras se guarda',
    () async {
      final firstWriteStarted = Completer<void>();
      final firstWriteGate = Completer<void>();
      final recorded = <CancelledTurnTombstone>[];
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'persist-identity-upgrade-race',
        gateway,
        onCancelledTurn: (tombstone) {
          recorded.add(tombstone);
          if (!firstWriteStarted.isCompleted) {
            firstWriteStarted.complete();
            return firstWriteGate.future;
          }
          return Future<void>.value();
        },
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting.add(const {
        'message_id': 'durable-before-upgrade',
        'role': 'assistant',
        'content': 'respuesta anterior',
      });

      await chat.send(
        fullText: 'turno cuya identidad se hidrata',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('persist-identity-upgrade-race-1', _NoopOutbox()),
      );
      final cancellation = chat.cancel();
      await firstWriteStarted.future;

      final userIndex = chat.messages.indexWhere(isRealUserTurn);
      expect(userIndex, greaterThanOrEqualTo(0));
      // Simula la sustitución autoritativa que puede publicar REST/snapshot
      // mientras FlutterSecureStorage confirma el tombstone anclado.
      chat.internalMessagesForTesting[userIndex] = const {
        'message_id': 'durable-current-after-upgrade',
        'role': 'user',
        'content': 'turno cuya identidad se hidrata',
      };
      firstWriteGate.complete();

      await cancellation;

      expect(chat.isStreaming, isFalse);
      expect(
        chat.messages.singleWhere(isRealUserTurn)['_cancelledUser'],
        isTrue,
      );
    },
  );

  test(
    'Stop no cruza un usuario histórico sin id para buscar un ancla',
    () async {
      final recorded = <CancelledTurnTombstone>[];
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'persist-anchor-across-idless-user',
        gateway,
        onCancelledTurn: (tombstone) async => recorded.add(tombstone),
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting.addAll(const [
        {
          'role': 'assistant',
          'content': 'respuesta legítima del turno repetido anterior',
        },
        {'role': 'user', 'content': 'mismo prompt'},
        {
          'id': 'too-old-to-anchor-current-turn',
          'role': 'assistant',
          'content': 'respuesta todavía más antigua',
        },
      ]);

      await chat.send(
        fullText: 'mismo prompt',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery(
          'persist-anchor-across-idless-user-1',
          _NoopOutbox(),
        ),
      );

      await chat.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(gateway.interruptCalls, 1);
      expect(recorded, isEmpty);
      expect(chat.isStreaming, isFalse);
      expect(
        chat.messages.any(
          (message) =>
              message['content'] ==
                  'respuesta legítima del turno repetido anterior' &&
              message['_cancelled'] != true,
        ),
        isTrue,
      );
    },
  );

  test('Stop crea el tombstone desde todos los aliases exactos', () async {
    for (final alias in const ['_desktopMessageId', 'message_id', 'id']) {
      final recorded = <CancelledTurnTombstone>[];
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'persist-anchor-$alias',
        gateway,
        onCancelledTurn: (tombstone) async => recorded.add(tombstone),
      );
      addTearDown(chat.dispose);
      final durableId = '  durable-$alias  ';
      chat.internalMessagesForTesting.add({
        alias: durableId,
        'role': 'assistant',
        'content': 'respuesta anterior por $alias',
      });

      await chat.send(
        fullText: 'turno anclado por $alias',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('persist-anchor-$alias-1', _NoopOutbox()),
      );
      await chat.cancel();

      expect(recorded, hasLength(1), reason: alias);
      expect(recorded.single.anchorMessageId, durableId, reason: alias);
      expect(recorded.single.firstUser, isFalse, reason: alias);
    }
  });

  test('Stop no crea un ancla desde un row id decimal malformado', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'numeric-anchor',
      gateway,
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting.add(const {
      'id': 42.0,
      'role': 'assistant',
      'content': 'respuesta anterior sin identidad válida',
    });

    await chat.send(
      fullText: 'turno sin ancla durable',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('numeric-anchor-1', _NoopOutbox()),
    );

    await chat.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(gateway.interruptCalls, 1);
    expect(recorded, isEmpty);
    expect(chat.isStreaming, isFalse);
  });

  test('tombstone por row id cruza los aliases numéricos sin normalizar', () {
    for (final rowAlias in const ['_desktopRowId', 'row_id', 'id']) {
      final projected = projectCancelledTurnTombstones(
        existingNewestFirst: const [],
        incomingTranscriptComplete: false,
        durableTombstones: const [
          CancelledTurnTombstone(
            content: 'turno detenido por row id',
            cancelledRowId: 74,
          ),
        ],
        incomingNewestFirst: [
          const {
            'id': 75,
            'role': 'assistant',
            'content': 'respuesta cancelada',
          },
          {
            rowAlias: 74,
            'role': 'user',
            'content': 'turno detenido por row id',
          },
        ],
      );

      expect(projected, hasLength(1), reason: rowAlias);
      expect(projected.single['_cancelledUser'], isTrue, reason: rowAlias);
      expect(
        canonicalTranscriptMessageId(projected.single),
        isNull,
        reason: rowAlias,
      );
      expect(canonicalTranscriptRowId(projected.single), 74, reason: rowAlias);
    }
  });

  test('tombstone row id nunca coincide con message id string homónimo', () {
    final projected = projectCancelledTurnTombstones(
      existingNewestFirst: const [],
      incomingTranscriptComplete: false,
      durableTombstones: const [
        CancelledTurnTombstone(content: 'prompt legítimo', cancelledRowId: 42),
      ],
      incomingNewestFirst: const [
        {
          'message_id': 'answer-42',
          'role': 'assistant',
          'content': 'respuesta legítima',
        },
        {'id': '42', 'role': 'user', 'content': 'prompt legítimo'},
      ],
    );

    expect(projected, hasLength(2));
    expect(projected.last.containsKey('_cancelledUser'), isFalse);
    expect(canonicalTranscriptMessageId(projected.last), '42');
    expect(canonicalTranscriptRowId(projected.last), isNull);
  });

  test(
    'tombstone enriquecido no cae al ancla ante una coordenada conflictiva',
    () {
      for (final conflictingUser in const [
        {
          'message_id': 'cancelled-message',
          'row_id': 43,
          'role': 'user',
          'content': 'prompt repetido',
        },
        {
          'message_id': 'otro-message',
          'row_id': 42,
          'role': 'user',
          'content': 'prompt repetido',
        },
      ]) {
        final projected = projectCancelledTurnTombstones(
          existingNewestFirst: const [],
          incomingTranscriptComplete: true,
          durableTombstones: const [
            CancelledTurnTombstone(
              content: 'prompt repetido',
              anchorMessageId: 'older-anchor',
              cancelledMessageId: 'cancelled-message',
              cancelledRowId: 42,
            ),
          ],
          incomingNewestFirst: [
            const {
              'message_id': 'answer-current',
              'role': 'assistant',
              'content': 'respuesta legítima',
            },
            conflictingUser,
            const {
              'message_id': 'older-anchor',
              'role': 'assistant',
              'content': 'respuesta anterior',
            },
          ],
        );

        expect(projected, hasLength(3));
        expect(projected[1].containsKey('_cancelledUser'), isFalse);
      }
    },
  );

  test('Stop no espera confirmación del almacenamiento durable', () async {
    final gate = Completer<void>();
    final events = <ActiveChatEvent>[];
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'persist-ack',
      gateway,
      onCancelledTurn: (_) => gate.future,
      onEvent: events.add,
    );
    addTearDown(chat.dispose);
    chat.markStoredSessionMissing();

    await chat.send(
      fullText: 'turno durable',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('persist-ack-1', _NoopOutbox()),
    );
    var completed = false;
    final cancel = chat.cancel().then((_) => completed = true);
    await cancel;
    expect(completed, isTrue);
    expect(gate.isCompleted, isFalse);
    expect(chat.isStreaming, isFalse);
    expect(chat.hasPendingDurableCancellation, isTrue);
    expect(events, contains(ActiveChatEvent.cancelled));
    gate.complete();
    await _waitUntil(() => !chat.hasPendingDurableCancellation);
  });

  test(
    'Stop sin ancla durable omite tombstone pero confirma localmente',
    () async {
      var persisted = 0;
      final events = <ActiveChatEvent>[];
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'missing-anchor',
        gateway,
        onCancelledTurn: (_) async => persisted++,
        onEvent: events.add,
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting.add({
        'role': 'user',
        'content': 'turno histórico sin id',
      });

      await chat.send(
        fullText: 'turno sin ancla',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('missing-anchor-1', _NoopOutbox()),
      );

      await chat.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(gateway.interruptCalls, 1);
      expect(persisted, 0);
      expect(chat.isStreaming, isFalse);
      expect(events, contains(ActiveChatEvent.cancelled));
    },
  );

  test('Stop no infiere firstUser si la sesión aún no se hidrató', () async {
    final recorded = <CancelledTurnTombstone>[];
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'unknown-empty-session',
      gateway,
      onCancelledTurn: (tombstone) async => recorded.add(tombstone),
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'turno antes de cargar historial',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('unknown-empty-session-1', _NoopOutbox()),
    );

    await chat.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(gateway.interruptCalls, 1);
    expect(recorded, isEmpty);
    expect(chat.isStreaming, isFalse);
  });

  test('fallo durable no bloquea Stop ni el envío siguiente', () async {
    var persistenceAttempts = 0;
    final gateway = _LifecycleRecoverableGateway();
    final chat = _recoverableChat(
      'persist-failure',
      gateway,
      onCancelledTurn: (_) async {
        persistenceAttempts++;
        if (persistenceAttempts == 1) {
          throw StateError('keystore failed');
        }
      },
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting.add({
      'role': 'assistant',
      'content': 'respuesta anterior',
      'id': 'anchor-before-failure',
    });

    await chat.send(
      fullText: 'turno detenido',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('persist-failure-1', _NoopOutbox()),
    );
    await chat.cancel();
    await _waitUntil(() => persistenceAttempts == 1);

    expect(
      await chat.send(
        fullText: 'turno posterior permitido',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('persist-failure-2', _NoopOutbox()),
      ),
      isTrue,
    );
    expect(gateway.submitCalls, 2);
    expect(chat.isStreaming, isTrue);
    await chat.cancel();
    expect(gateway.interruptCalls, 2);
    expect(persistenceAttempts, 1);
    expect(chat.isStreaming, isFalse);
  });

  test(
    'terminal durante write fallido no reabre Stop ni bloquea el turno siguiente',
    () async {
      final gate = Completer<void>();
      var attempts = 0;
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'terminal-during-write',
        gateway,
        onCancelledTurn: (_) {
          attempts++;
          return attempts == 1 ? gate.future : Future<void>.value();
        },
      );
      addTearDown(chat.dispose);
      chat.internalMessagesForTesting.add({
        'role': 'assistant',
        'content': 'ancla',
        'id': 'anchor-terminal',
      });
      await chat.send(
        fullText: 'turno',
        model: 'hermes-agent',
        history: const [],
      );

      final firstCancel = chat.cancel();
      gateway.emit('message.complete');
      await firstCancel;
      expect(chat.isStreaming, isFalse);
      gate.completeError(StateError('keystore unavailable'));
      await Future<void>.delayed(Duration.zero);

      expect(
        await chat.send(
          fullText: 'turno posterior',
          model: 'hermes-agent',
          history: const [],
        ),
        isTrue,
      );
      expect(chat.isStreaming, isTrue);
      await chat.cancel();
      expect(gateway.interruptCalls, 2);
      expect(attempts, 1);
      expect(chat.isStreaming, isFalse);
    },
  );

  test('store cifrado restaura tombstones tras recrear el proceso', () async {
    String? encryptedPayload;
    Future<String?> read() async => encryptedPayload;
    Future<void> write(String value) async => encryptedPayload = value;

    final first = CancelledTurnTombstoneStore(
      read: read,
      write: write,
      nowMs: () => 1000,
    );
    await first.initialize();
    await first.add(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
      tombstone: const CancelledTurnTombstone(
        content: 'turno detenido',
        anchorMessageId: 'anchor-3',
      ),
    );

    final restoredStore = CancelledTurnTombstoneStore(
      read: read,
      write: write,
      nowMs: () => 1001,
    );
    await restoredStore.initialize();
    final restored = restoredStore.load(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
    );

    expect(restored, hasLength(1));
    expect(restored.single.content, 'turno detenido');
    expect(restored.single.matchesContent('turno detenido'), isTrue);
    expect(restored.single.anchorMessageId, 'anchor-3');
  });

  test('reinicio frío migra un scope legacy con tombstone singleton', () async {
    final scope = jsonEncode(const [
      'conn',
      'generation',
      'default',
      'session',
    ]);
    final payload = jsonEncode({
      scope: const {
        'content': 'turno detenido',
        'anchor_message_id': 'anchor-legacy',
        'first_user': false,
        'created_at_ms': 1000,
      },
    });
    final store = CancelledTurnTombstoneStore(
      read: () async => payload,
      write: (_) async {},
    );

    await store.initialize();

    final restored = store.load(
      connectionId: 'conn',
      generation: 'generation',
      profile: 'default',
      sessionId: 'session',
    );
    expect(restored, hasLength(1));
    expect(restored.single.anchorMessageId, 'anchor-legacy');
  });

  test(
    'reinicio frío descarta solo el scope ilegible y conserva los válidos',
    () async {
      final invalidScope = jsonEncode(const [
        'conn',
        'generation',
        'default',
        'invalid-session',
      ]);
      final validScope = jsonEncode(const [
        'conn',
        'generation',
        'default',
        'valid-session',
      ]);
      final payload = jsonEncode({
        invalidScope: const {'unexpected': true},
        validScope: const [
          {
            'content': 'otro turno detenido',
            'anchor_message_id': 'valid-anchor',
            'first_user': false,
            'created_at_ms': 1001,
          },
        ],
      });
      var writes = 0;
      final store = CancelledTurnTombstoneStore(
        read: () async => payload,
        write: (_) async => writes++,
      );

      await store.initialize();

      expect(
        store.load(
          connectionId: 'conn',
          generation: 'generation',
          profile: 'default',
          sessionId: 'invalid-session',
        ),
        isEmpty,
      );
      expect(
        store
            .load(
              connectionId: 'conn',
              generation: 'generation',
              profile: 'default',
              sessionId: 'valid-session',
            )
            .single
            .anchorMessageId,
        'valid-anchor',
      );
      expect(writes, 0);
    },
  );

  test(
    'reinicio frío descarta un scope mixto sin reaplicar su tombstone',
    () async {
      final mixedScope = jsonEncode(const [
        'conn',
        'generation',
        'default',
        'mixed-session',
      ]);
      final validScope = jsonEncode(const [
        'conn',
        'generation',
        'default',
        'valid-session',
      ]);
      final payload = jsonEncode({
        mixedScope: const [
          {
            'content': 'turno que pudo invalidarse',
            'anchor_message_id': 'mixed-anchor',
            'first_user': false,
            'created_at_ms': 1000,
          },
          {'invalidated': 'corrupt'},
        ],
        validScope: const [
          {
            'content': 'turno válido',
            'anchor_message_id': 'valid-anchor',
            'first_user': false,
            'created_at_ms': 1001,
          },
        ],
      });
      final store = CancelledTurnTombstoneStore(
        read: () async => payload,
        write: (_) async {},
      );

      await store.initialize();

      expect(
        store.load(
          connectionId: 'conn',
          generation: 'generation',
          profile: 'default',
          sessionId: 'mixed-session',
        ),
        isEmpty,
      );
      expect(
        store.load(
          connectionId: 'conn',
          generation: 'generation',
          profile: 'default',
          sessionId: 'valid-session',
        ),
        hasLength(1),
      );
    },
  );

  test(
    'store persiste los aliases exactos de sesión en una sola escritura',
    () async {
      String? encryptedPayload;
      var writes = 0;
      final store = CancelledTurnTombstoneStore(
        read: () async => encryptedPayload,
        write: (value) async {
          writes++;
          encryptedPayload = value;
        },
        nowMs: () => 1000,
      );
      await store.initialize();

      await store.addAliases(
        connectionId: 'conn',
        profile: 'default',
        sessionIds: const [
          'mobile-route',
          'desktop-stored',
          'mobile-route',
          '',
        ],
        tombstone: const CancelledTurnTombstone(
          content: 'turno detenido',
          firstUser: true,
        ),
      );

      expect(writes, 1);
      for (final sessionId in const ['mobile-route', 'desktop-stored']) {
        final restored = store.load(
          connectionId: 'conn',
          profile: 'default',
          sessionId: sessionId,
        );
        expect(restored, hasLength(1), reason: sessionId);
        expect(restored.single.createdAtMs, 1000, reason: sessionId);
      }
      expect(encryptedPayload, isNotNull);
    },
  );

  test('tombstone persistido conserva el id opaco sin normalizarlo', () {
    final restored = CancelledTurnTombstone.fromJson(const {
      'content': 'turno detenido',
      'anchor_message_id': '  opaque-anchor  ',
      'first_user': false,
      'created_at_ms': 1000,
    });

    expect(restored, isNotNull);
    expect(restored!.anchorMessageId, '  opaque-anchor  ');
  });

  test('store conserva row ids tipados y separados de message ids', () async {
    String? encryptedPayload;
    final store = CancelledTurnTombstoneStore(
      read: () async => encryptedPayload,
      write: (value) async => encryptedPayload = value,
      nowMs: () => 1000,
    );
    await store.initialize();

    await store.add(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
      tombstone: const CancelledTurnTombstone(
        content: 'mismo prompt',
        cancelledRowId: 42,
      ),
    );
    await store.add(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
      tombstone: const CancelledTurnTombstone(
        content: 'mismo prompt',
        cancelledMessageId: '42',
      ),
    );

    final restored = store.load(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
    );
    expect(restored, hasLength(2));
    expect(
      restored.any(
        (item) => item.cancelledRowId == 42 && item.cancelledMessageId == null,
      ),
      isTrue,
    );
    expect(
      restored.any(
        (item) =>
            item.cancelledMessageId == '42' && item.cancelledRowId == null,
      ),
      isTrue,
    );
  });

  test(
    'store distingue tombstones target-only con prompts repetidos',
    () async {
      String? encryptedPayload;
      var now = 1000;
      final store = CancelledTurnTombstoneStore(
        read: () async => encryptedPayload,
        write: (value) async => encryptedPayload = value,
        nowMs: () => now++,
      );
      await store.initialize();

      for (final id in const ['target-repeat-1', 'target-repeat-2']) {
        await store.add(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
          tombstone: CancelledTurnTombstone(
            content: 'mismo prompt',
            cancelledMessageId: id,
          ),
        );
      }
      await store.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'mismo prompt',
          cancelledMessageId: 'target-repeat-1',
          invalidated: true,
        ),
      );

      final restored = store.load(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
      );
      expect(restored, hasLength(2));
      expect(restored.map((item) => item.cancelledMessageId).toSet(), {
        'target-repeat-1',
        'target-repeat-2',
      });
      expect(
        restored
            .singleWhere((item) => item.cancelledMessageId == 'target-repeat-1')
            .invalidated,
        isTrue,
      );
    },
  );

  test(
    'store falla cerrado y puede reintentar tras error de lectura',
    () async {
      var failRead = true;
      var writes = 0;
      final store = CancelledTurnTombstoneStore(
        read: () async {
          if (failRead) throw StateError('keystore unavailable');
          return null;
        },
        write: (_) async => writes++,
        nowMs: () => 1000,
      );

      await expectLater(store.initialize(), throwsStateError);
      expect(
        () => store.load(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
        ),
        throwsStateError,
      );
      expect(writes, 0);

      failRead = false;
      await store.initialize();
      await store.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'turno detenido',
          firstUser: true,
        ),
      );
      expect(writes, 1);
    },
  );

  test('store no sobrescribe JSON cifrado corrupto', () async {
    var writes = 0;
    final store = CancelledTurnTombstoneStore(
      read: () async => '{corrupt',
      write: (_) async => writes++,
      nowMs: () => 1000,
    );

    await expectLater(store.initialize(), throwsFormatException);
    expect(writes, 0);
    await expectLater(
      store.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'turno detenido',
          firstUser: true,
        ),
      ),
      throwsFormatException,
    );
    expect(writes, 0);
  });

  test(
    'store no publica en caché antes de confirmar escritura cifrada',
    () async {
      final writeGate = Completer<void>();
      final store = CancelledTurnTombstoneStore(
        read: () async => null,
        write: (_) => writeGate.future,
        nowMs: () => 1000,
      );
      await store.initialize();

      final pending = store.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'turno detenido',
          firstUser: true,
        ),
      );

      expect(
        store.load(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
        ),
        isEmpty,
      );
      writeGate.complete();
      await pending;
      expect(
        store.load(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
        ),
        hasLength(1),
      );
    },
  );

  test('store aísla generaciones distintas del mismo backend lógico', () async {
    final store = CancelledTurnTombstoneStore(
      read: () async => null,
      write: (_) async {},
    );
    await store.initialize();
    await store.add(
      connectionId: 'conn',
      profile: 'default',
      sessionId: 'session',
      generation: 'host-a:443',
      tombstone: const CancelledTurnTombstone(
        content: 'privado',
        firstUser: true,
      ),
    );

    expect(
      store.load(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        generation: 'host-b:443',
      ),
      isEmpty,
    );
  });

  test('store borra una sesión sin afectar otra conexión', () async {
    String? payload;
    final store = CancelledTurnTombstoneStore(
      read: () async => payload,
      write: (value) async => payload = value,
    );
    await store.initialize();
    for (final connection in ['conn-a', 'conn-b']) {
      await store.add(
        connectionId: connection,
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'privado',
          firstUser: true,
        ),
      );
    }

    expect(
      await store.removeSession(
        connectionId: 'conn-a',
        profile: 'default',
        sessionId: 'session',
      ),
      1,
    );
    expect(
      store.load(
        connectionId: 'conn-a',
        profile: 'default',
        sessionId: 'session',
      ),
      isEmpty,
    );
    expect(
      store.load(
        connectionId: 'conn-b',
        profile: 'default',
        sessionId: 'session',
      ),
      hasLength(1),
    );
  });

  test('store borra todos los scopes de una conexión', () async {
    String? payload;
    final store = CancelledTurnTombstoneStore(
      read: () async => payload,
      write: (value) async => payload = value,
    );
    await store.initialize();
    for (final session in ['one', 'two']) {
      await store.add(
        connectionId: 'conn-a',
        profile: 'default',
        sessionId: session,
        tombstone: const CancelledTurnTombstone(
          content: 'privado',
          firstUser: true,
        ),
      );
    }

    expect(await store.removeConnection('conn-a'), 2);
    expect(payload, isNot(contains('privado')));
  });

  test(
    'cleanup fallido queda en cola durable y se reintenta al iniciar',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      String? payload;
      var failWrites = false;
      final store = CancelledTurnTombstoneStore(
        read: () async => payload,
        write: (value) async {
          if (failWrites) throw StateError('keystore unavailable');
          payload = value;
        },
      );
      await store.initialize();
      await store.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'privado',
          firstUser: true,
        ),
      );
      failWrites = true;
      final first = ActiveChatService(prefs: prefs, cancelledTurnStore: store);
      await expectLater(
        first.clearCancelledTurnsForSession(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        prefs.getStringList('cancelled_turn_cleanup_pending_v1'),
        isNotEmpty,
      );

      failWrites = false;
      ActiveChatService(prefs: prefs, cancelledTurnStore: store);
      await _waitUntil(
        () => store
            .load(
              connectionId: 'conn',
              profile: 'default',
              sessionId: 'session',
            )
            .isEmpty,
      );
      expect(prefs.getStringList('cancelled_turn_cleanup_pending_v1'), isEmpty);
    },
  );

  test(
    'store conserva tombstones antiguos mientras el servidor pueda retenerlos',
    () async {
      String? encryptedPayload;
      Future<String?> read() async => encryptedPayload;
      Future<void> write(String value) async => encryptedPayload = value;
      final first = CancelledTurnTombstoneStore(
        read: read,
        write: write,
        nowMs: () => 1000,
      );
      await first.initialize();
      await first.add(
        connectionId: 'conn',
        profile: 'default',
        sessionId: 'session',
        tombstone: const CancelledTurnTombstone(
          content: 'turno detenido',
          anchorMessageId: 'anchor-3',
        ),
      );

      final expired = CancelledTurnTombstoneStore(
        read: read,
        write: write,
        nowMs: () => 1000 + Duration.millisecondsPerDay * 31,
      );
      await expired.initialize();

      expect(
        expired.load(
          connectionId: 'conn',
          profile: 'default',
          sessionId: 'session',
        ),
        hasLength(1),
      );
    },
  );

  test(
    'tras un corte legacy conserva el turno hasta una parada explícita',
    () async {
      final gateway = _DroppingDesktopGateway(
        canonicalStoredId: '20260716_canonical',
      );
      final api = testApiClient(
        baseUrl: 'http://127.0.0.1:1',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      );
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: SavedConnection(
          id: 'conn-drop',
          label: 'Drop',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'test-key',
          kind: InstanceKind.vps,
        ),
        sessionId: 'session-drop',
        sessionTitle: 'Drop',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
      );
      addTearDown(chat.dispose);

      chat.send(fullText: 'primero', model: 'hermes-agent', history: const []);
      await _waitUntil(() => gateway.submitCalls == 1);
      expect(gateway.resumeCalls, 1);

      gateway.drop();
      await _waitUntil(() => chat.awaitingDurableTurnRecovery);

      expect(chat.messages.where((row) => row['role'] == 'assistant_error'), isEmpty);
      await chat.cancel();

      chat.send(fullText: 'segundo', model: 'hermes-agent', history: const []);
      await _waitUntil(() => gateway.submitCalls == 2);

      expect(gateway.resumeCalls, 2);
      expect(gateway.resumedStoredIds, ['session-drop', '20260716_canonical']);
      expect(chat.state, ChatPipelineState.waiting);
    },
  );

  test(
    'contract future-capability: cobertura completa reanuda corte idempotente',
    () async {
      final gateway = _RecoverableDesktopGateway();
      final api = testApiClient(
        baseUrl: 'http://127.0.0.1:1',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      );
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: SavedConnection(
          id: 'conn-recover',
          label: 'Recover',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'test-key',
          kind: InstanceKind.vps,
        ),
        sessionId: 'session-recover',
        sessionTitle: 'Recover',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        turnIdempotencyCapability: () async => true,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'una sola vez',
        model: 'hermes-agent',
        history: const [],
        delivery: ActiveTurnDelivery(
          prepared: PreparedTurn(
            connectionId: 'conn-recover',
            sessionId: 'session-recover',
            clientTurnId: 'client-turn',
            createdAtMs: 1,
            updatedAtMs: 1,
            text: 'una sola vez',
            attachments: const [],
            model: 'hermes-agent',
            profile: '',
          ),
          store: _NoopOutbox(),
        ),
      );
      expect(gateway.submitCalls, 1);

      gateway.drop();
      await _waitUntil(() => gateway.statusCalls == 1);

      expect(gateway.submitCalls, 1);
      expect(gateway.resumeCalls, 2);
      expect(chat.state, ChatPipelineState.executing);
    },
  );

  test('commit false never calls markRunning during recovery', () async {
    final gateway = _RecoverableDesktopGateway()
      ..invalidateRecoveryAfterValidation = true;
    final chat = _recoverableChat(
      'commit-false-running',
      gateway,
      desktopRecoveryBackoff: const [Duration(milliseconds: 20)],
    );
    addTearDown(chat.dispose);
    final delivery = _CountingDelivery(
      prepared: PreparedTurn(
        connectionId: 'commit-false-running',
        sessionId: 'session-commit-false-running',
        clientTurnId: 'turn-commit-false-running',
        createdAtMs: 1,
        updatedAtMs: 1,
        text: 'no marcar running sin commit',
        attachments: const [],
        model: 'hermes-agent',
        profile: '',
      ),
      store: _NoopOutbox(),
    );

    await chat.send(
      fullText: 'no marcar running sin commit',
      model: 'hermes-agent',
      history: const [],
      delivery: delivery,
    );
    final beforeRecovery = delivery.markRunningCalls;
    gateway.drop();
    await _waitUntil(() => gateway.statusCalls > 0);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(delivery.markRunningCalls, beforeRecovery);
    expect(chat.state, isNot(ChatPipelineState.executing));
  });

  test(
    'una pérdida de cobertura prolongada espera la red y conserva el turno',
    () async {
      final gateway = _RecoverableDesktopGateway()
        // Supera los cuatro intentos 0s/1s/2s/4s del comportamiento anterior.
        ..recoveryConnectFailuresRemaining = 4;
      final chat = _recoverableChat(
        'coverage',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'no duplicar durante la pérdida de cobertura',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage', _NoopOutbox()),
      );
      expect(gateway.submitCalls, 1);

      gateway.drop();
      await _waitUntil(
        () =>
            gateway.statusCalls == 1 || chat.state == ChatPipelineState.failed,
        timeout: const Duration(seconds: 10),
      );

      expect(chat.state, ChatPipelineState.executing);
      expect(gateway.statusCalls, 1);
      expect(gateway.submitCalls, 1);
    },
  );

  test(
    'un backoff vacío conserva un intento inmediato y luego cede al timer',
    () async {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectFailuresRemaining = 100;
      final chat = _recoverableChat(
        'coverage-empty-backoff',
        gateway,
        desktopRecoveryBackoff: const [],
        desktopRecoveryRandom: () => 1.0,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'esperar sin monopolizar el event loop',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage-empty-backoff', _NoopOutbox()),
      );
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.connectCalls, 2);
      expect(chat.state, ChatPipelineState.connecting);
    },
  );

  test(
    'backoff no positivo permite como máximo un intento inmediato',
    () async {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectFailuresRemaining = 100;
      final chat = _recoverableChat(
        'coverage-nonpositive-backoff',
        gateway,
        desktopRecoveryBackoff: const [
          Duration(seconds: -2),
          Duration.zero,
          Duration(seconds: -1),
        ],
        // Pin the jitter: the normalized fallback delay must land in full,
        // otherwise a small random sample lets a third attempt slip into the
        // observation window and the assertion flakes.
        desktopRecoveryRandom: () => 1.0,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'normalizar retrasos inválidos',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage-nonpositive-backoff', _NoopOutbox()),
      );
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.connectCalls, 2);
      expect(chat.state, ChatPipelineState.connecting);
    },
  );

  test(
    'first reconnect is immediate and cancellation fences its stale jitter timer',
    () async {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectFailuresRemaining = 100;
      final chat = _recoverableChat(
        'coverage-cancel',
        gateway,
        desktopRecoveryBackoff: const [Duration(milliseconds: 50)],
        desktopRecoveryRandom: () => 1,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'cancelar mientras no hay cobertura',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage-cancel', _NoopOutbox()),
      );
      gateway.drop();
      await _waitUntil(() => chat.state == ChatPipelineState.connecting);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(gateway.connectCalls, 2);

      await chat.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(chat.state, ChatPipelineState.cancelled);
      expect(gateway.connectCalls, 2);
    },
  );

  test('reconnect full jitter is injectable and capped at fifteen seconds', () {
    final samples = <double>[0.5, 1.0].iterator;
    final chat = _recoverableChat(
      'coverage-jitter-cap',
      _RecoverableDesktopGateway(),
      desktopRecoveryBackoff: const [
        Duration(milliseconds: 100),
        Duration(minutes: 5),
      ],
      desktopRecoveryRandom: () {
        samples.moveNext();
        return samples.current;
      },
    );
    addTearDown(chat.dispose);

    expect(chat.desktopRecoveryDelayForTesting(0), Duration.zero);
    expect(
      chat.desktopRecoveryDelayForTesting(1),
      const Duration(milliseconds: 50),
    );
    expect(chat.desktopRecoveryDelayForTesting(2), const Duration(seconds: 15));
  });

  test(
    'foreground resume wakes active turn recovery and adopts durable terminal',
    () async {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectFailuresRemaining = 1;
      final chat = _recoverableChat(
        'coverage-foreground-wake',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(hours: 1)],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'coverage-foreground-user',
            'role': 'user',
            'content': 'run sleep 70, answer LISTO-NET',
          },
          {
            'message_id': 'coverage-foreground-final',
            'role': 'assistant',
            'content': 'LISTO-NET',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'run sleep 70, answer LISTO-NET',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage-foreground-wake', _NoopOutbox()),
      );
      gateway.drop();
      await _waitUntil(() => gateway.connectCalls == 2);
      gateway.recoveredState = DesktopTurnState.terminal;

      await chat.reconcileAfterResume();
      await _waitUntil(() => chat.state == ChatPipelineState.completed);

      expect(gateway.connectCalls, 3);
      expect(gateway.submitCalls, 1);
      expect(
        chat.messages.where((message) => message['content'] == 'LISTO-NET'),
        hasLength(1),
      );
      expect(chat.transportStatus.state, ChatTransportState.connected);
    },
  );

  for (final chatReconnectsFirst in const [true, false]) {
    test('three clients converge one durable turn when '
        '${chatReconnectsFirst ? 'chat' : 'home'} reconnects first', () async {
      final fixture = _MultiClientOutageFixture();
      await fixture.start();
      addTearDown(fixture.close);
      final connection = SavedConnection(
        id: 'multi-client-${chatReconnectsFirst ? 'chat' : 'home'}',
        label: 'Multi-client recovery',
        host: '127.0.0.1',
        port: 8642,
        apiKey: 'fixture-key',
        kind: InstanceKind.vps,
        dashboardUrl: 'http://127.0.0.1:${fixture.server.port}',
      );
      final dashboards = List.generate(
        3,
        (_) => fixture.dashboardClient(),
        growable: false,
      );
      for (final dashboard in dashboards) {
        addTearDown(dashboard.close);
      }
      TuiGatewayClient client(int index) => TuiGatewayClient(
        connection,
        dashboard: dashboards[index],
        heartbeatInterval: const Duration(hours: 1),
        heartbeatDeadline: const Duration(hours: 2),
      );
      final chatGateway = client(0);
      final homeGateway = client(1);
      final listGateway = client(2);
      addTearDown(homeGateway.close);
      addTearDown(listGateway.close);

      await Future.wait([
        chatGateway.connect(),
        homeGateway.connect(),
        listGateway.connect(),
      ]);
      expect(fixture.loginRequests, 1);
      expect(fixture.acceptedTickets, hasLength(3));

      final id = connection.id;
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: connection,
        sessionId: 'mob-$id',
        sessionTitle: id,
        notifications: null,
        onTerminal: () {},
        api: testApiClient(
          baseUrl: 'http://127.0.0.1:1',
          httpClient: MockClient((_) async => http.Response('not found', 404)),
        ),
        desktopGateway: chatGateway,
        turnIdempotencyCapability: () async => true,
        desktopRecoveryBackoff: const [Duration(hours: 1)],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'multi-client-user',
            'role': 'user',
            'content': 'finish while every client is offline',
          },
          {
            'message_id': 'multi-client-final',
            'role': 'assistant',
            'content': 'durable final after outage',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'finish while every client is offline',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery(id, _NoopOutbox()),
      );
      expect(fixture.promptSubmissions, 1);
      expect(chat.storedSessionId, _MultiClientOutageFixture.storedSessionId);

      fixture.networkAvailable = false;
      fixture.turnCompleted = true;
      await fixture.dropSockets();
      await _waitUntil(() => fixture.ticketRequests >= 4);
      expect(chat.storedSessionId, _MultiClientOutageFixture.storedSessionId);
      await _waitUntil(
        () => !homeGateway.isConnected && !listGateway.isConnected,
      );

      fixture.networkAvailable = true;
      fixture.restoredTicketFailuresRemaining = 1;
      if (chatReconnectsFirst) {
        chat.requestImmediateTransportRecovery();
        await _waitUntil(() => fixture.restoredTicketFailuresRemaining == 0);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        chat.requestImmediateTransportRecovery();
        await fixture.firstResume.future.timeout(const Duration(seconds: 2));
      } else {
        await expectLater(homeGateway.connect(), throwsA(isA<Exception>()));
        await homeGateway.connect();
        await listGateway.connect();
        chat.requestImmediateTransportRecovery();
        await fixture.firstResume.future.timeout(const Duration(seconds: 2));
      }

      expect(
        fixture.resumeSessionIds.single,
        _MultiClientOutageFixture.storedSessionId,
      );
      await _waitUntil(() => chat.state == ChatPipelineState.completed);
      if (chatReconnectsFirst) {
        await homeGateway.connect();
        await listGateway.connect();
      }

      expect(fixture.resumeSessionIds, [
        _MultiClientOutageFixture.storedSessionId,
      ]);
      expect(fixture.promptSubmissions, 1);
      expect(
        chat.messages.where(
          (message) =>
              message['content'] == 'finish while every client is offline',
        ),
        hasLength(1),
      );
      expect(
        chat.messages.where(
          (message) => message['content'] == 'durable final after outage',
        ),
        hasLength(1),
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.transportStatus.state, ChatTransportState.connected);

      final ticketCount = fixture.ticketRequests;
      final turnStatusCount = fixture.rpcMethods
          .where((method) => method == 'turn.status')
          .length;
      await chat.reconcileAfterResume();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(fixture.ticketRequests, ticketCount);
      expect(
        fixture.rpcMethods.where((method) => method == 'turn.status'),
        hasLength(turnStatusCount),
      );
      expect(fixture.resumeSessionIds, [
        _MultiClientOutageFixture.storedSessionId,
      ]);
      expect(fixture.promptSubmissions, 1);
    });
  }

  test(
    'ticket and socket outage beyond capped retries adopts one durable final',
    () async {
      final fixture = _TicketSocketOutageFixture();
      await fixture.start();
      addTearDown(fixture.close);
      final dashboard = DashboardClient(
        host: '127.0.0.1',
        port: fixture.server.port,
        manualToken: 'fixture-session',
        httpClientOverride: MockClient(fixture.dashboardRequest),
      );
      final transport = TuiGatewayClient(
        SavedConnection(
          id: 'network-outage-transport',
          label: 'Network outage transport',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'fixture-key',
          dashboardUrl: 'http://127.0.0.1:${fixture.server.port}',
        ),
        dashboard: dashboard,
        heartbeatInterval: const Duration(hours: 1),
        heartbeatDeadline: const Duration(hours: 2),
      );
      final gateway = _RealTransportRecoverableGateway(transport);
      const id = 'network-outage-durable';
      final chat = _recoverableChat(
        id,
        gateway,
        desktopRecoveryBackoff: const [Duration(milliseconds: 15)],
        desktopRecoveryRandom: () => 1.0,
        storedMessageLoader: (_, _) async => const [
          {
            'message_id': 'network-outage-user',
            'role': 'user',
            'content': 'run sleep 70 in the terminal, answer LISTO-NET',
            'client_turn_id': 'turn-network-outage-durable',
          },
          {
            'message_id': 'network-outage-final',
            'role': 'assistant',
            'content': 'LISTO-NET',
          },
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'run sleep 70 in the terminal, answer LISTO-NET',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery(id, _NoopOutbox()),
      );
      expect(gateway.submitCalls, 1);
      expect(fixture.ticketRequests, 1);
      expect(fixture.upgradeRequests, 1);

      fixture.ticketFailuresRemaining = 3;
      fixture.upgradeFailuresRemaining = 2;
      gateway.recoveredState = DesktopTurnState.terminal;
      await fixture.dropSockets();
      await _waitUntil(() => chat.state == ChatPipelineState.completed);

      expect(gateway.connectCalls, 7);
      expect(fixture.ticketRequests, 7);
      expect(fixture.upgradeRequests, 4);
      expect(fixture.upgradeTickets, fixture.issuedTickets);
      expect(fixture.issuedTickets.toSet(), hasLength(4));
      expect(gateway.resumedStoredIds, everyElement('session-$id'));
      expect(gateway.submitCalls, 1);
      expect(
        chat.messages.where(
          (message) =>
              message['content'] ==
              'run sleep 70 in the terminal, answer LISTO-NET',
        ),
        hasLength(1),
      );
      expect(
        chat.messages.where((message) => message['content'] == 'LISTO-NET'),
        hasLength(1),
      );
      expect(chat.state, ChatPipelineState.completed);
      expect(chat.transportStatus.state, ChatTransportState.connected);
    },
  );

  test('active turn ticket 401 and 403 preserve turn with sign-in required', () async {
    for (final status in const [401, 403]) {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectError = DashboardWebSocketAuthException(
          DashboardWebSocketAuthFailureCode.unavailable,
          statusCode: status,
        );
      final chat = _recoverableChat(
        'coverage-ticket-auth-$status',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'do not retry authentication failures',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('coverage-ticket-auth-$status', _NoopOutbox()),
      );
      gateway.drop();
      await _waitUntil(() => chat.state == ChatPipelineState.connecting);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.connectCalls, greaterThanOrEqualTo(2), reason: 'HTTP $status');
      expect(chat.dashboardAuthRequired, isTrue, reason: 'HTTP $status');
      expect(gateway.submitCalls, 1, reason: 'HTTP $status');
    }
  });

  test('HTTP 404 al conectar deja recovery incierto', () async {
    final gateway = _RecoverableDesktopGateway()
      ..recoveryConnectError = const DashboardHttpException(404);
    final chat = _recoverableChat(
      'coverage-http-404',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'no reintentar una sesión ausente',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('coverage-http-404', _NoopOutbox()),
    );
    gateway.drop();
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(chat.state, ChatPipelineState.connecting);
    expect(gateway.connectCalls, greaterThanOrEqualTo(2));
  });

  test('RPC malformado sin código deja recovery incierto', () async {
    final gateway = _RecoverableDesktopGateway()
      ..recoveryConnectError = const TuiGatewayRpcError(
        'session.resume',
        'malformed response',
      );
    final chat = _recoverableChat(
      'coverage-rpc-null',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'no reintentar una respuesta inválida',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('coverage-rpc-null', _NoopOutbox()),
    );
    gateway.drop();
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(chat.state, ChatPipelineState.connecting);
    expect(gateway.connectCalls, greaterThanOrEqualTo(2));
  });

  test('fallos estructurales HTTP y RPC no confirman turno fallido', () async {
    final cases = <Object>[
      const DashboardHttpException(400),
      const DashboardHttpException(422),
      const TuiGatewayRpcError('session.resume', 'parse', code: -32700),
      const TuiGatewayRpcError(
        'session.resume',
        'invalid request',
        code: -32600,
      ),
      const TuiGatewayRpcError(
        'session.resume',
        'invalid params',
        code: -32602,
      ),
      const TuiGatewayRpcError('session.resume', 'auth', code: 4030),
      const TuiGatewayRpcError(
        'session.resume',
        'unknown remote failure',
        code: 712345,
      ),
    ];
    for (var index = 0; index < cases.length; index++) {
      await _expectRecoveryErrorClassification(
        'terminal-classification-$index',
        cases[index],
      );
    }
  });

  test(
    'timeout rate-limit transporte y 5xx siguen siendo transitorios',
    () async {
      final cases = <Object>[
        const DashboardHttpException(408),
        const DashboardHttpException(429),
        const DashboardHttpException(503),
        const TuiGatewayRpcError('session.resume', 'server busy', code: 5001),
        StateError('transport offline'),
      ];
      for (var index = 0; index < cases.length; index++) {
        await _expectRecoveryErrorClassification(
          'transient-classification-$index',
          cases[index],
        );
      }
    },
  );

  test('un rechazo de autenticación conserva el turno pendiente', () async {
    final gateway = _RecoverableDesktopGateway()
      ..recoveryConnectError = const DashboardAuthException(
        DashboardAuthFailureCode.invalidCredentials,
        statusCode: 401,
      );
    final chat = _recoverableChat(
      'coverage-auth',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'no reintentar credenciales inválidas',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('coverage-auth', _NoopOutbox()),
    );
    gateway.drop();
    await _waitUntil(() => chat.state == ChatPipelineState.connecting);
      await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(gateway.connectCalls, greaterThanOrEqualTo(2));
    expect(gateway.submitCalls, 1);
  });

  test('auth rateLimited 429 sigue en backoff sin reenviar ni crear', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..recoveryConnectError = const DashboardAuthException(
        DashboardAuthFailureCode.rateLimited,
        statusCode: 429,
      );
    final chat = _recoverableChat(
      'coverage-auth-rate-limited',
      gateway,
      desktopRecoveryBackoff: const [
        Duration.zero,
        Duration(milliseconds: 10),
        Duration(hours: 1),
      ],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'no reenviar durante rate limit',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('coverage-auth-rate-limited', _NoopOutbox()),
    );
    gateway.drop();
    await _waitUntil(() => gateway.connectCalls >= 3);

    expect(chat.state, ChatPipelineState.connecting);
    expect(gateway.submitCalls, 1);
    expect(gateway.createForFirstSubmitCalls, 0);
  });

  test('auth loginFailed 503 sigue en backoff sin reenviar ni crear', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..recoveryConnectError = const DashboardAuthException(
        DashboardAuthFailureCode.loginFailed,
        statusCode: 503,
      );
    final chat = _recoverableChat(
      'coverage-auth-login-failed',
      gateway,
      desktopRecoveryBackoff: const [
        Duration.zero,
        Duration(milliseconds: 10),
        Duration(hours: 1),
      ],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'no reenviar durante fallo transitorio de login',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('coverage-auth-login-failed', _NoopOutbox()),
    );
    gateway.drop();
    await _waitUntil(() => gateway.connectCalls >= 3);

    expect(chat.state, ChatPipelineState.connecting);
    expect(gateway.submitCalls, 1);
    expect(gateway.createForFirstSubmitCalls, 0);
  });

  test(
    'recovery 4007 moderno no cae en resume legacy ni crea una sesión',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat('recovery-missing-modern', gateway,
        desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'una sola vez',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('recovery-missing-modern', _NoopOutbox()),
      );
      expect(gateway.resumeCalls, 0);
      expect(gateway.resumeExistingCalls, 1);
      expect(gateway.createForFirstSubmitCalls, 0);

      gateway.resumeExistingError = const TuiGatewayRpcError(
        'session.resume',
        'session not found',
        code: 4007,
      );
      gateway.drop();
      // dp-A: a stored session Hermes no longer has ends the turn without
      // an error; no transcript read, no notice.
      await _waitUntil(() => !chat.isStreaming);
      expect(chat.state, isNot(ChatPipelineState.failed));
      expect(
        chat.messages.where((row) => row['role'] == 'assistant_error'),
        isEmpty,
      );

      expect(gateway.resumeExistingCalls, 4);
      expect(gateway.resumeExistingStoredIds, [
        'session-recovery-missing-modern',
        'session-recovery-missing-modern',
        'session-recovery-missing-modern',
        'session-recovery-missing-modern',
      ]);
      expect(gateway.resumeCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.statusCalls, 0);
    },
  );

  test('un resume recovery obsoleto no adopta la identidad runtime', () async {
    final staleResume = Completer<DesktopSessionSnapshot>();
    final stopResume = Completer<DesktopSessionSnapshot>();
    final gateway = _LifecycleRecoverableGateway()
      ..initialSnapshot = const DesktopSessionBinding(
        runtimeSessionId: 'runtime-inicial',
        storedSessionId: 'session-stale-recovery-runtime',
        created: false,
      )
      ..recoveryExistingGate = staleResume;
    final chat = _recoverableChat('stale-recovery-runtime', gateway);
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'turno original',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('stale-recovery-runtime', _NoopOutbox()),
    );
    gateway.drop();
    await _waitUntil(() => gateway.resumeExistingCalls == 1);

    gateway.recoveryExistingGate = stopResume;
    final stop = chat.cancel();
    await _waitUntil(() => gateway.resumeExistingCalls == 2);
    staleResume.complete(
      const DesktopSessionBinding(
        runtimeSessionId: 'runtime-obsoleto',
        storedSessionId: 'session-stale-recovery-runtime',
        created: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(chat.state, ChatPipelineState.cancelled);
    expect(
      gateway.committedRecoveryRuntimeIds,
      isNot(contains('runtime-obsoleto')),
    );

    stopResume.complete(
      const DesktopSessionBinding(
        runtimeSessionId: 'runtime-stop',
        storedSessionId: 'session-stale-recovery-runtime',
        created: false,
      ),
    );
    await stop;

    expect(gateway.committedRecoveryRuntimeIds, ['runtime-stop']);
  });

  test(
    'reconciliar outbox 4007 moderno conserva ambiguo y nunca crea',
    () async {
      final gateway = _LifecycleRecoverableGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'session not found',
          code: 4007,
        );
      final chat = _recoverableChat('outbox-missing-modern', gateway);
      addTearDown(chat.dispose);
      final store = _NoopOutbox();
      final ambiguous = _delivery('outbox-missing-modern', store).current
          .copyWith(
            updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            state: PreparedTurnState.ambiguous,
          );

      final resolved = await chat.reconcileAmbiguousTurn(ambiguous, store);

      expect(resolved.state, PreparedTurnState.ambiguous);
      expect(gateway.resumeExistingCalls, 1);
      expect(gateway.resumeExistingStoredIds, [
        'session-outbox-missing-modern',
      ]);
      expect(gateway.resumeCalls, 0);
      expect(gateway.createForFirstSubmitCalls, 0);
      expect(gateway.statusCalls, 0);
    },
  );

  for (final boundary in const ['connect', 'resume', 'status']) {
    test(
      'cancelar durante $boundary impide que la recuperación resucite el turno',
      () async {
        final gateway = _RecoverableDesktopGateway();
        final gate = Completer<void>();
        switch (boundary) {
          case 'connect':
            gateway.recoveryConnectGate = gate;
          case 'resume':
            gateway.recoveryResumeGate = gate;
          case 'status':
            gateway.recoveryStatusGate = gate;
        }
        final chat = _recoverableChat('cancel-$boundary', gateway);
        addTearDown(chat.dispose);

        await chat.send(
          fullText: 'una sola vez',
          model: 'hermes-agent',
          history: const [],
          delivery: _delivery('cancel-$boundary', _NoopOutbox()),
        );
        gateway.drop();
        switch (boundary) {
          case 'connect':
            await _waitUntil(() => gateway.connectCalls == 2);
          case 'resume':
            await gateway.recoveryResumeStarted.future;
          case 'status':
            await _waitUntil(() => gateway.statusCalls == 1);
        }

        final stop = chat.cancel();
        gate.complete();
        await stop;
        expect(chat.state, ChatPipelineState.cancelled);
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(chat.state, ChatPipelineState.cancelled);
      },
    );
  }

  test(
    'una operación recovery legacy colgada vence y cancel no reanuda',
    () async {
      final gateway = _RecoverableDesktopGateway()
        ..recoveryConnectGate = Completer<void>();
      final chat = _recoverableChat(
        'hung-recovery-operation',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 25),
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'no retener el chat por una operación colgada',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('hung-recovery-operation', _NoopOutbox()),
      );
      gateway.drop();
      await _waitUntil(() => gateway.connectCalls >= 3);

      chat.cancel();
      final callsAfterCancel = gateway.connectCalls;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(chat.state, ChatPipelineState.cancelled);
      expect(gateway.connectCalls, callsAfterCancel);
      expect(gateway.submitCalls, 1);
    },
  );

  test(
    'cancelar durante markRunning impide una transición tardía a executing',
    () async {
      final statusGate = Completer<void>();
      final gateway = _RecoverableDesktopGateway()
        ..recoveryStatusGate = statusGate;
      final outbox = _GatedOutbox();
      final chat = _recoverableChat('cancel-mark-running', gateway);
      addTearDown(chat.dispose);

      final send = chat.send(
        fullText: 'una sola vez',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('cancel-mark-running', outbox),
      );
      await outbox.acceptedStarted.future;
      gateway.drop();
      await _waitUntil(() => gateway.statusCalls == 1);
      statusGate.complete();
      await Future<void>.delayed(Duration.zero);
      outbox.acceptedGate.complete();
      await outbox.runningStarted.future;

      final stop = chat.cancel();
      outbox.runningGate.complete();
      await stop;
      expect(chat.state, ChatPipelineState.cancelled);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(chat.state, ChatPipelineState.cancelled);

      await send;
    },
  );

  test(
    'rotar socket durante markRunning impide adoptar el runtime stale',
    () async {
      final statusGate = Completer<void>();
      final gateway = _RecoverableDesktopGateway()
        ..recoveryStatusGate = statusGate;
      final outbox = _GatedOutbox();
      final chat = _recoverableChat(
        'stale-channel-mark-running',
        gateway,
        // This test isolates the in-flight proof fence. A deterministic maximum
        // jitter keeps a later retry from becoming a second independent actor.
        desktopRecoveryRandom: () => 1.0,
      );
      addTearDown(chat.dispose);

      final send = chat.send(
        fullText: 'una sola vez',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('stale-channel-mark-running', outbox),
      );
      await outbox.acceptedStarted.future;
      gateway.drop();
      await _waitUntil(() => gateway.statusCalls == 1);
      statusGate.complete();
      await Future<void>.delayed(Duration.zero);
      outbox.acceptedGate.complete();
      await outbox.runningStarted.future;

      gateway.invalidateRecoveryAuthority();
      outbox.runningGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(chat.desktopRuntimeSessionId, isNull);
      expect(chat.state, isNot(ChatPipelineState.executing));
      expect(gateway.submitCalls, 1);
      await chat.cancel();
      await send;
    },
  );

  test(
    'markRunning colgado vence y cancel dispose libera recovery sin mutar',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final outbox = _GatedOutbox();
      final chat = _recoverableChat(
        'hung-mark-running',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 25),
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
          Duration(hours: 1),
        ],
      );

      final send = chat.send(
        fullText: 'persistir running una sola vez',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('hung-mark-running', outbox),
      );
      await outbox.acceptedStarted.future;
      gateway.drop();
      await _waitUntil(() => gateway.statusCalls == 1);
      outbox.acceptedGate.complete();
      await outbox.runningStarted.future;

      await _waitUntil(() => gateway.connectCalls >= 3);
      final stop = chat.cancel();
      chat.dispose();
      final commitsAtDispose = List<String>.of(
        gateway.committedRecoveryRuntimeIds,
      );
      expect(commitsAtDispose, isNot(contains('runtime-recovery-1')));
      expect(commitsAtDispose, isNot(contains('runtime-recovery-2')));
      outbox.runningGate.complete();
      await send;
      await stop;
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(gateway.committedRecoveryRuntimeIds, commitsAtDispose);
      expect(chat.desktopRuntimeSessionId, isNull);
      expect(gateway.submitCalls, 1);
      expect(gateway.createForFirstSubmitCalls, 0);
    },
  );

  test('una recuperación vieja no completa el turno nuevo', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..recoveryStatusGate = Completer<void>()
      ..recoveredState = DesktopTurnState.terminal;
    final chat = _recoverableChat('recovery-new-turn', gateway);
    addTearDown(chat.dispose);

    expect(
      await chat.send(
        fullText: 'turno viejo',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('recovery-new-turn', _NoopOutbox()),
      ),
      isTrue,
    );
    gateway.drop();
    await _waitUntil(() => gateway.statusCalls == 1);

    await chat.cancel();
    expect(
      await chat.send(
        fullText: 'turno nuevo',
        model: 'hermes-agent',
        history: const [],
      ),
      isTrue,
    );
    expect(gateway.submitCalls, 2);
    expect(chat.state, ChatPipelineState.waiting);

    gateway.recoveryStatusGate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    gateway.emit(
      'tool.start',
      sessionId: gateway.submittedRuntimeIds.last,
      payload: const {'name': 'new-turn-tool'},
    );
    await _waitUntil(() => chat.state == ChatPipelineState.executing);

    expect(chat.trace.last.id, 'new-turn-tool');
  });

  test('un denial local de preflight durante la recuperación reintenta y no '
      'declara el turno perdido', () async {
    // Reproduce la tarjeta falsa "No se pudo recuperar el turno": el
    // servidor sí ejecuta el turno, pero el primer intento de recuperación
    // tropieza con el preflight local (code null) durante el flap del
    // socket y la clasificación terminal cortaba el backoff al instante.
    final gateway = _PreflightDenialRecoveryGateway()
      ..recoveredState = DesktopTurnState.terminal;
    final chat = _recoverableChat(
      'recovery-preflight-denial',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );
    addTearDown(chat.dispose);

    final send = chat.send(
      fullText: 'turno que el servidor sí completó',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('recovery-preflight-denial', _NoopOutbox()),
    );
    await _waitUntil(() => gateway.submitCalls == 1);
    gateway.drop();

    await _waitUntil(() => gateway.statusCalls >= 1);
    await send;
    // The retry runs on a real 10 ms backoff timer; wait for the turn to
    // settle instead of a fixed 40 ms slice that a loaded host overruns.
    final settled = await _settledPipelineState(chat);

    expect(gateway.recoveryResumeCalls, greaterThanOrEqualTo(2));
    expect(gateway.submitCalls, 1);
    expect(settled, ChatPipelineState.completed);
    expect(chat.state, ChatPipelineState.completed);
  });

  test('un capability denial permanente conserva recovery sin '
      'duplicar submit', () {
    fakeAsync((clock) {
      final gateway = _PermanentCapabilityDenialRecoveryGateway();
      final outbox = _NoopOutbox();
      final chat = _recoverableChat(
        'recovery-permanent-capability-denial',
        gateway,
        desktopRecoveryBackoff: const [Duration.zero],
        desktopRecoveryRandom: () => 1.0,
      );
      bool? accepted;
      try {
        unawaited(
          chat.send(
            fullText: 'turno aceptado antes del denial permanente',
            model: 'hermes-agent',
            history: const [],
            delivery: _delivery(
              'recovery-permanent-capability-denial',
              outbox,
            ),
          ).then((value) => accepted = value),
        );
        clock.flushMicrotasks();
        expect(gateway.submitCalls, 1);
        gateway.drop();
        clock.flushMicrotasks();

        // A zero-only configuration normalizes to a one-second retry cap.
        // Fix both jitter and time: a real 40 ms sleep can cross a random
        // retry boundary even when the host is otherwise healthy.
        clock.elapse(const Duration(milliseconds: 40));
        clock.flushMicrotasks();
        expect(accepted, isTrue);
        expect(chat.state, ChatPipelineState.connecting);
        expect(gateway.recoveryResumeCalls, 1);
        expect(gateway.submitCalls, 1);

        clock.elapse(const Duration(milliseconds: 959));
        clock.flushMicrotasks();
        expect(gateway.recoveryResumeCalls, 1);
        clock.elapse(const Duration(milliseconds: 1));
        clock.flushMicrotasks();
        expect(gateway.recoveryResumeCalls, 2);
        expect(gateway.submitCalls, 1);
        expect(outbox.deleteCalls, 0);
        expect(chat.state, ChatPipelineState.connecting);
        expect(chat.isStreaming, isTrue);
        expect(
          chat.messages.where((row) => row['role'] == 'assistant_error'),
          isEmpty,
        );
      } finally {
        chat.dispose();
        clock.flushMicrotasks();
      }
      clock.elapse(const Duration(seconds: 2));
      clock.flushMicrotasks();
      expect(gateway.recoveryResumeCalls, 2);
      expect(gateway.submitCalls, 1);
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });

  test('un timeout tipado de capability durante recovery reintenta sin '
      'duplicar submit', () async {
    final gateway = _TypedTransientRecoveryGateway()
      ..recoveredState = DesktopTurnState.terminal;
    final chat = _recoverableChat(
      'recovery-typed-capability-timeout',
      gateway,
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );
    addTearDown(chat.dispose);

    final send = chat.send(
      fullText: 'turno aceptado antes del timeout tipado',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('recovery-typed-capability-timeout', _NoopOutbox()),
    );
    await _waitUntil(() => gateway.submitCalls == 1);
    gateway.drop();

    await send;
    await _waitUntil(() => chat.state == ChatPipelineState.completed);

    expect(gateway.recoveryResumeCalls, greaterThanOrEqualTo(2));
    expect(gateway.submitCalls, 1);
  });

  test(
    'legacy GET A awaiting tombstone cannot close after refresh B',
    () async {
      SharedPreferences.setMockInitialValues({});
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final tombstonePersistStarted = Completer<void>();
      final tombstonePersistGate = Completer<void>();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('legacy-get-tombstone-refresh'),
        sessionId: 'session-legacy-get-tombstone-refresh',
        sessionTitle: 'legacy-get-tombstone-refresh',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(milliseconds: 80),
        onCancelledTurn: (tombstone) {
          if (tombstone.cancelledMessageId != null) {
            if (!tombstonePersistStarted.isCompleted) {
              tombstonePersistStarted.complete();
            }
            return tombstonePersistGate.future;
          }
          return Future<void>.value();
        },
      );
      addTearDown(chat.dispose);

      final initialLoad = chat.loadMessages(expectedMessageCount: 2);
      await _waitUntil(() => api.requests.length == 1);
      api.requests[0].complete(const [
        {'message_id': 'prior-user', 'role': 'user', 'content': 'anterior'},
        {
          'message_id': 'prior-answer',
          'role': 'assistant',
          'content': 'respuesta anterior',
        },
      ]);
      await initialLoad.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('initial load stalled'),
      );

      await chat.send(
        fullText: 'turno detenido',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );

      final cancel = chat.cancel();
      await _waitUntil(() => gateway.interruptCalls == 1);
      gateway.emit(
        'message.complete',
        payload: const {'text': 'Operation interrupted.'},
      );
      await cancel.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('cancel stalled'),
      );

      final ambiguousSend = chat.send(
        fullText: 'turno ambiguo',
        model: 'hermes-agent',
        history: chat.buildHistory(),
      );
      await _waitUntil(() => api.requests.length == 2);
      api.requests[1].complete(const [
        {'message_id': 'prior-user', 'role': 'user', 'content': 'anterior'},
        {
          'message_id': 'prior-answer',
          'role': 'assistant',
          'content': 'respuesta anterior',
        },
        {
          'message_id': 'cancelled-user',
          'role': 'user',
          'content': 'turno detenido',
        },
      ]);
      await tombstonePersistStarted.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('tombstone metadata did not start'),
      );
      expect(
        await ambiguousSend.timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw StateError('ambiguous send stalled'),
        ),
        isTrue,
      );
      chat.enqueue('queued Desktop must remain fenced');
      gateway.emit(
        'message.delta',
        payload: const {'text': 'parcial preservado'},
      );
      await _waitUntil(() => chat.assistantContent == 'parcial preservado');
      final events = <ActiveChatEvent>[];
      final subscription = chat.changes.listen(events.add);
      addTearDown(subscription.cancel);

      gateway.drop();

      await _waitUntil(
        () =>
            api.requests.length == 3 || chat.awaitingDurableTurnRecovery,
      );
      // R3 starts legacy GET A here. The retired route performs no such read.
      if (api.requests.length == 3) {
        api.requests[2].complete(const [
          {'message_id': 'prior-user', 'role': 'user', 'content': 'anterior'},
          {
            'message_id': 'prior-answer',
            'role': 'assistant',
            'content': 'respuesta anterior',
          },
          {
            'message_id': 'cancelled-user',
            'role': 'user',
            'content': 'turno detenido',
          },
          {
            'message_id': 'ambiguous-user',
            'role': 'user',
            'content': 'turno ambiguo',
          },
          {
            'message_id': 'stale-final-a',
            'role': 'assistant',
            'content': 'final obsoleto de A',
          },
        ]);
        await Future<void>.value();
      }

      final refreshB = chat.loadMessages(expectedMessageCount: 4);

      await _waitUntil(
        () =>
            api.requests.length == 4 ||
            (api.requests.length == 3 &&
                chat.awaitingDurableTurnRecovery),
      );
      final refreshRequest = api.requests.last;
      if (!refreshRequest.isCompleted) {
        refreshRequest.complete(const [
          {'message_id': 'prior-user', 'role': 'user', 'content': 'anterior'},
          {
            'message_id': 'prior-answer',
            'role': 'assistant',
            'content': 'respuesta anterior',
          },
          {
            'message_id': 'cancelled-user',
            'role': 'user',
            'content': 'turno detenido',
          },
          {
            'message_id': 'ambiguous-user',
            'role': 'user',
            'content': 'turno ambiguo',
          },
        ]);
      }
      tombstonePersistGate.complete();
      await refreshB.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('refresh B stalled'),
      );
      await _waitUntil(
        () =>
            chat.awaitingDurableTurnRecovery ||
            events.contains(ActiveChatEvent.done),
      );

      expect(chat.state, ChatPipelineState.connecting);
      expect(chat.awaitingDurableTurnRecovery, isTrue);
      expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);
      expect(gateway.submitCalls, 2);
      expect(chat.lastPrompt, 'turno ambiguo');
      expect(
        chat.messages.any(
          (message) => message['content'] == 'final obsoleto de A',
        ),
        isFalse,
      );
      expect(
        chat.messages.any(
          (message) => message['content'] == 'parcial preservado',
        ),
        isTrue,
        reason: chat.internalMessagesForTesting.toString(),
      );
    },
  );

  test(
    'refresh nuevo vence a un GET terminal antiguo que termina después',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-refresh-epoch'),
        sessionId: 'session-terminal-refresh-epoch',
        sessionTitle: 'terminal-refresh-epoch',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 1),
      );
      addTearDown(chat.dispose);

      final initialLoad = chat.loadMessages(expectedMessageCount: 2);
      await _waitUntil(() => api.requests.length == 1);
      api.requests[0].complete(const [
        {
          'message_id': 'anchor-user',
          'role': 'user',
          'content': 'turno previo estable',
        },
        {
          'message_id': 'anchor-answer',
          'role': 'assistant',
          'content': 'respuesta previa estable',
        },
      ]);
      await initialLoad;

      await chat.send(
        fullText: 'turno original',
        model: 'hermes-agent',
        history: const [],
      );

      gateway.emit(
        'message.complete',
        payload: const {'text': 'respuesta visible del stream'},
      );
      await _waitUntil(() => api.requests.length == 2);

      final refresh = chat.loadMessages(expectedMessageCount: 4);
      await _waitUntil(() => api.requests.length == 3);
      api.requests[2].complete(const [
        {
          'message_id': 'anchor-user',
          'role': 'user',
          'content': 'turno previo estable',
        },
        {
          'message_id': 'anchor-answer',
          'role': 'assistant',
          'content': 'respuesta previa estable',
        },
        {
          'message_id': 'new-user',
          'role': 'user',
          'content': 'turno más nuevo',
        },
        {
          'message_id': 'new-answer',
          'role': 'assistant',
          'content': 'respuesta más nueva',
        },
      ]);
      await refresh;

      api.requests[1].complete(const [
        {
          'message_id': 'anchor-user',
          'role': 'user',
          'content': 'turno previo estable',
        },
        {
          'message_id': 'anchor-answer',
          'role': 'assistant',
          'content': 'respuesta previa estable',
        },
        {'message_id': 'old-user', 'role': 'user', 'content': 'turno original'},
        {
          'message_id': 'old-answer',
          'role': 'assistant',
          'content': 'respuesta terminal obsoleta',
        },
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(chat.messages.first['message_id'], 'new-answer');
      expect(chat.messages[1]['message_id'], 'new-user');
      expect(
        chat.messages.any(
          (message) => message['content'] == 'respuesta terminal obsoleta',
        ),
        isFalse,
      );
    },
  );

  test('un GET terminal colgado respeta el presupuesto total', () async {
    final gateway = _DroppingDesktopGateway();
    final api = _ControlledApiClient();
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('terminal-budget'),
      sessionId: 'session-terminal-budget',
      sessionTitle: 'terminal-budget',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(milliseconds: 80),
    );
    addTearDown(chat.dispose);
    await chat.send(fullText: 'hola', model: 'hermes-agent', history: const []);

    final events = <ActiveChatEvent>[];
    final subscription = chat.changes.listen(events.add);
    addTearDown(subscription.cancel);
    gateway.emit('message.complete');
    await _waitUntil(() => api.requests.length == 1);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(events, isNot(contains(ActiveChatEvent.done)));
    expect(api.requests, hasLength(1));
    expect(chat.state, ChatPipelineState.completed);
    api.requests.single.complete(const []);
  });

  test(
    'terminal vacío adopta tarde user tool canónico y publica done una vez',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-late-tool-only'),
        sessionId: 'session-terminal-late-tool-only',
        sessionTitle: 'terminal-late-tool-only',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(milliseconds: 80),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'usa la herramienta tarde',
        model: 'hermes-agent',
        history: const [],
      );
      final events = <ActiveChatEvent>[];
      final subscription = chat.changes.listen(events.add);
      addTearDown(subscription.cancel);

      gateway.emit('message.start');
      gateway.emit('message.complete');
      await _waitUntil(() => api.requests.length == 1);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);

      await _waitUntil(
        () => api.requests.length == 2,
        timeout: const Duration(seconds: 2),
      );
      api.requests[1].complete(const [
        {
          'message_id': 'late-user',
          'role': 'user',
          'content': 'usa la herramienta tarde',
        },
        {
          'message_id': 'late-tool',
          'role': 'tool',
          'name': 'search',
          'content': 'resultado canónico',
        },
      ]);
      await _waitUntil(
        () =>
            events.where((event) => event == ActiveChatEvent.done).length == 1,
      );
      await Future<void>.delayed(const Duration(milliseconds: 900));

      expect(
        events.where((event) => event == ActiveChatEvent.done),
        hasLength(1),
      );
      final assistant = chat.internalMessagesForTesting.first;
      expect(assistant['role'], 'assistant');
      final activity = normalizeAssistantActivityTrace(
        assistant[assistantActivityTraceKey],
      );
      expect(activity, hasLength(1));
      expect(activity.single, containsPair('kind', 'tool'));
      expect(activity.single, containsPair('label', 'search'));
      expect(activity.single, containsPair('status', 'completed'));
      api.requests.first.complete(const []);
    },
  );

  test(
    'assistant call y tool sin linkage siguen incompletos y no drenan',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-open-call-unlinked-tool'),
        sessionId: 'session-terminal-open-call-unlinked-tool',
        sessionTitle: 'terminal-open-call-unlinked-tool',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(milliseconds: 80),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'usa tool sin enlace',
        model: 'hermes-agent',
        history: const [],
      );
      chat.enqueue('no drenar todavía');
      final events = <ActiveChatEvent>[];
      final subscription = chat.changes.listen(events.add);
      addTearDown(subscription.cancel);

      gateway.emit('message.complete');
      await _waitUntil(() => api.requests.length == 1);
      final read = api.requests.single;
      read.complete(const [
        {
          'message_id': 'open-user',
          'role': 'user',
          'content': 'usa tool sin enlace',
        },
        {
          'message_id': 'open-assistant',
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'A',
              'function': {'name': 'search', 'arguments': '{}'},
            },
          ],
        },
        {
          'message_id': 'open-tool',
          'role': 'tool',
          'name': 'search',
          'content': 'resultado intermedio',
        },
      ]);
      await read.future;
      await Future<void>.value();

      expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);
      expect(gateway.submitCalls, 1);
      expect(chat.assistantContent, '');
    },
  );

  test('terminal vacío tras delta parcial no autoriza done ni drain', () async {
    SharedPreferences.setMockInitialValues({});
    final gateway = _DroppingDesktopGateway();
    final api = _ControlledApiClient();
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('terminal-empty-after-partial-delta'),
      sessionId: 'session-terminal-empty-after-partial-delta',
      sessionTitle: 'terminal-empty-after-partial-delta',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(milliseconds: 80),
    );
    addTearDown(chat.dispose);
    await chat.send(
      fullText: 'usa tool con respuesta parcial',
      model: 'hermes-agent',
      history: const [],
    );
    chat.enqueue('segundo turno no autorizado');
    final events = <ActiveChatEvent>[];
    final subscription = chat.changes.listen(events.add);
    addTearDown(subscription.cancel);

    gateway.emit(
      'message.delta',
      payload: const {'text': 'respuesta parcial visible'},
    );
    await _waitUntil(
      () => chat.assistantContent == 'respuesta parcial visible',
    );
    gateway.emit('message.complete');
    await _waitUntil(() => api.requests.length == 1);
    final causalRead = api.requests.single;
    causalRead.complete(const [
      {
        'message_id': 'partial-user',
        'role': 'user',
        'content': 'usa tool con respuesta parcial',
      },
      {
        'message_id': 'partial-assistant-tool-call',
        'role': 'assistant',
        'content': 'respuesta parcial visible',
        'tool_calls': [
          {
            'id': 'A',
            'function': {'name': 'search', 'arguments': '{}'},
          },
        ],
      },
      {
        'message_id': 'partial-tool-result',
        'role': 'tool',
        'tool_call_id': 'A',
        'name': 'search',
        'content': 'resultado intermedio',
      },
    ]);
    await causalRead.future;
    await Future<void>.value();

    expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);
    expect(gateway.submitCalls, 1);
    expect(chat.assistantContent, 'respuesta parcial visible');
    expect(chat.isStreaming, isTrue);
  });

  test(
    'terminal duplicado publica y drena la cola exactamente una vez',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-duplicate-exactly-once'),
        sessionId: 'session-terminal-duplicate-exactly-once',
        sessionTitle: 'terminal-duplicate-exactly-once',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 1),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'primer turno',
        model: 'hermes-agent',
        history: const [],
      );
      chat.enqueue('segundo turno');
      final events = <ActiveChatEvent>[];
      final subscription = chat.changes.listen(events.add);
      addTearDown(subscription.cancel);

      gateway.emit('message.complete', payload: const {'text': 'final único'});
      gateway.emit(
        'message.complete',
        payload: const {'text': 'final duplicado'},
      );
      await _waitUntil(() => gateway.submitCalls == 2);
      await Future<void>.value();

      expect(
        events.where((event) => event == ActiveChatEvent.done),
        hasLength(1),
      );
      expect(gateway.submitCalls, 2);
      expect(chat.lastPrompt, 'segundo turno');
      for (final request in api.requests) {
        if (!request.isCompleted) request.complete(const []);
      }
    },
  );

  test('compacting mantiene REST viejo stale y no publica ni drena', () async {
    final gateway = _DroppingDesktopGateway();
    final api = _ControlledApiClient();
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('terminal-compacting-empty'),
      sessionId: 'session-terminal-compacting-empty',
      sessionTitle: 'terminal-compacting-empty',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(milliseconds: 80),
    );
    addTearDown(chat.dispose);
    await chat.send(
      fullText: 'compacta y responde',
      model: 'hermes-agent',
      history: const [],
    );
    chat.enqueue('turno en cola');
    final events = <ActiveChatEvent>[];
    final subscription = chat.changes.listen(events.add);
    addTearDown(subscription.cancel);

    gateway.emit('status.update', payload: const {'kind': 'compacting'});
    gateway.emit('message.start');
    gateway.emit('message.complete');

    expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);
    expect(gateway.submitCalls, 1);
    await _waitUntil(
      () => api.requests.isNotEmpty,
      timeout: const Duration(seconds: 2),
    );
    final staleRead = api.requests.single;
    staleRead.complete(const [
      {
        'message_id': 'compact-user',
        'role': 'user',
        'content': 'compacta y responde',
      },
      {
        'message_id': 'compact-answer',
        'role': 'assistant',
        'content': 'respuesta REST anterior al fence',
      },
    ]);
    await staleRead.future;
    await Future<void>.value();

    expect(events.where((event) => event == ActiveChatEvent.done), isEmpty);
    expect(chat.assistantContent, '');
    expect(gateway.submitCalls, 1);
  });

  test('dispose durante un GET terminal impide mutaciones tardías', () async {
    final gateway = _DroppingDesktopGateway();
    final api = _ControlledApiClient();
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('terminal-dispose-get'),
      sessionId: 'session-terminal-dispose-get',
      sessionTitle: 'terminal-dispose-get',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(seconds: 1),
    );
    await chat.send(fullText: 'hola', model: 'hermes-agent', history: const []);
    gateway.emit('message.complete');
    await _waitUntil(() => api.requests.length == 1);

    chat.dispose();
    api.requests.single.complete(const [
      {'role': 'user', 'content': 'hola'},
      {'role': 'assistant', 'content': 'respuesta tardía'},
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(api.closed, isTrue);
    expect(chat.assistantContent, isNot('respuesta tardía'));
    expect(api.requests, hasLength(1));
  });

  test('dispose durante el backoff terminal evita otro GET', () async {
    final gateway = _DroppingDesktopGateway();
    final api = _ControlledApiClient();
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('terminal-dispose-delay'),
      sessionId: 'session-terminal-dispose-delay',
      sessionTitle: 'terminal-dispose-delay',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(seconds: 1),
    );
    await chat.send(fullText: 'hola', model: 'hermes-agent', history: const []);
    gateway.emit('message.complete');
    await _waitUntil(() => api.requests.length == 1);
    api.requests.single.complete(const []);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    chat.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(api.requests, hasLength(1));
  });

  test(
    'un transcript terminal user+tool se adopta sin texto assistant',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-tool-only'),
        sessionId: 'session-terminal-tool-only',
        sessionTitle: 'terminal-tool-only',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 1),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'usa la herramienta',
        model: 'hermes-agent',
        history: const [],
      );
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit('message.complete');
      await _waitUntil(() => api.requests.length == 1);
      api.requests.single.complete(const [
        {
          'message_id': 'terminal-tool-user',
          'role': 'user',
          'content': 'usa la herramienta',
        },
        {
          'message_id': 'terminal-tool-result',
          'role': 'tool',
          'name': 'search',
          'content': 'resultado',
        },
      ]);
      await done.timeout(const Duration(seconds: 1));

      expect(api.requests, hasLength(1));
      final assistant = chat.internalMessagesForTesting.first;
      expect(assistant['role'], 'assistant');
      final activity = normalizeAssistantActivityTrace(
        assistant[assistantActivityTraceKey],
      );
      expect(activity, hasLength(1));
      expect(activity.single, containsPair('kind', 'tool'));
      expect(activity.single, containsPair('label', 'search'));
      expect(activity.single, containsPair('status', 'completed'));
      expect(chat.state, ChatPipelineState.completed);
    },
  );

  test(
    'un transcript terminal parcial no reemplaza la respuesta completa visible',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ControlledApiClient();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('terminal-stale-assistant'),
        sessionId: 'session-terminal-stale-assistant',
        sessionTitle: 'terminal-stale-assistant',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 1),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'explica el resultado',
        model: 'hermes-agent',
        history: const [],
      );
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit(
        'message.complete',
        payload: const {
          'text': 'Respuesta completa que ya estaba visible en el chat.',
        },
      );
      await _waitUntil(() => api.requests.length == 1);
      api.requests.single.complete(const [
        {'role': 'user', 'content': 'explica el resultado'},
        {'role': 'assistant', 'content': 'Respuesta completa'},
      ]);
      await done.timeout(const Duration(seconds: 1));

      expect(
        chat.assistantContent,
        'Respuesta completa que ya estaba visible en el chat.',
      );
    },
  );

  test(
    'terminal vacío espera al transcript canónico sin perder la respuesta',
    () async {
      final gateway = _DroppingDesktopGateway(
        canonicalStoredId: '20260716_delayed',
      );
      var transcriptReads = 0;
      final requestedPaths = <String>[];
      final api = testApiClient(
        baseUrl: 'http://127.0.0.1:8642',
        httpClient: MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/api/sessions/20260716_delayed/messages') {
            transcriptReads++;
            if (transcriptReads < 3) {
              return http.Response('{"data":[]}', 200);
            }
            return http.Response(
              '{"data":['
              '{"role":"user","content":"hola"},'
              '{"role":"assistant","content":"respuesta persistida"}'
              ']}',
              200,
            );
          }
          return http.Response('not found', 404);
        }),
      );
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: SavedConnection(
          id: 'conn-delayed',
          label: 'Delayed',
          host: '127.0.0.1',
          port: 8642,
          apiKey: 'test-key',
          kind: InstanceKind.vps,
        ),
        sessionId: 'mob-provisional',
        sessionTitle: 'Delayed',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'hola',
        model: 'hermes-agent',
        history: const [],
      );
      final done = chat.changes.firstWhere(
        (event) => event == ActiveChatEvent.done,
      );
      gateway.emit('message.complete');
      await done.timeout(const Duration(seconds: 3));

      expect(chat.serverSessionId, '20260716_delayed');
      expect(chat.assistantContent, 'respuesta persistida');
      expect(transcriptReads, 3);
      expect(
        requestedPaths,
        isNot(contains('/api/sessions/mob-provisional/messages')),
      );
    },
  );

  test('un 404 al recargar conserva los mensajes visibles', () async {
    final api = testApiClient(
      baseUrl: 'http://127.0.0.1:8642',
      httpClient: MockClient((_) async => http.Response('not found', 404)),
    );
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: SavedConnection(
        id: 'conn-refresh',
        label: 'Refresh',
        host: '127.0.0.1',
        port: 8642,
        apiKey: 'test-key',
        kind: InstanceKind.vps,
      ),
      sessionId: 'mob-refresh',
      sessionTitle: 'Refresh',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: _DroppingDesktopGateway(),
    );
    addTearDown(chat.dispose);
    chat.internalMessagesForTesting = [
      {'role': 'assistant', 'content': 'no me borres'},
      {'role': 'user', 'content': 'mensaje'},
    ];

    await expectLater(chat.loadMessages(), throwsException);

    expect(chat.assistantContent, 'no me borres');
    expect(chat.messages, hasLength(2));
  });

  test('cancel offline legacy no usa resumeSession que puede crear', () async {
    final gateway = _RecoverableDesktopGateway()
      ..hangingInterruptsRemaining = 1;
    final chat = _recoverableChat(
      'legacy-cancel-no-create',
      gateway,
      desktopRecoveryAttemptTimeout: const Duration(milliseconds: 20),
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 1)],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'turno legacy',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('legacy-cancel-no-create', _NoopOutbox()),
    );
    final resumesBeforeCancel = gateway.resumeCalls;

    chat.cancel();
    await _waitUntil(() => gateway.interruptCalls == 1);
    await Future<void>.delayed(const Duration(milliseconds: 70));

    expect(gateway.resumeCalls, resumesBeforeCancel);
    expect(gateway.interruptCalls, 1);
  });

  test('cancel tras perder el runtime reanuda el stored id sin crear', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..recoveryExistingGate = Completer<DesktopSessionSnapshot>();
    final chat = _recoverableChat(
      'cancel-runtime-retired',
      gateway,
      desktopRecoveryAttemptTimeout: const Duration(milliseconds: 60),
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 1)],
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'turno viejo',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('cancel-runtime-retired', _NoopOutbox()),
    );
    final createsBeforeCancel = gateway.createForFirstSubmitCalls;
    gateway.drop();
    await _waitUntil(() => chat.desktopRuntimeSessionId == null);

    chat.cancel();
    gateway.recoveryExistingGate!.complete(
      const DesktopSessionBinding(
        runtimeSessionId: 'runtime-recovered-after-cancel',
        storedSessionId: 'cancel-runtime-retired',
        created: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(
      gateway.interruptedRuntimeIds,
      contains('runtime-recovered-after-cancel'),
      reason:
          'resumeCalls=${gateway.resumeExistingCalls} state=${chat.state} runtime=${chat.desktopRuntimeSessionId}',
    );

    expect(gateway.createForFirstSubmitCalls, createsBeforeCancel);
    expect(
      gateway.resumeExistingStoredIds,
      contains('session-cancel-runtime-retired'),
    );
    expect(chat.state, ChatPipelineState.cancelled);
  });

  test(
    'cancel offline reata la sesión e interrumpe el runtime recuperado',
    () async {
      final gateway = _LifecycleRecoverableGateway()
        ..hangingInterruptsRemaining = 1;
      final chat = _recoverableChat(
        'cancel-offline',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 20),
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'trabajo largo',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('cancel-offline', _NoopOutbox()),
      );
      expect(chat.isStreaming, isTrue);
      final createsBeforeCancel = gateway.createForFirstSubmitCalls;

      chat.cancel();

      await _waitUntil(
        () => gateway.resumeExistingCalls >= 1 && gateway.interruptCalls >= 2,
        timeout: const Duration(milliseconds: 500),
      );
      expect(chat.state, ChatPipelineState.cancelled);
      expect(gateway.connectCalls, greaterThanOrEqualTo(2));
      expect(gateway.resumeExistingCalls, greaterThanOrEqualTo(1));
      expect(gateway.interruptedRuntimeIds, hasLength(2));
      expect(
        gateway.interruptedRuntimeIds.last,
        startsWith('runtime-recovery-'),
      );
      expect(gateway.committedRecoveryRuntimeIds, [
        gateway.interruptedRuntimeIds.last,
      ]);
      expect(gateway.createForFirstSubmitCalls, createsBeforeCancel);
      expect(gateway.submitCalls, 1);
    },
  );

  test(
    'un turno nuevo espera a que el cancel offline quede entregado',
    () async {
      final gateway = _LifecycleRecoverableGateway()
        ..hangingInterruptsRemaining = 1;
      final chat = _recoverableChat(
        'cancel-before-next',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
        desktopRecoveryBackoff: const [
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'turno viejo',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('cancel-before-next', _NoopOutbox()),
      );
      final stop = chat.cancel();

      await _waitUntil(() => gateway.interruptCalls == 2);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(gateway.submitCalls, 1);
      final recoveredRuntimeId = gateway.interruptedRuntimeIds.last;
      gateway.emit(
        'message.complete',
        sessionId: recoveredRuntimeId,
        payload: const {'text': 'Operation interrupted.'},
      );
      await stop;
      final next = chat.send(
        fullText: 'turno nuevo',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('cancel-before-next-2', _NoopOutbox()),
      );
      expect(await next.timeout(const Duration(milliseconds: 500)), isTrue);
      expect(gateway.interruptCalls, 2);
      expect(gateway.submitCalls, 2);
    },
  );

  test('error terminal 4007 confirma Stop sin retirar el runtime', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..interruptErrorsRemaining = 1
      ..interruptError = const TuiGatewayRpcError(
        'session.interrupt',
        'session not found',
        code: 4007,
      );
    final chat = _recoverableChat(
      'cancel-terminal-error',
      gateway,
      desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
    );
    addTearDown(chat.dispose);

    await chat.send(
      fullText: 'turno perdido',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('cancel-terminal-error', _NoopOutbox()),
    );
    expect(chat.desktopRuntimeSessionId, isNotNull);

    final runtimeId = chat.desktopRuntimeSessionId;
    await chat.cancel();

    expect(gateway.interruptCalls, 1);
    expect(chat.stopConfirmationState, StopConfirmationState.confirmed);
    expect(chat.desktopRuntimeSessionId, runtimeId);
  });

  test(
    'terminal ausente conserva el runtime para el turno siguiente',
    () async {
      final gateway = _LifecycleRecoverableGateway();
      final chat = _recoverableChat(
        'cancel-terminal-timeout',
        gateway,
        desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
        desktopRecoveryBackoff: const [Duration.zero],
      );
      addTearDown(chat.dispose);

      await chat.send(
        fullText: 'turno viejo',
        model: 'hermes-agent',
        history: const [],
        delivery: _delivery('cancel-terminal-timeout', _NoopOutbox()),
      );
      final oldRuntimeId = gateway.submittedRuntimeIds.single;
      await chat.cancel();

      await chat
          .send(
            fullText: 'turno nuevo',
            model: 'hermes-agent',
            history: const [],
            delivery: _delivery('cancel-terminal-timeout-2', _NoopOutbox()),
          )
          .timeout(const Duration(milliseconds: 300));

      expect(gateway.submittedRuntimeIds, hasLength(2));
      expect(gateway.submittedRuntimeIds.last, oldRuntimeId);
      expect(chat.desktopRuntimeSessionId, oldRuntimeId);
      expect(chat.isStreaming, isTrue);
    },
  );

  test('dispose detiene el reintento de cancel offline', () async {
    final gateway = _LifecycleRecoverableGateway()
      ..hangingInterruptsRemaining = 10;
    final chat = _recoverableChat(
      'cancel-dispose',
      gateway,
      desktopRecoveryAttemptTimeout: const Duration(milliseconds: 30),
      desktopRecoveryBackoff: const [Duration.zero, Duration(milliseconds: 10)],
    );

    await chat.send(
      fullText: 'turno desechado',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('cancel-dispose', _NoopOutbox()),
    );
    final resumesBeforeCancel = gateway.resumeExistingCalls;
    chat.cancel();
    await _waitUntil(() => gateway.interruptCalls == 1);
    final next = chat.send(
      fullText: 'no debe salir',
      model: 'hermes-agent',
      history: const [],
      delivery: _delivery('cancel-dispose-2', _NoopOutbox()),
    );

    chat.dispose();
    expect(await next.timeout(const Duration(milliseconds: 200)), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(gateway.interruptCalls, 1);
    expect(gateway.resumeExistingCalls, resumesBeforeCancel);
    expect(gateway.submitCalls, 1);
  });

  test(
    'sin idempotencia, un corte no adopta assistant final por GET',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _CompletedTranscriptApi(const [
        {'role': 'user', 'content': 'dame noticias'},
        {'role': 'assistant', 'content': 'Aquí están las noticias.'},
      ]);
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('drop-reconcile'),
        sessionId: 'session-drop-reconcile',
        sessionTitle: 'drop-reconcile',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 1),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'dame noticias',
        model: 'hermes-agent',
        history: const [],
      );

      gateway.drop();

      await _waitUntil(() => chat.awaitingDurableTurnRecovery);
      expect(chat.awaitingDurableTurnRecovery, isTrue);
      expect(api.calls, 0);
      expect(chat.messages.where((row) => row['role'] == 'assistant_error'), isEmpty);
      expect(
        chat.messages.any(
          (message) => message['content'] == 'Aquí están las noticias.',
        ),
        isFalse,
      );
    },
  );

  test('recovery legacy no consume GET final ni drena la cola', () async {
    SharedPreferences.setMockInitialValues({});
    final gateway = _QueueAuthorizedDroppingGateway();
    final api = _SingleAuthorizedTranscriptApi(const [
      {
        'message_id': 'legacy-authority-user',
        'role': 'user',
        'content': 'dame noticias',
      },
      {
        'message_id': 'legacy-authority-final',
        'role': 'assistant',
        'content': 'Aquí están las noticias.',
      },
    ]);
    final terminalEvents = <ActiveChatEvent>[];
    final chat = ActiveChat(
      compressionRestoreStore: testCompressionRestoreStore(),
      connection: _connection('legacy-authority-once'),
      sessionId: 'session-legacy-authority-once',
      sessionTitle: 'legacy-authority-once',
      notifications: null,
      onTerminal: () {},
      api: api,
      desktopGateway: gateway,
      terminalReconcileBudget: const Duration(milliseconds: 80),
    );
    addTearDown(chat.dispose);
    final subscription = chat.changes.listen(terminalEvents.add);
    addTearDown(subscription.cancel);

    await chat.send(
      fullText: 'dame noticias',
      model: 'hermes-agent',
      history: const [],
    );
    chat.enqueue('continúa con el siguiente turno');
    gateway.emit('message.delta', payload: const {'text': 'Aquí están'});
    await _waitUntil(() => chat.assistantContent == 'Aquí están');

    gateway.drop();
    await _waitUntil(() => chat.awaitingDurableTurnRecovery);

    expect(chat.awaitingDurableTurnRecovery, isTrue);
    expect(api.calls, 0);
    expect(api.firstRead.isCompleted, isFalse);
    expect(api.redundantRead.isCompleted, isFalse);
    expect(
      terminalEvents.where((event) => event == ActiveChatEvent.done),
      isEmpty,
    );
    expect(gateway.submitCalls, 1);
    expect(gateway.listActiveCalls, 0);
    expect(chat.lastPrompt, 'dame noticias');
    expect(
      chat.messages.any((message) => message['content'] == 'Aquí están'),
      isTrue,
    );
  });

  test(
    'recovery legacy no lee tool ni assistant final tras socket drop',
    () async {
      final gateway = _DroppingDesktopGateway();
      final api = _ToolThenFinalTranscriptApi();
      final chat = ActiveChat(
        compressionRestoreStore: testCompressionRestoreStore(),
        connection: _connection('drop-tool-then-final'),
        sessionId: 'session-drop-tool-then-final',
        sessionTitle: 'drop-tool-then-final',
        notifications: null,
        onTerminal: () {},
        api: api,
        desktopGateway: gateway,
        terminalReconcileBudget: const Duration(seconds: 2),
      );
      addTearDown(chat.dispose);
      await chat.send(
        fullText: 'usa tool',
        model: 'hermes-agent',
        history: const [],
      );

      gateway.drop();
      await _waitUntil(() => chat.awaitingDurableTurnRecovery);

      expect(chat.awaitingDurableTurnRecovery, isTrue);
      expect(api.calls, 0);
      expect(api.firstRead.isCompleted, isFalse);
      expect(
        chat.messages.any(
          (message) => message['content'] == 'respuesta final durable',
        ),
        isFalse,
      );
      expect(api.finalReady.isCompleted, isFalse);
    },
  );

  // OFFLINE-LATCH (EMU-VERIFY §2): a viewer recovery stopped by a transport
  // or credential failure stayed closed for good: the chat showed "Offline"
  // while its socket was back, Retry did nothing, and a refused credential
  // never said so. Only reopening the chat cleared it.
  group('a stopped viewer recovery', () {
    const recovered = DesktopSessionSnapshot(
      runtimeSessionId: 'runtime-offline-latch-recovered',
      storedSessionId: 'session-offline-latch',
      created: false,
    );
    List<Map<String, dynamic>> history() => [
      {
        'message_id': 'offline-latch-history',
        'role': 'assistant',
        'content': 'durable history',
      },
    ];
    const refusedTicket = DashboardWebSocketAuthException(
      DashboardWebSocketAuthFailureCode.unavailable,
      statusCode: 401,
    );

    test('T1: a refused credential in the reattach says "sign in"', () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        // The cold open fails in transit: the viewer reattaches.
        ..resumeExistingError = WebSocketChannelException.from(
          const SocketException('Connection refused'),
        )
        ..resumeExistingFailuresRemaining = 1
        // Its connect meets the latched credential.
        ..recoveryConnectError = const DashboardAuthException(
          DashboardAuthFailureCode.loginRequired,
        )
        ..recoverySnapshot = recovered;
      final chat = _productionAttachChat(
        'offline-latch',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => history(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await _waitUntil(() => gateway.connectCalls >= 2);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(chat.desktopRuntimeSessionId, isNull);
      expect(
        chat.dashboardAuthRequired,
        isTrue,
        reason: 'the reattach stopped on a refused credential',
      );
      expect(chat.dashboardAuthNoticeVisible, isTrue);
      _expectNoViewerAttachmentMutations(gateway, api);
    });

    test('T2: the socket coming back reopens it once and the viewer '
        'reattaches without reopening the chat', () async {
      final api = _RestFallbackApiClient();
      final gateway = _LinkedViewerGateway()
        ..resumeExistingError = refusedTicket
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = recovered;
      final chat = _productionAttachChat(
        'offline-latch',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => history(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gateway.resumeExistingCalls, 1, reason: 'the cold open stopped');
      expect(chat.desktopRuntimeSessionId, isNull);

      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gateway.resumeExistingCalls, 1, reason: 'closed while down');

      gateway.comeBack();
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == recovered.runtimeSessionId,
      );
      expect(gateway.resumeExistingCalls, 2, reason: 'one reattach');
      expect(chat.transportStatus.state, ChatTransportState.connected);
      expect(chat.dashboardAuthRequired, isFalse);
      _expectNoViewerAttachmentMutations(gateway, api);
    });

    test('T3: Retry on a live socket reopens it once', () async {
      final api = _RestFallbackApiClient();
      final gateway = _ActivityLifecycleRecoverableGateway()
        ..resumeExistingError = refusedTicket
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = recovered;
      final chat = _productionAttachChat(
        'offline-latch',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => history(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gateway.resumeExistingCalls, 1);
      expect(chat.desktopRuntimeSessionId, isNull);

      await chat.retryConnectionNow();
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == recovered.runtimeSessionId,
      );
      expect(gateway.resumeExistingCalls, 2, reason: 'one reattach');
      expect(chat.transportStatus.state, ChatTransportState.connected);
      _expectNoViewerAttachmentMutations(gateway, api);
    });

    test('T4: a terminal stop stays closed when the socket comes back or on '
        'Retry', () async {
      final api = _RestFallbackApiClient();
      final gateway = _LinkedViewerGateway()
        ..resumeExistingError = const TuiGatewayRpcError(
          'session.resume',
          'resume refused',
          code: 4030,
          origin: CompressionFailureOrigin.remoteRpc,
        )
        ..resumeExistingFailuresRemaining = 1
        ..recoverySnapshot = recovered;
      final chat = _productionAttachChat(
        'offline-latch',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => history(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gateway.resumeExistingCalls, 1);

      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gateway.comeBack();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await chat.retryConnectionNow();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        gateway.resumeExistingCalls,
        1,
        reason: 'a terminal stop is never reopened',
      );
      expect(chat.desktopRuntimeSessionId, isNull);
      _expectNoViewerAttachmentMutations(gateway, api);
    });

    test('T5: at most one reattach per link-up edge', () async {
      final api = _RestFallbackApiClient();
      final gateway = _LinkedViewerGateway()
        ..resumeExistingError = refusedTicket
        // The cold open and the first reopened reattach both stop.
        ..resumeExistingFailuresRemaining = 2
        ..recoverySnapshot = recovered;
      final chat = _productionAttachChat(
        'offline-latch',
        gateway,
        api: api,
        storedMessageLoader: (_, _) async => history(),
      );
      addTearDown(chat.dispose);

      await chat.loadMessages(profile: 'owner-profile');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gateway.comeBack();
      await _waitUntil(() => gateway.resumeExistingCalls == 2);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(chat.desktopRuntimeSessionId, isNull, reason: 'stopped again');

      // More link notifications on the live socket are not new edges.
      for (var i = 0; i < 3; i++) {
        gateway.linkSignal.notify();
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gateway.resumeExistingCalls, 2, reason: 'no edge, no reattach');

      gateway.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gateway.comeBack();
      await _waitUntil(
        () => chat.desktopRuntimeSessionId == recovered.runtimeSessionId,
      );
      expect(gateway.resumeExistingCalls, 3, reason: 'one per edge');
      _expectNoViewerAttachmentMutations(gateway, api);
    });
  });

  // conn-registry (desktop-parity point 2): a live turn that goes 45 s without
  // a runtime event asks `session.active_list` once (15 s bound). Desktop:
  // apps/desktop/src/store/session-states.ts:347-546 (`onEventSilence`).
  group('conn-registry silent-turn probe', () {
    ({ActiveChat chat, _ActivityLifecycleRecoverableGateway gateway, String runtime})
    startTurn(FakeAsync time, String id) {
      final gateway = _ActivityLifecycleRecoverableGateway();
      final chat = _recoverableChat(id, gateway, turnIdempotencySupported: false);
      unawaited(
        chat.send(fullText: 'sigue', model: 'hermes-agent', history: const []),
      );
      time.flushMicrotasks();
      final runtime = chat.desktopRuntimeSessionId!;
      gateway.emit('message.start', sessionId: runtime);
      time.flushMicrotasks();
      expect(chat.isStreaming, isTrue);
      return (chat: chat, gateway: gateway, runtime: runtime);
    }

    DesktopActiveSessionList listing(String runtime, String status) =>
        DesktopActiveSessionList(
          sessions: [
            DesktopActiveSession(
              runtimeSessionId: runtime,
              storedSessionId: 'session-probe',
              status: status,
            ),
          ],
        );

    // DISENO-REGISTRO R2: the registry follows the server's frames in shadow
    // and agrees with the pipeline on an ordinary turn (no divergence).
    test('R2 shadow registry follows an ordinary turn without diverging', () {
      final logs = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = original);
      fakeAsync((time) {
        final t = startTurn(time, 'registry-shadow');
        expect(t.chat.turnRegistry.value.busy, isTrue);
        expect(t.chat.turnRegistry.value.turnLive, isTrue);
        t.gateway.emit(
          'message.delta',
          sessionId: t.runtime,
          payload: const {'text': 'hola'},
        );
        time.elapse(const Duration(seconds: 3));
        t.gateway.emit(
          'message.complete',
          sessionId: t.runtime,
          payload: const {'text': 'hola'},
        );
        time.elapse(const Duration(seconds: 1));
        expect(t.chat.isStreaming, isFalse);
        expect(t.chat.turnRegistry.value.busy, isFalse);
        expect(
          t.chat.turnRegistry.value.lastClose,
          TurnCloseReason.complete,
        );
        t.chat.dispose();
        time.flushMicrotasks();
      });
      expect(logs.where((l) => l.contains('[turn-registry] diverge')), isEmpty);
    });

    // R4 (flag HERMES_SESSION_TURN_REGISTRY): Hermes says running:false; the
    // pipeline ignores that frame, the registry closes and active_list is
    // asked at once (Desktop: session-info.ts:188-193 «running=false is a
    // terminal fact»; the verdict fences a frame of another execution).
    for (final enabled in [true, false]) {
      test('R4 info running:false is checked at once (flag $enabled)', () {
        addTearDown(() => debugSessionTurnRegistryOverride = null);
        debugSessionTurnRegistryOverride = enabled;
        fakeAsync((time) {
          final t = startTurn(time, 'registry-close-$enabled');
          t.gateway.activeListOverride = const DesktopActiveSessionList();
          final before = t.gateway.listActiveSessionsCalls;
          t.gateway.emit(
            'session.info',
            sessionId: t.runtime,
            payload: const {'running': false},
          );
          time.elapse(const Duration(seconds: 1));
          if (enabled) {
            expect(t.gateway.listActiveSessionsCalls, before + 1);
            time.elapse(const Duration(seconds: 16));
            expect(t.chat.isStreaming, isFalse);
            expect(t.chat.state, isNot(ChatPipelineState.failed));
          } else {
            expect(t.gateway.listActiveSessionsCalls, before);
            expect(t.chat.isStreaming, isTrue);
          }
          t.chat.dispose();
          time.flushMicrotasks();
        });
      });
    }

    test('R4 a late running:false the server contradicts keeps the turn', () {
      addTearDown(() => debugSessionTurnRegistryOverride = null);
      debugSessionTurnRegistryOverride = true;
      fakeAsync((time) {
        final t = startTurn(time, 'registry-close-stale');
        t.gateway.activeListOverride = listing(t.runtime, 'working');
        t.gateway.emit(
          'session.info',
          sessionId: t.runtime,
          payload: const {'running': false},
        );
        time.elapse(const Duration(seconds: 2));
        expect(t.chat.isStreaming, isTrue);
        expect(
          t.chat.messages.where((m) => m['role'] == 'assistant_error'),
          isEmpty,
        );
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    // REVISION-4 E (1b): Hermes says the turn ended, but its stored history
    // never got this prompt (cut before the ack). The user's message must
    // never vanish: it stays with a «no se confirmó» card and Reintentar
    // (AUDITORIA A.4, send failure MANTENER; Desktop keeps the message in
    // local state until the server confirms it and marks the failure:
    // submit.ts:1373-1411).
    test('an ended verdict for a prompt the server never stored keeps it '
        'with a retry card', () {
      fakeAsync((time) {
        // The prompt went out but Hermes never acknowledged it.
        final gateway = _UnackedSubmitGateway();
        final chat = _recoverableChat(
          'probe-unsent',
          gateway,
          turnIdempotencySupported: false,
          storedMessageLoader: (_, _) async => [
            {'id': 1, 'role': 'user', 'content': 'antes', 'timestamp': 1.0},
            {
              'id': 2,
              'role': 'assistant',
              'content': 'respuesta de antes',
              'timestamp': 2.0,
            },
          ],
        );
        unawaited(
          chat.send(
            fullText: 'mensaje que no llegó',
            model: 'hermes-agent',
            history: const [],
          ),
        );
        time.flushMicrotasks();
        gateway.activeListOverride = const DesktopActiveSessionList();
        time.elapse(const Duration(seconds: 46));
        time.elapse(const Duration(seconds: 16));
        expect(chat.isStreaming, isFalse);
        expect(
          chat.messages.where(
            (m) => m['role'] == 'user' && m['content'] == 'mensaje que no llegó',
          ),
          hasLength(1),
          reason: 'the unsent message is never lost',
        );
        final card = chat.messages.firstWhere(
          (m) => m['role'] == 'assistant_error',
          orElse: () => const <String, dynamic>{},
        );
        expect(card['_prompt'], 'mensaje que no llegó');
        expect(
          card['content'],
          isNot(activeChatTurnEndedWithoutReplyMessage),
          reason: 'not «sin respuesta»: the server never had it',
        );
        chat.dispose();
        time.flushMicrotasks();
      });
    });

    // REVISION-4 G + MEDIO 1: with the app away and the keep-alive holding,
    // the probe still asks Hermes; an ended turn whose reply the passive
    // read brings is settled there and announced once («respuesta lista»),
    // like the normal end of a turn (_completeRunOnce).
    test('in the background under the hold an ended turn settles and its '
        'reply is announced once', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      addTearDown(TurnKeepAliveHold.resetForTesting);
      fakeAsync((time) {
        final notifications = _CountingReplies(prefs)..appInForeground = false;
        final gateway = _ActivityLifecycleRecoverableGateway();
        final chat = ActiveChat(
          compressionRestoreStore: testCompressionRestoreStore(),
          connection: _connection('probe-bg'),
          sessionId: 'session-probe-bg',
          sessionTitle: 'probe-bg',
          notifications: notifications,
          onTerminal: () {},
          api: testApiClient(
            baseUrl: 'http://127.0.0.1:1',
            httpClient: MockClient((_) async => http.Response('nope', 404)),
          ),
          desktopGateway: gateway,
          allowUnownedDesktopSnapshotForTesting: true,
          turnIdempotencyCapability: () async => false,
          storedMessageLoader: (_, _) async => [
            {'id': 1, 'role': 'user', 'content': 'sigue', 'timestamp': 1.0},
            {
              'id': 2,
              'role': 'assistant',
              'content': 'respuesta guardada',
              'timestamp': 2.0,
            },
          ],
        );
        unawaited(
          chat.send(fullText: 'sigue', model: 'hermes-agent', history: const []),
        );
        time.flushMicrotasks();
        final runtime = chat.desktopRuntimeSessionId!;
        gateway.emit('message.start', sessionId: runtime);
        time.flushMicrotasks();
        chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
        chat.didChangeAppLifecycleState(AppLifecycleState.paused);
        TurnKeepAliveHold.held = true;
        time.flushMicrotasks();
        gateway.activeListOverride = const DesktopActiveSessionList();
        final asked = gateway.listActiveSessionsCalls;
        time.elapse(const Duration(seconds: 46));
        expect(gateway.listActiveSessionsCalls, greaterThan(asked));
        time.elapse(const Duration(seconds: 16));
        expect(chat.isStreaming, isFalse);
        expect(notifications.replies, 1);
        chat.dispose();
        time.flushMicrotasks();
      });
    });

    // A turn Hermes reports over, whose end frames never arrived (measured
    // on a Pixel: 5 min in the background with a 40 s network cut), is
    // settled by the probe and one passive read. The read brings the whole
    // stored turn; the live projection of the same turn (a sealed interim
    // reply, or the rows a recovery snapshot projected from `inflight`) must
    // not stay beside it. Desktop drops a sealed live bubble the stored turn
    // carries (use-session-actions/utils.ts:581-617 and :895-900).
    // [uncovered]: live text the stored turn does not hold is never dropped.
    // [reasoning]: the stored turn is one row whose `reasoning` holds the
    // interim text (measured on the Pixel's server, GPT via Responses).
    // [late]: the settle's own read still ends at the previous turn and the
    // stored turn lands with a later read (measured on the Pixel).
    for (final shape in const [
      'interim',
      'delta',
      'inflight',
      'uncovered',
      'reasoning',
      'late',
    ]) {
      test('an ended turn settled by the probe shows the stored turn once, '
          'without its live copy [$shape]', () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        addTearDown(TurnKeepAliveHold.resetForTesting);
        fakeAsync((time) {
          final notifications = _CountingReplies(prefs)
            ..appInForeground = false;
          final gateway = _ActivityLifecycleRecoverableGateway();
          final stored = 'session-probe-settled-$shape';
          var turnStored = shape != 'inflight' && shape != 'late';
          final folded = shape == 'reasoning' || shape == 'late';
          Map<String, dynamic> call(int id, String text, String tool) => {
            'id': id,
            'role': 'assistant',
            'content': text,
            'timestamp': id.toDouble(),
            'tool_calls': [
              {
                'id': tool,
                'function': {'name': 'terminal', 'arguments': '{}'},
              },
            ],
          };
          Map<String, dynamic> result(int id, String tool) => {
            'id': id,
            'role': 'tool',
            'name': 'terminal',
            'tool_call_id': tool,
            'content': 'ok',
            'timestamp': id.toDouble(),
          };
          final chat = ActiveChat(
            compressionRestoreStore: testCompressionRestoreStore(),
            connection: _connection('probe-settled-$shape'),
            sessionId: stored,
            sessionTitle: 'probe-settled',
            notifications: notifications,
            onTerminal: () {},
            api: testApiClient(
              baseUrl: 'http://127.0.0.1:1',
              httpClient: MockClient((_) async => http.Response('nope', 404)),
            ),
            desktopGateway: gateway,
            allowUnownedDesktopSnapshotForTesting: true,
            turnIdempotencyCapability: () async => shape == 'inflight',
            storedMessageLoader: (_, _) async => !turnStored
                ? []
                : folded
                ? [
                    {'id': 1, 'role': 'user', 'content': 'antes', 'timestamp': 1.0},
                    {
                      'id': 2,
                      'role': 'assistant',
                      'content': 'respuesta anterior',
                      'timestamp': 2.0,
                    },
                    {'id': 3, 'role': 'user', 'content': 'sigue', 'timestamp': 3.0},
                    {
                      ...call(8, 'paso 2 FIN', 'A'),
                      'reasoning': 'paso 1\n\npaso 2',
                    },
                  ]
                : [
              {'id': 1, 'role': 'user', 'content': 'antes', 'timestamp': 1.0},
              {
                'id': 2,
                'role': 'assistant',
                'content': 'respuesta anterior',
                'timestamp': 2.0,
              },
              if (turnStored) ...[
                {'id': 3, 'role': 'user', 'content': 'sigue', 'timestamp': 3.0},
                call(4, 'paso 1', 'A'),
                result(5, 'A'),
                call(6, 'paso 2', 'B'),
                result(7, 'B'),
                {
                  'id': 8,
                  'role': 'assistant',
                  'content': 'paso 2 FIN',
                  'timestamp': 8.0,
                },
              ],
            ],
          );
          {
            unawaited(
              chat.send(
                fullText: 'sigue',
                model: 'hermes-agent',
                history: const [],
              ),
            );
            time.flushMicrotasks();
            final runtime = chat.desktopRuntimeSessionId!;
            gateway.emit('message.start', sessionId: runtime);
            gateway.emit(
              shape == 'delta' ? 'message.delta' : 'message.interim',
              sessionId: runtime,
              payload: {
                'text': shape == 'uncovered' ? 'texto sin guardar' : 'paso 1',
              },
            );
            gateway.emit(
              'tool.start',
              sessionId: runtime,
              payload: const {'tool_id': 'A', 'name': 'terminal'},
            );
            time.flushMicrotasks();
            if (shape == 'inflight' || shape == 'late') {
              // The socket drops and the recovery projects the running turn
              // from the snapshot's `inflight` (the stored rows end at the
              // previous turn until the turn is written).
              gateway.recoverySnapshot = DesktopSessionSnapshot(
                runtimeSessionId: runtime,
                storedSessionId: stored,
                created: false,
                messagesProvided: false,
                running: true,
                inflight: DesktopInflightTurn(user: 'sigue', streaming: true),
              );
              gateway.activeListOverride = listing(runtime, 'working');
              gateway.drop();
              time.elapse(const Duration(seconds: 5));
              turnStored = shape == 'inflight';
            }
          }
          expect(chat.isStreaming, isTrue, reason: 'precondition: turn live');
          chat.didChangeAppLifecycleState(AppLifecycleState.hidden);
          chat.didChangeAppLifecycleState(AppLifecycleState.paused);
          TurnKeepAliveHold.held = true;
          time.flushMicrotasks();
          gateway.activeListOverride = const DesktopActiveSessionList();
          time.elapse(const Duration(seconds: 46));
          time.elapse(const Duration(seconds: 16));
          expect(chat.isStreaming, isFalse);
          chat.didChangeAppLifecycleState(AppLifecycleState.resumed);
          time.elapse(const Duration(seconds: 20));
          if (shape == 'late') {
            turnStored = true;
            unawaited(
              chat.loadMessages(passiveOnly: true, observePassiveActivity: false),
            );
            time.elapse(const Duration(seconds: 20));
          }
          expect(
            [
              for (final m in chat.messages.reversed)
                if (m['role'] == 'user' || m['role'] == 'assistant')
                  '${m['role']}:${m['content']}',
            ],
            [
              'user:antes',
              'assistant:respuesta anterior',
              'user:sigue',
              if (!folded) 'assistant:paso 1',
              if (!folded) 'assistant:paso 2',
              'assistant:paso 2 FIN',
              if (shape == 'uncovered') 'assistant:texto sin guardar',
            ],
            reason: shape == 'uncovered'
                ? 'live text the stored turn does not hold stays'
                : 'the stored turn once, in order, and nothing of its '
                      'live copy',
          );
          chat.dispose();
          time.flushMicrotasks();
        });
      });
    }

    // Measured on a device: the turn ended while the app was
    // away with its delegated child still running, and the pill read
    // «Detenido · 1 subagente» for two minutes of live child work. Desktop's
    // settle interrupts nothing (store/session-states.ts:462-487).
    test('an ended turn settled by the probe does not stop its running '
        'subagent', () {
      fakeAsync((time) {
        final t = startTurn(time, 'probe-settled-subagent');
        t.gateway.emit(
          'subagent.start',
          sessionId: t.runtime,
          payload: const {'subagent_id': 'child-bg', 'status': 'running'},
        );
        time.flushMicrotasks();
        expect(t.chat.subagentAggregate.activeCount, 1);
        t.gateway.activeListOverride = const DesktopActiveSessionList();
        time.elapse(const Duration(seconds: 46));
        time.elapse(const Duration(seconds: 16));
        expect(t.chat.isStreaming, isFalse);
        expect(
          t.chat.subagentPhasesForTesting,
          isNot(contains(SubagentActivityPhase.cancelled)),
          reason: 'the settle interrupts nothing',
        );
        expect(t.chat.subagentAggregate.activeCount, 1);
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    // REVISION-3 BAJO 11: a new turn starts with a fresh clock, never the
    // previous turn's server start (message.start seeds it with ??=).
    test('the next turn never inherits the previous turn clock', () {
      fakeAsync((time) {
        final t = startTurn(time, 'clock-fresh');
        final old = DateTime.utc(2020);
        t.gateway.emit(
          'message.start',
          sessionId: t.runtime,
          payload: {'turn_started_at': old.millisecondsSinceEpoch / 1000},
        );
        t.gateway.emit(
          'message.complete',
          sessionId: t.runtime,
          payload: const {'text': 'uno'},
        );
        time.elapse(const Duration(seconds: 2));
        expect(t.chat.isStreaming, isFalse);
        unawaited(
          t.chat.send(fullText: 'dos', model: 'hermes-agent', history: const []),
        );
        time.flushMicrotasks();
        t.gateway.emit('message.start', sessionId: t.chat.desktopRuntimeSessionId);
        time.flushMicrotasks();
        expect(t.chat.desktopTurnStartedAt, isNot(old));
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    test('working keeps the turn and asks again after the next window', () {
      fakeAsync((time) {
        final t = startTurn(time, 'probe-working');
        t.gateway.activeListOverride = listing(t.runtime, 'working');
        final before = t.gateway.listActiveSessionsCalls;
        time.elapse(const Duration(seconds: 44));
        expect(t.gateway.listActiveSessionsCalls, before, reason: 'not yet');
        time.elapse(const Duration(seconds: 2));
        expect(t.gateway.listActiveSessionsCalls, before + 1);
        expect(t.chat.isStreaming, isTrue);
        time.elapse(const Duration(seconds: 46));
        expect(t.gateway.listActiveSessionsCalls, before + 2);
        expect(t.chat.isStreaming, isTrue);
        expect(
          t.chat.messages.where((m) => m['role'] == 'assistant_error'),
          isEmpty,
        );
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    test('no answer keeps the turn without any error', () {
      fakeAsync((time) {
        final t = startTurn(time, 'probe-unanswered');
        t.gateway.activeListError = StateError('roster unavailable');
        time.elapse(const Duration(seconds: 46));
        expect(t.chat.isStreaming, isTrue);
        t.gateway.activeListError = null;
        t.gateway.activeListOverride = listing(t.runtime, 'mystery');
        time.elapse(const Duration(seconds: 46));
        expect(t.chat.isStreaming, isTrue, reason: 'unknown status keeps it');
        expect(
          t.chat.messages.where((m) => m['role'] == 'assistant_error'),
          isEmpty,
        );
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    test('an event inside the window restarts the silence clock', () {
      fakeAsync((time) {
        final t = startTurn(time, 'probe-event');
        t.gateway.activeListOverride = const DesktopActiveSessionList();
        final before = t.gateway.listActiveSessionsCalls;
        time.elapse(const Duration(seconds: 30));
        t.gateway.emit(
          'message.delta',
          sessionId: t.runtime,
          payload: const {'text': 'parcial'},
        );
        time.elapse(const Duration(seconds: 16));
        expect(t.gateway.listActiveSessionsCalls, before);
        expect(t.chat.isStreaming, isTrue);
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });

    test('ended settles the turn without an error row', () {
      fakeAsync((time) {
        final t = startTurn(time, 'probe-ended');
        t.gateway.emit(
          'message.delta',
          sessionId: t.runtime,
          payload: const {'text': 'respuesta parcial'},
        );
        time.flushMicrotasks();
        // Hermes no longer lists the runtime: its turn is over.
        t.gateway.activeListOverride = const DesktopActiveSessionList();
        time.elapse(const Duration(seconds: 46));
        time.elapse(const Duration(seconds: 16));
        expect(t.chat.isStreaming, isFalse);
        expect(t.chat.state, isNot(ChatPipelineState.failed));
        expect(
          t.chat.messages.where(
            (m) =>
                m['role'] == 'assistant_error' &&
                m['content'] != activeChatTurnEndedWithoutReplyMessage,
          ),
          isEmpty,
          reason: 'no «No se pudo recuperar el turno»',
        );
        t.chat.dispose();
        time.flushMicrotasks();
      });
    });
  });
}

class _NoopOutbox implements TurnOutboxPersistence {
  int deleteCalls = 0;

  @override
  Future<void> delete(PreparedTurn turn) async {
    deleteCalls++;
  }

  @override
  Future<void> save(PreparedTurn turn) async {}
}

class _CountingReplies extends NotificationService {
  _CountingReplies(super.prefs);
  int replies = 0;

  @override
  Future<void> replyReady({
    required String preview,
    String? instance,
    String? session,
    String? connId,
    String? sessionId,
    NotificationChatSurface surface = NotificationChatSurface.normal,
    String? profile,
    String? roomId,
    bool replyable = false,
  }) async {
    replies += 1;
  }
}

final class _DpLiveSink implements RichNotificationSink {
  final live = <Map<String, Object?>>[];
  final cancelled = <String?>[];
  @override
  Future<void> cancel({required int id, String? tag}) async =>
      cancelled.add(tag);
  @override
  Future<void> confirm({
    required int id,
    String? tag,
    String? title,
    required String text,
    int timeoutMs = 4000,
    bool onlyIfActive = false,
  }) async {}
  @override
  Future<bool> postConversation(Map<String, Object?> args) async => true;

  @override
  Future<void> postLiveUpdate(Map<String, Object?> args) async =>
      live.add(args);
}
