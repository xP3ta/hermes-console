import 'dart:async';
import 'dart:math';

import '../../models/agent_profile.dart';
import '../../models/connection.dart';
import '../../models/desktop_active_session.dart';
import '../../models/hosted_groups.dart';
import '../../services/bot_roster_store.dart';
import '../../services/shared_gateway_pool.dart';
import '../../services/tui_gateway_client.dart';
import '../state/attention.dart';
import '../state/bot_chat_registry.dart';
import '../state/bot_chat_target.dart';
import '../state/bot_presence.dart';
import 'room_log_cursor.dart';

/// Gateway surface Bot Mode reads. [TuiGatewayClient] implements it through
/// [TuiBotModeGateway]; tests use a fake.
abstract interface class BotModeGateway implements BotChatTitleLookup {
  Future<List<AgentProfile>> listProfiles();
  Future<DesktopActiveSessionList> listActiveSessions();
  Future<GroupsCapabilities> groupCapabilities();
  Future<List<HostedGroupRoom>> listGroups({required int generation});
  Future<({HostedGroupRoom room, RoomDriverStatus? driverStatus})> groupState(
    String roomId, {
    required int generation,
  });
  Future<HostedGroupLogPage> groupLog(
    String roomId, {
    required int sinceSeq,
    required int limit,
    required int generation,
  });
  Future<HostedGroupRoom> stopGroup(String roomId, {required int generation});
  Future<HostedGroupRoom> retryGroupTask(
    String roomId, {
    required String taskId,
    required int generation,
  });
  Future<HostedGroupRoom> approveGroupTask(
    String roomId, {
    required RoomApprovalAction action,
    required String choice,
    required int generation,
  });
  @override
  Future<AgentProfileSessionSummary?> findBotChatByTitle(String profile);
}

/// Optional: `groups.list` with the rows Console cannot read kept apart
/// (by id) instead of failing the whole list. [TuiBotModeGateway] has it;
/// a gateway without it keeps the strict all-or-nothing list.
abstract interface class BotModeListingGateway {
  Future<HostedGroupListing> listGroupsDetailed({required int generation});
}

/// Optional: `groups.state` with its `change_events`, true when the backend
/// pushes `groups.changed` for the room (Hermes Agent
/// `gateway/hosted_room_context.py`; older backends omit it).
/// [TuiBotModeGateway] has it.
abstract interface class BotModeRoomEventsGateway {
  Future<
    ({HostedGroupRoom room, RoomDriverStatus? driverStatus, bool changeEvents})
  >
  groupStateWithEvents(String roomId, {required int generation});
}

/// [gateway]'s listing: tolerant when it can be, strict otherwise.
Future<HostedGroupListing> botModeListing(
  BotModeGateway gateway, {
  required int generation,
}) async {
  if (gateway is BotModeListingGateway) {
    return (gateway as BotModeListingGateway).listGroupsDetailed(
      generation: generation,
    );
  }
  return HostedGroupListing(
    rooms: await gateway.listGroups(generation: generation),
  );
}

/// `groups.capabilities` answered «method not found»: no rooms on this
/// server at all (not a failure to retry soon).
bool isGroupsUnsupported(Object error) =>
    error is TuiGatewayRpcError && error.code == -32601;

final class TuiBotModeGateway
    implements
        BotModeGateway,
        BotModeListingGateway,
        BotModeRoomEventsGateway,
        BotChatRegistryProbe {
  final TuiGatewayClient client;
  const TuiBotModeGateway(this.client);

  static String _nonce(String prefix) {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return '$prefix-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }

  @override
  Future<List<AgentProfile>> listProfiles() =>
      client.listProfiles(includeSessions: true);
  @override
  Future<DesktopActiveSessionList> listActiveSessions() =>
      client.listActiveSessions();
  @override
  Future<GroupsCapabilities> groupCapabilities() => client.groupCapabilities();
  @override
  Future<List<HostedGroupRoom>> listGroups({required int generation}) =>
      client.listGroups(generation: generation);
  @override
  Future<HostedGroupListing> listGroupsDetailed({required int generation}) =>
      client.listGroupsDetailed(generation: generation);
  @override
  Future<({HostedGroupRoom room, RoomDriverStatus? driverStatus})> groupState(
    String roomId, {
    required int generation,
  }) => client.groupStateWithDriver(roomId, generation: generation);
  @override
  Future<
    ({HostedGroupRoom room, RoomDriverStatus? driverStatus, bool changeEvents})
  >
  groupStateWithEvents(String roomId, {required int generation}) =>
      client.groupStateWithEvents(roomId, generation: generation);
  @override
  Future<HostedGroupLogPage> groupLog(
    String roomId, {
    required int sinceSeq,
    required int limit,
    required int generation,
  }) => client.groupLog(
    roomId,
    sinceSeq: sinceSeq,
    limit: limit,
    generation: generation,
  );
  @override
  Future<HostedGroupRoom> stopGroup(String roomId, {required int generation}) =>
      client.stopGroup(
        roomId: roomId,
        cancelId: _nonce('cancel'),
        generation: generation,
      );
  @override
  Future<HostedGroupRoom> retryGroupTask(
    String roomId, {
    required String taskId,
    required int generation,
  }) => client.retryGroupTask(
    roomId: roomId,
    taskId: taskId,
    generation: generation,
  );
  @override
  Future<HostedGroupRoom> approveGroupTask(
    String roomId, {
    required RoomApprovalAction action,
    required String choice,
    required int generation,
  }) => client.approveGroupTask(
    roomId: roomId,
    memberId: action.memberId,
    taskId: action.taskId,
    executionGeneration: action.executionGeneration,
    choice: choice,
    requestId: action.requestId,
    generation: generation,
  );
  @override
  Future<AgentProfileSessionSummary?> findBotChatByTitle(String profile) =>
      client.findBotChatByTitle(profile);
  @override
  Future<BotChatProbe> probeBotChat(String sessionId) =>
      client.probeBotChat(sessionId);
}

/// One hosted room as Bot Mode sees it.
final class BotModeRoom {
  final HostedGroupRoom room;
  final RoomDriverStatus? driverStatus;
  final HostedGroupLogPage? log;
  final RoomAttention attention;

  const BotModeRoom({
    required this.room,
    required this.driverStatus,
    required this.log,
    required this.attention,
  });
}

final class BotModeRow {
  final AgentProfile profile;
  final BotPresence presence;
  final BotChatTarget chat;
  final List<AttentionItem> attention;

  const BotModeRow({
    required this.profile,
    required this.presence,
    required this.chat,
    required this.attention,
  });
}

final class BotModeSnapshot {
  final List<BotModeRow> bots;
  final List<BotModeRoom> rooms;
  final GroupsCapabilities? capabilities;
  final DateTime loadedAt;

  const BotModeSnapshot({
    required this.bots,
    required this.rooms,
    required this.capabilities,
    required this.loadedAt,
  });

  HostedGroupsSnapshot get hostedGroups => HostedGroupsSnapshot(
    capabilities: capabilities,
    rooms: [for (final r in rooms) r.room],
    // Index-aligned with [rooms]: a room without a log stays a null entry.
    logs: [for (final r in rooms) r.log],
    driverStatuses: {
      for (final r in rooms)
        r.room.roomId: ?r.driverStatus,
    },
  );

  int get attentionCount =>
      rooms.fold(0, (sum, room) => sum + room.attention.count);
}

/// Bot Mode data layer (spec 070 T202): one pooled socket per connection,
/// incremental room logs and server-derived presence/attention.
///
/// Owns a [SharedGatewayLease]; [close] releases it (the pool sends the
/// WebSocket close frame when the last lease goes away).
final class BotModeRepository {
  final BotModeGateway gateway;
  final void Function()? onClose;
  final DateTime Function() _now;
  final int logPageLimit;
  final Map<String, RoomLogCursor> _cursors = {};
  int? _cursorGeneration;
  bool _closed = false;

  /// When set, every roster read is published to the connection's shared
  /// [BotRosterStore] ([rosterRegistry], else the shared registry).
  final SavedConnection? connection;
  final BotRosterRegistry? rosterRegistry;

  BotModeRepository({
    required this.gateway,
    this.onClose,
    this.connection,
    this.rosterRegistry,
    DateTime Function()? now,
    this.logPageLimit = 100,
  }) : _now = now ?? DateTime.now;

  factory BotModeRepository.pooled(
    SavedConnection connection, {
    SharedGatewayPool? pool,
    TuiGatewayClient Function(SavedConnection)? factory,
  }) {
    final lease = (pool ?? SharedGatewayPool.instance).acquire(
      connection,
      factory: factory,
    );
    return BotModeRepository(
      gateway: TuiBotModeGateway(lease.client),
      onClose: lease.release,
      connection: connection,
    );
  }

  bool get isClosed => _closed;

  /// Cursor for [roomId] (created lazily). Exposed for room views that poll
  /// one room with [RoomLogPoller].
  RoomLogCursor cursorFor(String roomId, {required int generation}) {
    if (_cursorGeneration != generation) {
      _cursors.clear();
      _cursorGeneration = generation;
    }
    return _cursors.putIfAbsent(
      roomId,
      () => RoomLogCursor(
        roomId: roomId,
        pageLimit: logPageLimit,
        load: ({required sinceSeq, required limit}) => gateway.groupLog(
          roomId,
          sinceSeq: sinceSeq,
          limit: limit,
          generation: generation,
        ),
      ),
    );
  }

  Future<BotModeSnapshot> load() async {
    _requireOpen();
    final connection = this.connection;
    final roster = connection == null
        ? null
        : rosterRegistry ?? BotRosterRegistry.shared;
    final rosterTicket = roster?.beginRead(connection!.id);
    final profilesFuture = gateway.listProfiles();
    final activeFuture = gateway.listActiveSessions().then<List<DesktopActiveSession>>(
      (list) => list.sessions,
      onError: (Object _) => const <DesktopActiveSession>[],
    );
    final roomsFuture = _loadRooms().then<({GroupsCapabilities? caps, List<BotModeRoom> rooms})>(
      (value) => value,
      onError: (Object _) => (caps: null, rooms: const <BotModeRoom>[]),
    );
    var profiles = await profilesFuture;
    final active = await activeFuture;
    final hosted = await roomsFuture;
    _requireOpen();
    if (roster != null) {
      // A bot created, renamed or deleted while this read was on the wire
      // stays as the store has it: an older roster never wins.
      final accepted = roster.publish(
        connection!.id,
        connection.label,
        profiles,
        ticket: rosterTicket,
        // [BotModeGateway.listProfiles] asks for session projections.
        sessions: true,
      );
      // Accepted: the store holds this read with every confirmed mutation
      // newer than it replayed (even over a cached roster). Rejected: a
      // newer live read already landed there.
      final store = roster.store(connection.id);
      if (accepted || store.isLive) profiles = store.profiles;
    }
    final snapshot = HostedGroupsSnapshot(
      capabilities: hosted.caps,
      rooms: [for (final r in hosted.rooms) r.room],
      // Index-aligned with rooms: a room without a log stays a null entry.
      logs: [for (final r in hosted.rooms) r.log],
      driverStatuses: {
        for (final r in hosted.rooms)
          r.room.roomId: ?r.driverStatus,
      },
    );
    final attention = AttentionSummary.fromSnapshot(snapshot);
    final now = _now();
    final bots = [
      for (final profile in profiles)
        BotModeRow(
          profile: profile,
          presence: BotPresence.derive(
            profile: profile,
            now: now,
            liveSessions: active,
            roomSeats: BotRoomSeat.forProfile(profile.name, snapshot),
          ),
          chat: BotChatTarget.resolve(profile, now: now),
          attention: attention.forProfile(profile.name, snapshot),
        ),
    ];
    return BotModeSnapshot(
      bots: List.unmodifiable(bots),
      rooms: hosted.rooms,
      capabilities: hosted.caps,
      loadedAt: now,
    );
  }

  Future<({GroupsCapabilities? caps, List<BotModeRoom> rooms})>
  _loadRooms() async {
    final caps = await gateway.groupCapabilities();
    if (!caps.hasSharedRoomSurface) return (caps: caps, rooms: const <BotModeRoom>[]);
    final rooms = <BotModeRoom>[];
    try {
      final listing = await botModeListing(gateway, generation: caps.generation);
      for (final listedRoom in listing.rooms) {
        try {
          rooms.add(
            await refreshRoom(listedRoom.roomId, generation: caps.generation),
          );
        } catch (error) {
          // One room's own failure leaves the others (same classifier as
          // the Bots screen and the room watcher); the connection's fails all.
          if (roomLocalReadFailure(error) == null) rethrow;
          _cursors.remove(listedRoom.roomId);
        }
      }
    } catch (_) {
      // The capabilities stay known: what the server can do does not depend
      // on reading its rooms right now.
      return (caps: caps, rooms: const <BotModeRoom>[]);
    }
    return (caps: caps, rooms: List<BotModeRoom>.unmodifiable(rooms));
  }

  /// One room refresh: `groups.state` (with driver status) plus an
  /// incremental `groups.log` from the room's cursor. No new socket.
  Future<BotModeRoom> refreshRoom(
    String roomId, {
    required int generation,
  }) async {
    _requireOpen();
    final state = await gateway.groupState(roomId, generation: generation);
    final cursor = cursorFor(roomId, generation: generation);
    final delta = await cursor.pull();
    return BotModeRoom(
      room: state.room,
      driverStatus: state.driverStatus,
      log: delta.log,
      attention: RoomAttention.derive(
        room: state.room,
        driverStatus: state.driverStatus,
        log: delta.log,
      ),
    );
  }

  Future<HostedGroupRoom> stop(String roomId, {required int generation}) {
    _requireOpen();
    return gateway.stopGroup(roomId, generation: generation);
  }

  /// Only retries a task the server itself lists as retryable.
  Future<HostedGroupRoom> retry(
    BotModeRoom room, {
    required String taskId,
    required int generation,
  }) {
    _requireOpen();
    if (room.driverStatus?.offersRetry(taskId) != true) {
      throw StateError('task is not retryable');
    }
    return gateway.retryGroupTask(
      room.room.roomId,
      taskId: taskId,
      generation: generation,
    );
  }

  /// Answers a pending approval with one of the server-offered choices.
  Future<HostedGroupRoom> approve(
    BotModeRoom room, {
    required RoomApprovalAction action,
    required String choice,
    required int generation,
  }) {
    _requireOpen();
    final current = room.driverStatus?.approvalFor(
      taskId: action.taskId,
      requestId: action.requestId,
    );
    if (current == null || !current.offers(choice)) {
      throw StateError('approval is not pending or choice not offered');
    }
    return gateway.approveGroupTask(
      room.room.roomId,
      action: current,
      choice: choice,
      generation: generation,
    );
  }

  /// Canonical Bot Chat target as Desktop resolves it
  /// ([resolveCanonicalBotChat]): the exact title lookup, then a probe of the
  /// roster's pointer; throws [BotChatRegistryUnconfirmed] instead of making
  /// a second chat.
  Future<BotChatTarget> resolveBotChat(AgentProfile profile) async {
    _requireOpen();
    final probe = switch (gateway) {
      final BotChatRegistryProbe p => p,
      _ => null,
    };
    final resolved = await resolveCanonicalBotChat(
      profile,
      lookup: gateway,
      probe: probe,
      now: _now(),
    );
    return resolved.target;
  }

  void _requireOpen() {
    if (_closed) throw StateError('BotModeRepository is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _cursors.clear();
    onClose?.call();
  }
}
